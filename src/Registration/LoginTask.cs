using System;
using System.Linq;
using System.Security.Principal;
using System.Xml.Linq;

namespace PwshPushpin.Registration {
    internal sealed class LoginTask {
        private static readonly XNamespace ns = "http://schemas.microsoft.com/windows/2004/02/mit/task";
        private readonly Installation installation;
        internal readonly string Account, Name;
        internal readonly string Path;
        internal readonly bool Enabled;
        private string Source { get { return "PwshPushpin/" + Name; } }

        internal LoginTask(Installation installation, SecurityIdentifier account, string path, bool enabled = true) {
            if (!account.IsAccountSid()) {
                throw new ArgumentException("Select an interactive user account.");
            }

            this.installation = installation;
            Account = account.Value;
            Name = installation.Prefix + Account;
            Path = path;
            Enabled = enabled;
        }

        internal string Definition() {
            var info = new XElement(ns + "RegistrationInfo", new XElement(ns + "Source", Source),
                new XElement(ns + "Author", "PwshPushpin"),
                new XElement(ns + "Description", "Prepare local PowerShell workers for the signed-in user."));
            var trigger = new XElement(ns + "LogonTrigger", new XElement(ns + "Enabled", true),
                new XElement(ns + "UserId", Account));
            var principal = new XElement(ns + "Principal", new XAttribute("id", "Owner"),
                new XElement(ns + "UserId", Account), new XElement(ns + "LogonType", "InteractiveToken"),
                new XElement(ns + "RunLevel", "LeastPrivilege"));
            var settings = new XElement(ns + "Settings",
                new XElement(ns + "MultipleInstancesPolicy", "IgnoreNew"),
                new XElement(ns + "DisallowStartIfOnBatteries", false),
                new XElement(ns + "StopIfGoingOnBatteries", false),
                new XElement(ns + "AllowStartOnDemand", true),
                new XElement(ns + "Enabled", Enabled));
            var command = new XElement(ns + "Exec", new XElement(ns + "Command", Path),
                new XElement(ns + "Arguments", "login"));
            return new XElement(ns + "Task", new XAttribute("version", "1.2"), info,
                new XElement(ns + "Triggers", trigger), new XElement(ns + "Principals", principal), settings,
                new XElement(ns + "Actions", new XAttribute("Context", "Owner"), command)).ToString(SaveOptions.DisableFormatting);
        }

        private bool SameUser(string user) {
            if (user == Account) {
                return true;
            }

            if (String.IsNullOrEmpty(user)) {
                return false;
            }

            try {
                return new NTAccount(user).Translate(typeof(SecurityIdentifier)).Value == Account;
            } catch (IdentityNotMappedException) {
                return false;
            }
        }

        internal LoginTask ReadOwned(string xml, int runLevel, int logonType, bool enabled, bool otherVersions) {
            // The scheduler can omit XML elements that have default values.
            if (runLevel != 0 || logonType != 3) {
                return null;
            }

            var root = XElement.Parse(xml);
            var triggers = root.Element(ns + "Triggers");
            var principal = root.Descendants(ns + "Principal").SingleOrDefault();
            var actions = root.Element(ns + "Actions");
            if (root.Descendants(ns + "Source").Select(e => e.Value).SingleOrDefault() != Source ||
                    triggers == null || triggers.Elements().Count() != 1 || principal == null ||
                    actions == null || actions.Elements().Count() != 1 ||
                    !SameUser((string)root.Descendants(ns + "LogonTrigger").Elements(ns + "UserId").SingleOrDefault()) ||
                    !SameUser((string)principal.Element(ns + "UserId"))) {
                return null;
            }

            var exec = actions.Element(ns + "Exec");
            string path = exec == null ? null : (string)exec.Element(ns + "Command");
            if (String.IsNullOrEmpty(path) || (string)exec.Element(ns + "Arguments") != "login" ||
                    !installation.Matches(path, otherVersions)) {
                return null;
            }

            return new LoginTask(installation, new SecurityIdentifier(Account), path, enabled);
        }
    }
}
