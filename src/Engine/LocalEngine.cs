using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Management.Automation;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

namespace PwshPushpin.LocalEngine {
    public sealed partial class Engine {
        public TaskData Data {
            get; private set;
        }

        public IDictionary Metadata {
            get; private set;
        }

        private Engine() {
        }

        private static object Base(object value) {
            PSObject ps = value as PSObject;
            return ps == null ? value : ps.BaseObject;
        }

        private static IDictionary Map(object value) {
            var map = Base(value) as IDictionary;
            if (map == null) {
                throw new InvalidDataException("Expected a snapshot map.");
            }

            return map;
        }

        private static IList Items(object value) {
            var list = Base(value) as IList;
            if (list == null) {
                throw new InvalidDataException("Expected a snapshot list.");
            }

            return list;
        }

        internal static string Text(object value) {
            return Convert.ToString(Base(value), CultureInfo.InvariantCulture);
        }

        private sealed class PreparedData {
            internal string Root, Key;
            internal TaskData Data;
        }

        private static PreparedData pending;

        private static TaskData DecodeSession(byte[] blob, string key, Action unprotected = null) {
            if (String.IsNullOrEmpty(key)) {
                throw new InvalidDataException("Missing PwshPushpin session key.");
            }

            byte[] bytes = ProtectedData.Unprotect(blob, Encoding.ASCII.GetBytes(key), DataProtectionScope.CurrentUser);
            try {
                if (unprotected != null) {
                    unprotected();
                }

                return TaskCodec.Decode(bytes);
            } finally {
                Array.Clear(bytes, 0, bytes.Length);
            }
        }

        public static Engine Open(IDictionary state) {
            string root = Text(state["Root"]), key = Text(state["SessionKey"]);
            var prepared = Interlocked.Exchange(ref pending, null);
            var engine = new Engine();
            engine.Data = prepared != null && prepared.Root == root && prepared.Key == key
                ? prepared.Data : DecodeSession(File.ReadAllBytes(Path.Combine(root, "Session.dat")), key);

            var task = engine.Data;
            if (task.RecordLastStatement && state.Contains("CommandLine")) {
                state["CommandLine"] = TaskScript.Original(Text(state["CommandLine"]));
            }

            engine.Metadata = Map(PSSerializer.Deserialize(task.Variables));
            if (Convert.ToInt32(Base(engine.Metadata["Version"])) != 5 || !engine.Metadata.Contains("Records")) {
                throw new InvalidDataException("Unsupported session snapshot. Regenerate the task with New-Starter.");
            }

            return engine;
        }

        // Runs only for a plan without alias changes, module imports, application
        // lookups or local/script name collisions. Preserve drive semantics.
        public static void PrepareDirect(IDictionary state, SessionState session) {
            var engine = Open(state);
            var data = engine.Data;
            if (data.Modules.Count != 0 || data.Aliases.Count != 0 ||
                Map(engine.Metadata["Applications"]).Count != 0) {
                throw new InvalidDataException("Unexpected dependency in direct plan.");
            }

            engine.RestoreEnvironment(session);
            engine.CheckEnvironment();

            foreach (DictionaryEntry pair in Map(engine.Metadata["Drives"])) {
                string name = Text(pair.Key), root = Text(pair.Value);
                PSDriveInfo drive = null;
                foreach (var current in session.Drive.GetAll()) {
                    if (String.Equals(current.Name, name, StringComparison.OrdinalIgnoreCase)) {
                        drive = current;
                        break;
                    }
                }

                if (drive == null) {
                    session.Drive.New(new PSDriveInfo(name, session.Provider.GetOne("FileSystem"), root, "", null), "global");
                } else if (drive.Provider.Name != "FileSystem" || !String.Equals(root, drive.Root, StringComparison.OrdinalIgnoreCase)) {
                    throw new InvalidDataException("PSDrive conflict for " + name + ".");
                }
            }

            var variables = session.PSVariable;
            if (!String.IsNullOrEmpty(data.NativeMode) && Text(variables.GetValue("PSEdition")) == "Core") {
                variables.Set("global:PSNativeCommandArgumentPassing", data.NativeMode);
            }

            var shadow = new Hashtable();
            engine.Bind(session, new Hashtable(), shadow, True(state["TextInput"]));
            if (shadow.Count != 0) {
                throw new InvalidDataException("Unexpected shadow variable in direct plan.");
            }

            if (!String.IsNullOrEmpty(data.AutoLoad)) {
                variables.Set("global:PSModuleAutoLoadingPreference", data.AutoLoad);
            }
        }

        public static void CompleteDirect(IDictionary state) {
            WriteReceipt(state, "PwshPushpin.Direct/1");
        }

