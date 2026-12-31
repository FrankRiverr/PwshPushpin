using System;
using System.Collections;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace PwshPushpin.Runtime {
    internal static class TerminalEnvironment {
        [DllImport("userenv.dll", SetLastError = true)]
        private static extern bool CreateEnvironmentBlock(out IntPtr result, IntPtr token, bool inherit);

        [DllImport("userenv.dll")]
        private static extern bool DestroyEnvironmentBlock(IntPtr result);

        private static readonly string[] transport = {
            "WT_SESSION", "WT_PROFILE_ID", "TERM", "COLORTERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION"
        };

        internal static Dictionary<string, string> Load(bool fresh) {
            var values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (!fresh) {
                foreach (DictionaryEntry item in Environment.GetEnvironmentVariables()) {
                    values.Add((string)item.Key, (string)item.Value);
                }

                return values;
            }

            using (var account = WindowsIdentity.GetCurrent(TokenAccessLevels.Query | TokenAccessLevels.Duplicate)) {
                if (!CreateEnvironmentBlock(out IntPtr block, account.Token, false)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                }

                try {
                    IntPtr next = block;
                    while (Marshal.ReadInt16(next) != 0) {
                        string pair = Marshal.PtrToStringUni(next);
                        int at = pair.IndexOf('=');
                        if (at > 0) {
                            values[pair.Substring(0, at)] = pair.Substring(at + 1);
                        }

                        next += checked((pair.Length + 1) * sizeof(char));
                    }
                } finally {
                    DestroyEnvironmentBlock(block);
                }
            }

            foreach (var key in transport) {
                var value = Environment.GetEnvironmentVariable(key);
                if (value != null) {
                    values[key] = value;
                }
            }

            if (!values.ContainsKey("Path") || !values.ContainsKey("USERPROFILE")) {
                throw new InvalidOperationException("Windows did not return a complete signed-in user environment.");
            }

            return values;
        }
    }
}
