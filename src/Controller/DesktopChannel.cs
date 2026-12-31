using System;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;

namespace PwshPushpin.Runtime {
    internal static class DesktopChannel {
        internal static NamedPipeServerStream Create(string name, bool single) {
            var security = new PipeSecurity();
            using (var user = WindowsIdentity.GetCurrent()) {
                security.SetAccessRuleProtection(true, false);
                security.SetOwner(user.User);
                security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null),
                    PipeAccessRights.FullControl, AccessControlType.Deny));
                security.AddAccessRule(new PipeAccessRule(user.User, PipeAccessRights.FullControl, AccessControlType.Allow));
            }

            int count = single ? 1 : NamedPipeServerStream.MaxAllowedServerInstances;
            return NamedPipeServerStreamAcl.Create(name, PipeDirection.InOut, count, PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous, 65536, 65536, security);
        }
    }
}
