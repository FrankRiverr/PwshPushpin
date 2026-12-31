using System;
using System.Collections.Generic;

#if LOCAL_ENGINE
namespace PwshPushpin.LocalEngine {
#else
namespace PwshPushpin.Runtime {
#endif
    public sealed class TaskData {
        public string Engine { get; set; }
        public string DirectoryName { get; set; }
        public string Script { get; set; }
        public string NativeMode { get; set; }
        public string AutoLoad { get; set; }
        public string Variables { get; set; }
        public string OutputMode { get; set; }

        public bool LoadProfile { get; set; }
        public bool Administrator { get; set; }
        public bool RecordLastStatement { get; set; }
        public bool Compact { get; set; }
        internal bool CompressedVariables { get; set; }

        public Dictionary<string, string> Environment { get; private set; }
        public Dictionary<string, string> Dependencies { get; private set; }
        public Dictionary<string, string> Aliases { get; private set; }
        public Dictionary<string, string> Functions { get; private set; }
        public List<string> Diagnostics { get; private set; }
        public List<string> Modules { get; private set; }

        public TaskData() {
            // Data/2 predates output modes and always returned a single result.
            OutputMode = "Result";
            Environment = Map();
            Dependencies = Map();
            Aliases = Map();
            Functions = Map();
            Diagnostics = new List<string>();
            Modules = new List<string>();
        }

        private static Dictionary<string, string> Map() {
            return new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        }

        internal void MergeSession(TaskData session) {
            Variables = session.Variables;
            CompressedVariables = session.CompressedVariables;
            AutoLoad = session.AutoLoad;
            NativeMode = session.NativeMode;

            Modules.AddRange(session.Modules);

            foreach (var alias in session.Aliases) {
                Aliases.Add(alias.Key, alias.Value);
            }
        }
    }
}
