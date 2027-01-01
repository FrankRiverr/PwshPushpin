using System;
using System.ComponentModel;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class DesktopControllerPeer {
        private enum Role {
            Server, Client, StatusReader
        }

        private const int QueryLimitedInformation = 0x1000, StillActive = 259;
        private readonly string digest;
        private readonly DesktopIdentity identity;

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr OpenProcess(int access, bool inherit, int processId);

        [DllImport("kernel32.dll")]
        private static extern bool CloseHandle(IntPtr handle);

        [DllImport("kernel32.dll")]
        private static extern bool GetExitCodeProcess(IntPtr process, out int exitCode);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool QueryFullProcessImageName(IntPtr process, int flags, StringBuilder name, ref int size);

        internal DesktopControllerPeer(string digest) {
            this.digest = digest;
            identity = DesktopIdentity.Current;
        }

        internal bool IsServer(PipeStream pipe, out int pid) {
#if PUSHPIN_EXE
            // .NET Framework does not enforce CurrentUserOnly on this connection.
            var owner = pipe.GetAccessControl().GetOwner(typeof(SecurityIdentifier));
            using (var id = WindowsIdentity.GetCurrent()) {
                if (owner == null || !owner.Equals(id.Owner)) {
                    pid = 0;
                    return false;
                }
            }
#endif
            return Verify(pipe, identity.Scope, Role.Server, out pid);
        }

#if DESKTOP_CONTROLLER
        internal bool IsLinkedStatusServer(PipeStream pipe, DesktopScope linked, out int pid) {
            pid = 0;
            var owner = pipe.GetAccessControl().GetOwner(typeof(SecurityIdentifier));
            return identity.Scope.CanPairWith(linked) && owner != null && owner.Value == linked.User &&
                Verify(pipe, linked, Role.Server, out pid);
        }

        internal bool IsClient(PipeStream pipe, out int pid) {
            return Verify(pipe, identity.Scope, Role.Client, out pid);
        }

        internal bool IsStatusReader(PipeStream pipe) {
            return Verify(pipe, identity.Scope, Role.StatusReader, out _);
        }
#endif

        private bool Verify(PipeStream pipe, DesktopScope expected, Role role, out int pid) {
            bool inbound = role != Role.Server;
            pid = PrewarmWire.Peer(pipe, inbound);
            if (pid <= 0 || !identity.Available) {
                return false;
            }

#if DESKTOP_CONTROLLER
            if (inbound && !identity.InSession(pipe)) {
                return false;
            }
#endif
            var process = OpenProcess(QueryLimitedInformation, false, pid);
            if (process == IntPtr.Zero) {
                return false;
            }

            try {
                return MatchesScope(process, expected, role) && MatchesImage(process) &&
                    pid == PrewarmWire.Peer(pipe, inbound);
            } catch (Win32Exception) {
                return false;
            } finally {
                CloseHandle(process);
            }
        }

        private static bool MatchesScope(IntPtr process, DesktopScope expected, Role role) {
            var peer = DesktopToken.Read(process);
            if (expected.SameAs(peer)) {
                return true;
            }

#if DESKTOP_CONTROLLER
            // Linked tokens grant status visibility only. Verify the actual linked logon ID.
            return role == Role.StatusReader && peer.CanPairWith(expected) &&
                expected.SameAs(DesktopToken.ReadLinked(process));
#else
            return false;
#endif
        }

        private bool MatchesImage(IntPtr process) {
            int size = 32768;
            var name = new StringBuilder(size);
            if (!QueryFullProcessImageName(process, 0, name, ref size)) {
                return false;
            }

            string path = name.ToString();
            int code;
            return String.Equals(Path.GetFileName(path), MachineLayout.Manager, StringComparison.OrdinalIgnoreCase) &&
                TaskDigest.FromFile(path) == digest && GetExitCodeProcess(process, out code) && code == StillActive;
        }
    }
}
