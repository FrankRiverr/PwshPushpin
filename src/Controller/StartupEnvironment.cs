using System;
using System.Collections.Generic;
using System.Diagnostics;

namespace PwshPushpin.Runtime {
    internal sealed class StartupEnvironment {
        private static readonly string[] fixedNames = {
            "SystemRoot", "SystemDrive", "WINDIR", "USERPROFILE", "USERNAME", "USERDOMAIN", "APPDATA", "LOCALAPPDATA",
            "ProgramFiles", "ProgramFiles(x86)", "ProgramW6432", "ProgramData", "PROCESSOR_ARCHITECTURE",
            "NUMBER_OF_PROCESSORS", "PSModuleAnalysisCachePath", "PSExecutionPolicyPreference", "__PSLockDownPolicy",
            "PSDisableModuleAnalysisCacheCleanup", "PSNativeCommandArgumentPassing", "NO_COLOR", "TERM", "TERM_PROGRAM",
            "LANG", "LANGUAGE", "TZ", "USERDNSDOMAIN", "COMPUTERNAME", "WSLENV"
        };

        private static readonly string[] fixedPrefixes = {
            "DOTNET_", "COMPlus_", "COR_", "CORECLR_", "POWERSHELL_", "LC_"
        };

        private readonly Dictionary<string, string> startup = new(StringComparer.OrdinalIgnoreCase);

        internal StartupEnvironment(IDictionary<string, string> baseline) {
            foreach (var item in baseline) {
                if (Fixed(item.Key)) {
                    startup[item.Key] = item.Value;
                }
            }
        }

        private static bool Fixed(string key) {
            foreach (var name in fixedNames) {
                if (String.Equals(name, key, StringComparison.OrdinalIgnoreCase)) {
                    return true;
                }
            }

            foreach (var prefix in fixedPrefixes) {
                if (key.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) {
                    return true;
                }
            }

            return false;
        }

        internal void Apply(ProcessStartInfo info) {
            foreach (var item in startup) {
                info.Environment[item.Key] = item.Value;
            }
        }

        internal string Mismatch(IDictionary<string, string> environment) {
            foreach (var entry in startup) {
                string wanted;
                if (!environment.TryGetValue(entry.Key, out wanted) || wanted != entry.Value) {
                    return "Startup:" + entry.Key;
                }
            }

            foreach (string key in environment.Keys) {
                if (Fixed(key) && !startup.ContainsKey(key)) {
                    return "Startup:" + key;
                }
            }

            return null;
        }
    }
}
