using System;
using System.IO;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;

namespace PwshPushpin.Runtime {
    internal sealed class SessionDirectory : IDisposable {
        internal const string Prefix = "PwshPushpin-";
        internal readonly string Root;

        private readonly IRunnerFiles files;

        internal SessionDirectory(string temporaryRoot = null, IRunnerFiles runners = null) {
            files = runners ?? ManifestRunnerFiles.Instance;
            Root = NewSession(temporaryRoot ?? Path.GetTempPath());
        }

        internal string ReportPath {
            get {
                return Path.Combine(Root, "Report.dat");
            }
        }

        private static readonly Encoding Utf8 = new UTF8Encoding(true, true);
        internal static bool OwnsFile(string name) {
            return Array.IndexOf(Files, name) >= 0;
        }

        private static readonly string[] Files = {
            "Session.dat", "Report.tmp", "Report.dat", "Task.ps1", "Functions.ps1",
            "Run.ps1", "Debug.ps1", "Execute.ps1", "Shell.pid", "Pushpin.LocalEngine.dll", "Wait.ps1", "Preset.ps1"
        };

        private static string NewSession(string temporaryRoot) {
            string root = Path.Combine(temporaryRoot, Prefix + Guid.NewGuid().ToString("N"));
            if (Directory.Exists(root)) {
                throw new IOException("Unexpected existing task directory.");
            }

            var security = new DirectorySecurity();
            security.SetAccessRuleProtection(true, false);
            using (var identity = WindowsIdentity.GetCurrent()) {
                var owner = identity.User;
#if DESKTOP_CONTROLLER
                if (DesktopIdentity.Current.Elevated) {
                    owner = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
                    security.SetOwner(owner);
                    Grant(security, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null));
                }
#endif
                Grant(security, owner);
            }

            WindowsConsole.CreateDirectory(root, security.GetSecurityDescriptorBinaryForm());
            return root;
        }

        private static void Grant(DirectorySecurity security, SecurityIdentifier account) {
            security.AddAccessRule(new FileSystemAccessRule(account, FileSystemRights.FullControl,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
                PropagationFlags.None, AccessControlType.Allow));
        }

        internal void Prepare(LaunchPlan plan) {
            Extract("Pushpin.LocalEngine.dll", "Pushpin.LocalEngine.dll");
            PrepareScripts(plan);
            File.WriteAllBytes(Path.Combine(Root, "Session.dat"), plan.Package.SessionBlob);
        }

#if !PUSHPIN_EXE
        internal void PrepareStandby(bool preset = false) {
            if (preset) {
                Extract("Preset.ps1", "Preset.ps1");
            }

            Extract("Wait.ps1", "Wait.ps1");
            Extract("Pushpin.LocalEngine.dll", "Pushpin.LocalEngine.dll");
        }
#endif

        internal void PrepareScripts(LaunchPlan plan) {
            Extract(plan.Runner, "Run.ps1");
            if (plan.KeepOpen) {
                Extract("Debug.ps1", "Debug.ps1");
            }

            if (plan.Batch) {
                Extract("Execute.ps1", "Execute.ps1");
            }

            var package = plan.Package;
            WriteFunctions(package.Data);
            File.WriteAllText(Path.Combine(Root, "Task.ps1"), TaskScript.ForExecution(package.Data), Utf8);
        }

        private void Extract(string resource, string name) {
            using (var input = files.Open(resource)) {
                using (var file = File.Open(Path.Combine(Root, name), FileMode.CreateNew, FileAccess.Write, FileShare.Read)) {
                    if (input == null) {
                        throw new InvalidDataException("Missing runner file.");
                    }

                    input.CopyTo(file);
                }
            }
        }

        private void WriteFunctions(TaskData task) {
            var functions = new StringBuilder();
            foreach (var f in task.Functions) {
                if (!Regex.IsMatch(f.Key, @"\A[\p{L}_][\w.-]*\z")) {
                    throw new InvalidDataException("Unsupported function name.");
                }

                functions.Append("function global:").Append(f.Key).AppendLine(" {").AppendLine(f.Value).AppendLine("}");
            }

            if (functions.Length != 0) {
                File.WriteAllText(Path.Combine(Root, "Functions.ps1"), functions.ToString(), Utf8);
            }
        }

        public void Dispose() {
            // Never traverse task-created files, symbolic links or child directories.
            try {
                if (!Directory.Exists(Root) ||
                    (File.GetAttributes(Root) & FileAttributes.ReparsePoint) != 0) {
                    return;
                }

                foreach (string file in Files) {
                    try {
                        File.Delete(Path.Combine(Root, file));
                    } catch (IOException) {
                    } catch (UnauthorizedAccessException) {
                    }
                }

                Directory.Delete(Root, false);
            } catch (IOException) {
                Console.Error.WriteLine("Pushpin: temporary files remain in " + Root);
            } catch (UnauthorizedAccessException) {
                Console.Error.WriteLine("Pushpin: unable to clean " + Root);
            }
        }
    }
}
