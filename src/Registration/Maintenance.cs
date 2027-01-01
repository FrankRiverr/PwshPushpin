using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Security.Principal;
using System.Threading;

namespace PwshPushpin.Registration {
    internal static class Maintenance {
        private static bool Running(Installation install) {
            var processes = Process.GetProcessesByName(Path.GetFileNameWithoutExtension(Installation.Manager));
            try {
                foreach (var process in processes) {
                    try {
                        if (String.Equals(process.MainModule.FileName, install.ManagerPath, StringComparison.OrdinalIgnoreCase)) {
                            return true;
                        }
                    } catch (Win32Exception ex) {
                        if (ex.NativeErrorCode == 5 && !install.Machine) {
                            continue;
                        }

                        if (!process.HasExited) {
                            throw;
                        }
                    } catch (InvalidOperationException) {
                        // The process exited during the check.
                    }
                }
            } finally {
                foreach (var process in processes) {
                    process.Dispose();
                }
            }

            return false;
        }

        internal static void Drain(Installation install) {
            if (!Running(install)) {
                return;
            }

            using (new FileStream(install.Signal, FileMode.CreateNew, FileAccess.Write,
                    FileShare.Read | FileShare.Delete, 1, FileOptions.DeleteOnClose)) {
                var timer = Stopwatch.StartNew();
                while (Running(install)) {
                    if (timer.Elapsed >= TimeSpan.FromSeconds(30)) {
                        throw new IOException("Close the active Pushpin terminals or tasks before removing this installation.");
                    }

                    Thread.Sleep(200);
                }
            }
        }

        internal static int Login(Installation install) {
            using (var identity = WindowsIdentity.GetCurrent()) {
                if (File.Exists(install.Signal) || identity.IsSystem ||
                        new WindowsPrincipal(identity).IsInRole(WindowsBuiltInRole.Administrator)) {
                    return 0;
                }
            }

            var start = new ProcessStartInfo(install.ManagerPath, "start") {
                UseShellExecute = false,
                WorkingDirectory = install.DirectoryName,
                CreateNoWindow = true
            };

            using (var manager = Process.Start(start)) {
                manager.WaitForExit();
                return manager.ExitCode;
            }
        }
    }
}
