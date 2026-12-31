using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace PwshPushpin.Runtime {
    internal sealed class DesktopIdentity {
        private const int Statistics = 10, Elevation = 20, Integrity = 25, AppContainer = 29;
        private readonly string sid;
        private readonly long logon;
        private readonly int session, integrity;
        private readonly bool available;

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);

        [DllImport("advapi32.dll", SetLastError = true)]
        private static extern bool GetTokenInformation(IntPtr token, int kind, IntPtr buffer, int size, out int length);

        [DllImport("kernel32.dll")]
        private static extern bool CloseHandle(IntPtr handle);

        [DllImport("kernel32.dll")]
        private static extern bool GetNamedPipeClientSessionId(IntPtr pipe, out uint id);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool ProcessIdToSessionId(int process, out int session);

        private static void Query(IntPtr token, int kind, IntPtr buffer) {
            int length;
            int size = kind == Elevation || kind == AppContainer ? sizeof(int) : 256;
            if (!GetTokenInformation(token, kind, buffer, size, out length)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
        }

        private DesktopIdentity(Process process) {
            // Process.SessionId materializes a snapshot of process information on Windows.
            if (!ProcessIdToSessionId(process.Id, out session)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }

            IntPtr token;
            if (!OpenProcessToken(process.Handle, 8, out token)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }

            try {
                using (var identity = new WindowsIdentity(token)) {
                    sid = identity.User.Value;
                    if (identity.IsSystem || identity.IsAnonymous) {
                        return;
                    }
                }

                IntPtr info = Marshal.AllocHGlobal(256);
                try {
                    Query(token, Statistics, info);
                    logon = Marshal.ReadInt64(info, 8);
                    Query(token, Integrity, info);
                    var label = new SecurityIdentifier(Marshal.ReadIntPtr(info)).Value;
                    integrity = Int32.Parse(label.Substring(label.LastIndexOf('-') + 1), CultureInfo.InvariantCulture);
                    Query(token, Elevation, info);
                    if (Marshal.ReadInt32(info) != 0) {
                        return;
                    }

                    Query(token, AppContainer, info);
                    available = Marshal.ReadInt32(info) == 0 && integrity >= 0x2000 && integrity < 0x3000;
                } finally {
                    Marshal.FreeHGlobal(info);
                }
            } finally {
                CloseHandle(token);
            }
        }

        private static DesktopIdentity Local() {
            using (var self = Process.GetCurrentProcess()) {
                return new DesktopIdentity(self);
            }
        }

        internal static readonly DesktopIdentity Current = Local();
        internal bool Available { get { return available && PrewarmWire.UserContext(); } }

        internal string Key(string engine) {
            return "Pushpin.Desktop.v" + PrewarmWire.Version + "." + sid + "." + session + "." + logon.ToString("X16", CultureInfo.InvariantCulture) + "." +
                Path.GetFileName(engine).ToLowerInvariant();
        }

        internal bool Matches(PipeStream pipe, Process peer, bool server) {
            if (!available || peer.HasExited) {
                return false;
            }

            if (server) {
                uint id;
                if (!GetNamedPipeClientSessionId(pipe.SafePipeHandle.DangerousGetHandle(), out id) || id != session) {
                    return false;
                }
            }

            var other = new DesktopIdentity(peer);
            return other.available && other.session == session && other.sid == sid &&
                other.logon == logon && other.integrity == integrity;
        }

        internal static string FileDigest(string path) {
            using (var file = File.OpenRead(path)) {
                return TaskDigest.FromStream(file);
            }
        }

        internal static bool IsController(PipeStream pipe, bool server, string expected, out int pid) {
            pid = PrewarmWire.Peer(pipe, server);
#if PUSHPIN_EXE
            // Framework lacks CurrentUserOnly. Check the connected pipe owner before sending a request.
            var owner = pipe.GetAccessControl().GetOwner(typeof(SecurityIdentifier));
            if (owner == null || owner.Value != Current.sid) {
                return false;
            }
#endif
            if (pid <= 0) {
                return false;
            }

            using (var peer = Process.GetProcessById(pid)) {
                if (!Current.Matches(pipe, peer, server)) {
                    return false;
                }

                string path = peer.MainModule.FileName;
                return String.Equals(Path.GetFileName(path), "Pushpin.Controller.exe", StringComparison.OrdinalIgnoreCase) &&
                    FileDigest(path) == expected && !peer.HasExited && pid == PrewarmWire.Peer(pipe, server);
            }
        }
    }
}
