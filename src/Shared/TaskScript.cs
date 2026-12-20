using System;
using System.IO;

#if LOCAL_ENGINE
namespace PwshPushpin.LocalEngine {
#else
namespace PwshPushpin.Runtime {
#endif
    internal static class TaskScript {
        // Capture $? in the original scope. Explicit exit/return skips this line.
        private const string Prefix = "try {\r\n";
        private const string Suffix =
            "\r\n$global:__pushpinRuntime.LastStatementOK = $?\r\n" +
            "} finally { $global:__pushpinRuntime.Native = $global:LASTEXITCODE }\r\n";

        internal static string ForExecution(TaskData task) {
            return task.RecordLastStatement ? Prefix + task.Script + Suffix : task.Script;
        }

        internal static string Original(string script) {
            if (!script.StartsWith(Prefix, StringComparison.Ordinal) ||
                !script.EndsWith(Suffix, StringComparison.Ordinal)) {
                throw new InvalidDataException("Invalid task status marker.");
            }

            return script.Substring(Prefix.Length, script.Length - Prefix.Length - Suffix.Length);
        }
    }
}
