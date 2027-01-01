#if PUSHPIN_EXE || DESKTOP_CONTROLLER
using System;
using System.IO;

namespace PwshPushpin.Runtime {
    internal static class TaskEntry {
        internal static int Execute(string path, string group, bool cold = false) {
            try {
#if DESKTOP_CONTROLLER
                var package = Package.Open(path);
                var catalog = new DispatchReader(ControllerPolicy.Current);
                if (!catalog.Supports(package)) {
                    throw new InvalidDataException("The manager accepts recognized user templates only.");
                }

                group = cold ? null : group ?? package.Group ?? PrewarmGroup.Default;
#else
                var package = Package.ForLaunch(path);
                group = package.Group;
#endif
                bool redirected = WindowsConsole.Redirected(-11);
                var output = LaunchPlan.OutputFor(package, redirected);

                // Save the caller's output before connecting the interactive display.
                using (var target = output == LaunchOutput.Result ? Console.OpenStandardOutput() : null) {
                    var result = Run(package, output, redirected, group);
                    if (target != null) {
                        ReportWriter.WriteResult(target, result, package, path);
                    } else if (result.Message != null) {
                        Console.Error.WriteLine("Pushpin: " + result.Message);
                    }

                    return result.Code;
                }
            } catch (Exception ex) {
                Console.Error.WriteLine("Pushpin: " + ex.Message);
                return 1;
            }
        }

        private static Receipt Run(Package package, LaunchOutput output, bool redirected, string group) {
            try {
                string mode = package.WindowMode;
                if (mode == "Current" || (mode == "Auto" && !redirected)) {
                    WindowsConsole.AttachParent();
                }

                if (redirected && mode == "Current") {
                    WindowsConsole.ConnectDisplay();
                }

                return RuntimeHost.Run(LaunchPlan.ForTask(package, output), group);
            } catch (Exception ex) {
                var result = new Receipt("Unknown");
                result.Fail(ex);
                return result;
            }
        }
    }
}
#endif
