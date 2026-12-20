using System;
using System.Collections.Generic;

#if LOCAL_ENGINE
namespace PwshPushpin.LocalEngine {
#else
namespace PwshPushpin.Runtime {
#endif
    public sealed class TaskData {
        public string Engine, DirectoryName, Script;
        public string NativeMode, AutoLoad, Variables;
        public bool LoadProfile, Administrator, RecordLastStatement, Compact;

        // Data/2 predates output modes and always returned a single result.
        public string OutputMode = "Result";

        public readonly Dictionary<string, string> Environment = Map();
        public readonly Dictionary<string, string> Dependencies = Map();
        public readonly Dictionary<string, string> Aliases = Map();
        public readonly Dictionary<string, string> Functions = Map();

        public readonly List<string> Diagnostics = new List<string>();
        public readonly List<string> Modules = new List<string>();

        private static Dictionary<string, string> Map() {
            return new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        }

        internal void MergeSession(TaskData session) {
            Variables = session.Variables;
            AutoLoad = session.AutoLoad;
            NativeMode = session.NativeMode;

            Modules.AddRange(session.Modules);

            foreach (var alias in session.Aliases) {
                Aliases.Add(alias.Key, alias.Value);
            }
        }
    }
}
