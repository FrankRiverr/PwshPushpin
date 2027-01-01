using System;
using System.ComponentModel;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;

namespace PwshPushpin.Runtime {
    internal static class DesktopToken {
        private const int User = 1, Groups = 2, Privileges = 3, Statistics = 10, SessionId = 12;
        private const int ElevationType = 18, LinkedToken = 19, Elevation = 20, Integrity = 25, UiAccess = 26, AppContainer = 29;
        private const int TokenQuery = 0x0008, Enabled = 0x0004, DenyOnly = 0x0010;
        private const int AuthenticationIdOffset = sizeof(long);
        private const int PrivilegeEnabled = 0x0002, PrivilegeSize = sizeof(long) + sizeof(int);
        private const int InsufficientBuffer = 122;

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool GetTokenInformation(IntPtr token, int kind, IntPtr buffer, int size, out int length);

        [DllImport("advapi32.dll")]
        private static extern bool IsTokenRestricted(IntPtr token);

        [DllImport("kernel32.dll")]
        private static extern bool CloseHandle(IntPtr handle);

        internal static DesktopScope Read(IntPtr process) {
            return InspectProcess(process, false);
        }

#if DESKTOP_CONTROLLER
        internal static DesktopScope ReadLinked(IntPtr process) {
            return InspectProcess(process, true);
        }
#endif

        private static DesktopScope InspectProcess(IntPtr process, bool linked) {
            IntPtr token;
            if (!OpenProcessToken(process, TokenQuery, out token)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }

            try {
                using (var buffer = new TokenBuffer()) {
                    if (!linked) {
                        return Inspect(token, buffer);
                    }

                    // Only read the paired account metadata. No token is retained or impersonated.
                    var other = Marshal.ReadIntPtr(buffer.Fixed(token, LinkedToken, IntPtr.Size));
                    try {
                        return Inspect(other, buffer);
                    } finally {
                        CloseHandle(other);
                    }
                }
            } finally {
                CloseHandle(token);
            }
        }

        private static DesktopScope Inspect(IntPtr token, TokenBuffer buffer) {
            string user = Sid(buffer.Query(token, User));
            long logon = Marshal.ReadInt64(buffer.Query(token, Statistics), AuthenticationIdOffset);
            int session = buffer.Number(token, SessionId);
            var type = (TokenElevationKind)buffer.Number(token, ElevationType);
            string label = Sid(buffer.Query(token, Integrity));
            int integrity = Int32.Parse(label.Substring(label.LastIndexOf('-') + 1), CultureInfo.InvariantCulture);

            var access = DesktopAccess.None;
            string rights = null;
            if (session > 0 && buffer.Number(token, AppContainer) == 0 && buffer.Number(token, UiAccess) == 0 &&
                    !IsTokenRestricted(token)) {
                access = Membership(buffer.Query(token, Groups));
                if (buffer.Number(token, Elevation) != 0) {
                    access |= DesktopAccess.Elevated;
                    rights = PrivilegeSet(buffer.Query(token, Privileges));
                }
            }

            return new DesktopScope(user, session, logon, integrity, type, access, rights);
        }

        private static string Sid(IntPtr field) {
            return new SecurityIdentifier(Marshal.ReadIntPtr(field)).Value;
        }

        private static DesktopAccess Membership(IntPtr groups) {
            var access = DesktopAccess.None;
            int count = Marshal.ReadInt32(groups);
            for (int i = 0; i < count; ++i) {
                var entry = IntPtr.Add(groups, IntPtr.Size + i * 2 * IntPtr.Size);
                if ((Marshal.ReadInt32(entry, IntPtr.Size) & (Enabled | DenyOnly)) != Enabled) {
                    continue;
                }

                var sid = new SecurityIdentifier(Marshal.ReadIntPtr(entry));
                if (sid.IsWellKnown(WellKnownSidType.NetworkSid) || sid.IsWellKnown(WellKnownSidType.ServiceSid) ||
                        sid.IsWellKnown(WellKnownSidType.AnonymousSid)) {
                    return DesktopAccess.None;
                }

                if (sid.IsWellKnown(WellKnownSidType.InteractiveSid)) {
                    access |= DesktopAccess.Interactive;
                }

                if (sid.IsWellKnown(WellKnownSidType.BuiltinAdministratorsSid)) {
                    access |= DesktopAccess.Administrator;
                }
            }

            return access;
        }

        private static string PrivilegeSet(IntPtr privileges) {
            int count = Marshal.ReadInt32(privileges);
            var rights = new long[count];
            for (int i = 0; i < count; ++i) {
                var item = IntPtr.Add(privileges, sizeof(int) + i * PrivilegeSize);
                long id = Marshal.ReadInt64(item);
                rights[i] = (Marshal.ReadInt32(item, sizeof(long)) & PrivilegeEnabled) != 0 ? ~id : id;
            }

            Array.Sort(rights);
            var result = new StringBuilder();
            foreach (long right in rights) {
                result.Append(right.ToString("X16", CultureInfo.InvariantCulture));
            }

            return result.ToString();
        }

        private sealed class TokenBuffer : IDisposable {
            private int length = 512;
            private IntPtr data = Marshal.AllocHGlobal(512);

            internal int Number(IntPtr token, int kind) {
                return Marshal.ReadInt32(Fixed(token, kind, sizeof(int)));
            }

            internal IntPtr Fixed(IntPtr token, int kind, int size) {
                // Several token information classes require the exact structure size.
                int returned;
                if (!GetTokenInformation(token, kind, data, size, out returned)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                }

                return data;
            }

            internal IntPtr Query(IntPtr token, int kind) {
                int required;
                if (!GetTokenInformation(token, kind, data, length, out required)) {
                    int error = Marshal.GetLastWin32Error();
                    if (error != InsufficientBuffer || required <= length || required > 1024 * 1024) {
                        throw new Win32Exception(error);
                    }

                    data = Marshal.ReAllocHGlobal(data, (IntPtr)required);
                    length = required;
                    if (!GetTokenInformation(token, kind, data, length, out required)) {
                        throw new Win32Exception(Marshal.GetLastWin32Error());
                    }
                }

                return data;
            }

            public void Dispose() {
                Marshal.FreeHGlobal(data);
            }
        }
    }
}
