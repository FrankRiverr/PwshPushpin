using System;
using System.Collections;
using System.IO;
using System.Management.Automation;

namespace PwshPushpin.LocalEngine {
    internal sealed class TerminalContext {
        private readonly SessionState session;
        private readonly PresetEnvironment preset;
        internal int Changes { get; private set; }
        internal int Removals { get; private set; }

        internal TerminalContext(SessionState session, PresetEnvironment preset) {
            this.session = session;
            this.preset = preset;
        }

        internal void Apply(TerminalPayload request) {
            var env = request.Values;
            // ConsoleHost prefixes PATH once, before the first profile runs.
            string prefix = Engine.Text(session.PSVariable.GetValue("PSHOME")) + Path.PathSeparator;
            string path;
            if (!env.TryGetValue("Path", out path) || !path.StartsWith(prefix, StringComparison.Ordinal)) {
                env["Path"] = prefix + path;
            }

            // Admission verified the raw PSModulePath before ownership changed.
            string modulePath = Environment.GetEnvironmentVariable("PSModulePath");
            if (modulePath != null) {
                env["PSModulePath"] = modulePath;
            }

            if (preset != null) {
                preset.Apply(env);
            }

            Removals = ResetUnmappedVariables(env.Keys);
            foreach (var entry in env) {
                if (Environment.GetEnvironmentVariable(entry.Key) != entry.Value) {
                    Environment.SetEnvironmentVariable(entry.Key, entry.Value);
                    Changes++;
                }
            }

            ConfirmEnvironment(request);
            RepairTemp(session);
            SetLocation(request.DirectoryName);
        }

        private static void ConfirmEnvironment(TerminalPayload request) {
            var actual = new Hashtable(Environment.GetEnvironmentVariables(), StringComparer.Ordinal);
            if (actual.Count != request.Values.Count) {
                throw new IOException("Unexpected number of terminal environment entries.");
            }

            foreach (var entry in request.Values) {
                if (!actual.ContainsKey(entry.Key) || (string)actual[entry.Key] != entry.Value) {
                    throw new IOException("Unexpected terminal environment value.");
                }
            }
        }

        private void SetLocation(string directory) {
            Environment.CurrentDirectory = directory;
            session.Path.SetLocation(WildcardPattern.Escape(directory));
            if (!string.Equals(session.Path.CurrentFileSystemLocation.ProviderPath, directory, StringComparison.OrdinalIgnoreCase)) {
                throw new IOException("Unable to restore the terminal directory.");
            }
        }

        internal static void RepairTemp(SessionState session) {
            if (Engine.Text(session.PSVariable.GetValue("PSEdition")) != "Core") {
                return;
            }

            string required = Path.GetTempPath();
            var old = session.Drive.Get("Temp");
            if (old.Root == required) {
                return;
            }

            var corrected = new PSDriveInfo("Temp", old.Provider, required, old.Description, null);
            session.Drive.Remove("Temp", true, "global");
            session.Drive.New(corrected, "global");
            if (session.Drive.Get("Temp").Root != required) {
                throw new IOException("Unable to bind the temporary drive.");
            }
        }

        internal static int ResetUnmappedVariables(IEnumerable keys) {
            int removed = 0;
            // Windows preserves the original spelling when updating an existing environment key.
            var names = new Hashtable(StringComparer.Ordinal);
            foreach (string name in keys) {
                names[name] = true;
            }

            foreach (string name in Environment.GetEnvironmentVariables().Keys) {
                if (!names.ContainsKey(name)) {
                    Environment.SetEnvironmentVariable(name, null);
                    removed++;
                }
            }

            return removed;
        }
    }
}
