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
                security.SetOwner(user.Owner);
                security.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null),
                    PipeAccessRights.FullControl, AccessControlType.Deny));
                if (DesktopIdentity.Current.Elevated) {
                    // An elevated token may use the Administrators group as its default owner.
                    var owner = new SecurityIdentifier(WellKnownSidType.WinCreatorOwnerRightsSid, null);
                    security.AddAccessRule(new PipeAccessRule(owner, PipeAccessRights.ReadPermissions, AccessControlType.Allow));
                    var administrators = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
                    security.AddAccessRule(new PipeAccessRule(administrators, PipeAccessRights.FullControl, AccessControlType.Allow));
                } else {
                    security.AddAccessRule(new PipeAccessRule(user.User, PipeAccessRights.FullControl, AccessControlType.Allow));
                }
            }

            int count = single ? 1 : NamedPipeServerStream.MaxAllowedServerInstances;
            return NamedPipeServerStreamAcl.Create(name, PipeDirection.InOut, count, PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous, 65536, 65536, security);
        }
    }
}