        public static void WriteReceipt(IDictionary state, string reportText) {
            string root = Text(state["Root"]);

            using (var stream = new MemoryStream()) {
                using (var writer = new BinaryWriter(stream, Encoding.UTF8)) {
                    writer.Write(Convert.ToInt32(Base(state["Code"]), CultureInfo.InvariantCulture));
                    writer.Write(reportText);
                    writer.Flush();

                    var key = Encoding.ASCII.GetBytes(Text(state["Id"]));
                    var report = ProtectedData.Protect(stream.ToArray(), key, DataProtectionScope.CurrentUser);

                    File.WriteAllBytes(Path.Combine(root, "Report.tmp"), report);
                    File.Move(Path.Combine(root, "Report.tmp"), Path.Combine(root, "Report.dat"));
                }
            }
        }

        // Environment belongs to the isolated shell process, never the creator.
        public void RestoreEnvironment(SessionState session) {
            var expected = Data.Environment;

            foreach (string key in Environment.GetEnvironmentVariables().Keys) {
                if (!expected.ContainsKey(key)) {
                    Environment.SetEnvironmentVariable(key, null);
                }
            }

            foreach (var pair in expected) {
                if (Environment.GetEnvironmentVariable(pair.Key) != pair.Value) {
                    Environment.SetEnvironmentVariable(pair.Key, pair.Value);
                }
            }

            if (Environment.CurrentDirectory != Data.DirectoryName) {
                Environment.CurrentDirectory = Data.DirectoryName;
            }

            if (session.Path.CurrentLocation.ProviderPath != Data.DirectoryName) {
                session.Path.SetLocation(WildcardPattern.Escape(Data.DirectoryName));
            }
        }

        public void CheckEnvironment() {
            // A prestarted Windows shell may retain "Path" after writing "PATH".
            // Match names as Windows does, while checking values exactly.
            var actual = new Hashtable(Environment.GetEnvironmentVariables(), StringComparer.OrdinalIgnoreCase);
            if (actual.Count != Data.Environment.Count) {
                throw new InvalidDataException("Environment count mismatch.");
            }

            foreach (var pair in Data.Environment) {
                if (!actual.ContainsKey(pair.Key) || !String.Equals((string)actual[pair.Key], pair.Value, StringComparison.Ordinal)) {
                    throw new InvalidDataException("Cannot restore environment entry " + pair.Key + ".");
                }
            }
        }

        public void Bind(SessionState session, IDictionary modules, IDictionary shadow, bool textInput) {
            var state = Metadata;
            var graph = new SnapshotGraph(Items(state["Nodes"]));
            foreach (object record in Items(state["Records"])) {
                var item = Map(record);
                var value = graph.Value(item["Data"]);
                string name = Text(item["Name"]), scope = Text(item["Scope"]), module = Text(item["Module"]);
                if (scope == "local") {
                    shadow[name] = value;
                    continue;
                }

                var store = session.PSVariable;
                if (module.Length != 0) {
                    var imported = Base(modules[module]) as PSModuleInfo;
                    if (imported == null || imported.SessionState == null) {
                        throw new InvalidDataException("Missing module " + module + ".");
                    }

                    store = imported.SessionState.PSVariable;
                }

                store.Set(scope + ":" + name, value);
            }

            RestorePreferences(session, graph, textInput);
        }

        private void RestorePreferences(SessionState session, SnapshotGraph graph, bool textInput) {
            var state = Metadata;
            var defaults = new DefaultParameterDictionary();
            foreach (DictionaryEntry entry in Map(state["Defaults"])) {
                defaults[Text(entry.Key)] = graph.Value(entry.Value);
            }

            session.PSVariable.Set("global:PSDefaultParameterValues", defaults);

            foreach (DictionaryEntry entry in Map(state["Options"])) {
                session.PSVariable.Set("global:" + entry.Key, graph.Value(entry.Value));
            }

            int code = Convert.ToInt32(Base(state["Encoding"]));
            if (code > 0) {
                session.PSVariable.Set("global:OutputEncoding", code == 65001 ? new UTF8Encoding(false) : Encoding.GetEncoding(code));
            }

            int input = Convert.ToInt32(Base(state["InputCodePage"])), output = Convert.ToInt32(Base(state["OutputCodePage"]));
            if (Console.IsOutputRedirected && output > 0 && Console.OutputEncoding.CodePage != output) {
                Console.OutputEncoding = Encoding.GetEncoding(output);
            }

            if (Console.IsInputRedirected && !textInput && input > 0 && Console.InputEncoding.CodePage != input) {
                Console.InputEncoding = Encoding.GetEncoding(input);
            }

            Thread.CurrentThread.CurrentCulture = CultureInfo.GetCultureInfo(Text(state["Culture"]));
            Thread.CurrentThread.CurrentUICulture = CultureInfo.GetCultureInfo(Text(state["UICulture"]));
        }

        private static bool True(object obj) {
            return Base(obj) is bool && (bool)Base(obj);
        }
    }
}
