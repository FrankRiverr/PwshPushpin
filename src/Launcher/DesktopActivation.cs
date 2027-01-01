using System;
using System.IO;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal static class DesktopActivation {
        internal static void Request(string expected) {
            var identity = DesktopIdentity.Current;
            if (!identity.Available || !identity.Elevated) {
                return;
            }

            var policy = new DemandConsent(identity.Scope.User);
            if (!policy.Enabled(expected) || Active(identity) || !Installed()) {
                return;
            }

            // Hold the pinned executable open through process creation. The requesting task always runs cold.
            using (var file = File.OpenRead(MachineLayout.Controller)) {
                if (TaskDigest.FromStream(file) == expected) {
                    WindowsConsole.StartOnDemand(MachineLayout.Controller);
                }
            }
        }

        private static bool Active(DesktopIdentity identity) {
            EventWaitHandle reservation;
            if (!EventWaitHandle.TryOpenExisting(@"Local\" + identity.Scope.ControlKey, out reservation)) {
                return false;
            }

            reservation.Dispose();
            return true;
        }

        private static bool Installed() {
            var file = new FileInfo(MachineLayout.Controller);
            if (!file.Exists || (file.Attributes & FileAttributes.ReparsePoint) != 0) {
                return false;
            }

            for (var folder = file.Directory; folder != null; folder = folder.Parent) {
                if ((folder.Attributes & FileAttributes.ReparsePoint) != 0) {
                    return false;
                }
            }

            return !File.Exists(Path.Combine(MachineLayout.Launchers, MachineLayout.Maintenance));
        }
    }
}
