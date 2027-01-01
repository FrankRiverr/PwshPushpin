using System;
using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace PwshPushpin.Runtime {
    internal sealed class DesktopIdentity {
        internal static readonly DesktopIdentity Current = new DesktopIdentity();
        internal readonly DesktopScope Scope;

        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentProcess();

        private DesktopIdentity() {
            Scope = DesktopToken.Read(GetCurrentProcess());
        }

        internal bool Available {
            get {
                if (Scope.Level != DesktopLevel.Standard) {
                    return false;
                }

                using (var impersonation = WindowsIdentity.GetCurrent(true)) {
                    return impersonation == null;
                }
            }
        }

        internal bool Elevated {
            get { return Scope.Level == DesktopLevel.Elevated; }
        }

#if DESKTOP_CONTROLLER
        [DllImport("kernel32.dll")]
        private static extern bool GetNamedPipeClientSessionId(IntPtr pipe, out uint id);

        internal void RequireInteractive() {
            if (!Available) {
                throw new InvalidOperationException("Use an interactive standard or elevated desktop. Restricted tokens and session zero are not supported.");
            }
        }

        internal DesktopScope LinkedStandard() {
            if (!Scope.CanHaveLinkedStandard) {
                return null;
            }

            var linked = DesktopToken.ReadLinked(GetCurrentProcess());
            return Scope.CanPairWith(linked) ? linked : null;
        }

        internal bool InSession(PipeStream pipe) {
            uint id;
            bool ok = GetNamedPipeClientSessionId(pipe.SafePipeHandle.DangerousGetHandle(), out id);
            GC.KeepAlive(pipe);
            return ok && id == Scope.Session;
        }

        internal bool MatchesClient(PipeStream pipe, Process peer) {
            return Available && !peer.HasExited && InSession(pipe) && Scope.SameAs(DesktopToken.Read(peer.Handle));
        }
#endif
    }
}
