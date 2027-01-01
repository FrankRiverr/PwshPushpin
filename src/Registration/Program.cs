using System;
using System.IO;
using System.Security.Principal;

namespace PwshPushpin.Registration {
    internal static class Program {
        private static int Main(string[] args) {
            try {
                if (args.Length == 0) {
                    throw new ArgumentException("Specify a setup operation.");
                }

                using (var identity = WindowsIdentity.GetCurrent()) {
                    if (args[0] == "check-login" && args.Length == 2) {
                        var account = new SecurityIdentifier(args[1]);
                        if (!identity.IsSystem && !account.Equals(identity.User)) {
                            throw new InvalidOperationException("Use the installing account for the logon check.");
                        }

                        var machine = new Installation(true);
                        machine.CheckLocation();
                        new TaskRegistration(machine).CheckAvailable(account);
                        return 0;
                    }

                    if (args[0] == "msi") {
                        if (!identity.IsSystem || args.Length < 2 || args.Length > 3) {
                            throw new ArgumentException("Invalid installer context.");
                        }

                        var target = new Installation(true);
                        target.CheckLocation();
                        return Installer(target, args);
                    }

                    if (args.Length != 1 || identity.IsSystem || identity.User == null) {
                        throw new ArgumentException("Use an interactive Windows account.");
                    }

                    var local = new Installation(false);
                    local.CheckLocation();
                    if (args[0] == "login") {
                        return Maintenance.Login(local);
                    }

                    if (args[0] == "drain" && !local.Machine) {
                        Maintenance.Drain(local);
                        return 0;
                    }

                    new TaskRegistration(local).ForUser(identity.User, args[0]);
                    return 0;
                }
            } catch (Exception ex) {
                Console.Error.WriteLine("Pushpin setup failed. " + ex.GetBaseException().Message);
                return 1;
            }
        }

        private static int Installer(Installation location, string[] args) {
            switch (args[1]) {
                case "install-image":
                    return new NativeImage(location).Install();
                case "remove-image":
                    return new NativeImage(location).Remove();
                case "drain":
                    Maintenance.Drain(location);
                    DemandConsent.RemoveOwned(location.DirectoryName);
                    break;
                case "install":
                    if (!File.Exists(location.ManagerPath) || !File.Exists(location.ActionPath)) {
                        throw new FileNotFoundException("The installed manager is missing.");
                    }

                    var user = args.Length == 3 ? new SecurityIdentifier(args[2]) : null;
                    new TaskRegistration(location).Commit(false, user);
                    break;
                case "remove":
                    new TaskRegistration(location).Commit(true, null);
                    break;
                default:
                    throw new ArgumentException("Invalid installation action.");
            }

            return 0;
        }
    }
}
