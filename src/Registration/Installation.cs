using System;
using System.IO;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;

namespace PwshPushpin.Registration {
    internal sealed class Installation {
        internal const string Helper = "Pushpin.Startup.exe";
        internal const string Manager = "Pushpin.Controller.exe";
        internal const string Marker = "Pushpin.Maintenance";
        internal readonly string DirectoryName, Prefix;
        internal readonly bool Machine;
        private readonly string family;

        internal Installation(bool installer) {
            string modules = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                "PowerShell", "Modules", "PwshPushpin");
            string target = Path.Combine(modules, BuildInfo.Version, "Private", "Launcher");
            DirectoryName = installer ? target : Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
            Machine = String.Equals(DirectoryName, target, StringComparison.OrdinalIgnoreCase);
            family = Machine ? modules : DirectoryName;
            using (var hash = SHA256.Create()) {
                byte[] digest = hash.ComputeHash(Encoding.UTF8.GetBytes(family.ToUpperInvariant()));
                Prefix = "PwshPushpin.Login." + BitConverter.ToString(digest, 0, 12).Replace("-", "") + ".";
            }
        }

        internal string ActionPath { get { return Path.Combine(DirectoryName, Helper); } }
        internal string ManagerPath { get { return Path.Combine(DirectoryName, Manager); } }
        internal string Signal { get { return Path.Combine(DirectoryName, Marker); } }

        internal bool Matches(string executable, bool otherVersions) {
            if (String.Equals(executable, ActionPath, StringComparison.OrdinalIgnoreCase)) {
                return true;
            }

            if (!otherVersions || !Machine || !executable.StartsWith(family + "\\", StringComparison.OrdinalIgnoreCase)) {
                return false;
            }

            string[] parts = executable.Substring(family.Length + 1).Split('\\');
            Version version;
            return parts.Length == 4 && Version.TryParse(parts[0], out version) && version.ToString() == parts[0] &&
                parts[1] == "Private" && parts[2] == "Launcher" && parts[3] == Helper;
        }

        internal void CheckLocation() {
            if (!Machine) {
                return;
            }

            for (var folder = new DirectoryInfo(DirectoryName); folder != null; folder = folder.Parent) {
                if (folder.Exists && (folder.Attributes & FileAttributes.ReparsePoint) != 0) {
                    throw new IOException("A linked machine installation cannot manage logon tasks.");
                }
            }
        }
    }
}
