using System;
using System.IO;

namespace PwshPushpin {
    internal static class MachineLayout {
        internal const string Manager = "Pushpin.Controller.exe";
        internal const string Maintenance = "Pushpin.Maintenance";

        internal static string ProgramFiles {
            get { return Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles); }
        }

        internal static string ModuleRoot {
            get { return Path.Combine(ProgramFiles, "PowerShell", "Modules", "PwshPushpin"); }
        }

        internal static string Launchers {
            get { return Path.Combine(ModuleRoot, BuildInfo.Version, "Private", "Launcher"); }
        }

        internal static string Controller {
            get { return Path.Combine(Launchers, Manager); }
        }
    }
}
