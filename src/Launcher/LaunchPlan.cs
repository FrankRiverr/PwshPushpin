using System;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class LaunchPlan {
        internal readonly Package Package;
        internal readonly string Mode;
        internal readonly bool KeepOpen;
        internal readonly bool Capture;
        internal readonly bool Batch;

        internal readonly byte[] Input;
        internal readonly string Runner;

        private readonly bool textInput;
        private readonly bool objects;

        internal LaunchPlan(Package package, string mode, bool retain, bool capture,
            byte[] input, bool textInput, bool objects) {
            Package.ValidatePolicy(mode, retain);
            if (IsInteractive(mode) && input != null) {
                throw new InvalidOperationException("An interactive task uses the console.");
            }

            if (package.Data.Administrator &&
                !new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator)) {
                throw new UnauthorizedAccessException("The task requires an elevated caller. No task was started.");
            }

            Package = package;
            Mode = mode;
            KeepOpen = retain;
            Capture = capture;

            Input = input;
            this.textInput = textInput;
            this.objects = objects;
            Batch = capture && !IsInteractive(mode);

            var task = package.Data;
            bool quick = task.Compact && !capture && !retain && mode != "NewWindow" && !task.LoadProfile;
            Runner = Batch ? "Batch.ps1" : quick ? "Quick.ps1" : "Direct.ps1";
        }

        internal static bool IsInteractive(string mode) {
            return mode == "NewWindow" || mode == "NewConsole" || mode == "Current";
        }

        internal void VerifyDependencies() {
            foreach (var file in Package.Data.Dependencies) {
                if (!File.Exists(file.Key)) {
                    throw new FileNotFoundException("Pushpin dependency missing: " + file.Key);
                }

                using (var inputFile = File.OpenRead(file.Key)) {
                    using (var hash = SHA256.Create()) {
                        var actual = BitConverter.ToString(hash.ComputeHash(inputFile)).Replace("-", "");
                        if (actual != file.Value) {
                            throw new InvalidDataException("Pushpin dependency changed: " + file.Key + ". Regenerate the task.");
                        }
                    }
                }
            }
        }

        internal ProcessStartInfo CreateStartInfo(string root) {
            var task = Package.Data;
            string leaf = Path.GetFileName(task.Engine);
            if (!String.Equals(leaf, "pwsh.exe", StringComparison.OrdinalIgnoreCase) &&
                !String.Equals(leaf, "powershell.exe", StringComparison.OrdinalIgnoreCase)) {
                throw new InvalidDataException("A PowerShell engine is required.");
            }

            if (!Path.IsPathRooted(task.Engine) || !File.Exists(task.Engine)) {
                throw new FileNotFoundException("Recorded engine unavailable.");
            }

            if (!Directory.Exists(task.DirectoryName)) {
                throw new DirectoryNotFoundException("Recorded working directory unavailable.");
            }

            var info = new ProcessStartInfo(task.Engine, Arguments(root)) {
                WorkingDirectory = task.DirectoryName,
                UseShellExecute = false,
                CreateNoWindow = Mode == "Hidden" || (Mode == "Auto" && Capture),
                RedirectStandardInput = Input != null,
                RedirectStandardOutput = Batch,
                RedirectStandardError = Batch
            };

            info.EnvironmentVariables.Clear();

            foreach (var item in task.Environment) {
                info.EnvironmentVariables[item.Key] = item.Value;
            }

            return info;
        }

        private string Arguments(string root) {
            // A batch profile belongs to the executing runspace, never both hosts.
            var args = new StringBuilder("-NoLogo");
            if (objects) {
                args.Append(" -OutputFormat XML");
            }

            if (!Package.Data.LoadProfile || Batch) {
                args.Append(" -NoProfile");
            }

            if (KeepOpen) {
                args.Append(" -NoExit");
            }

            args.Append(" -File \"").Append(Path.Combine(root, "Run.ps1")).Append("\"");
            args.Append(" -TaskId ").Append(Package.TaskId).Append(" -Mode ").Append(Mode);
            args.Append(" -SessionKey ").Append(Package.SessionKey);

            if (KeepOpen) {
                args.Append(" -KeepOpen");
            }

            if (!Batch) {
                args.Append(" -Echo");
            }

            if (textInput) {
                args.Append(" -TextInput");
            }

            if (Capture) {
                args.Append(" -CaptureResult");
            }

            if (Batch && Package.Data.LoadProfile) {
                args.Append(" -BatchProfile");
            }

            if (Batch && Package.Data.Compact) {
                args.Append(" -Compact");
            }

            return args.ToString();
        }
    }
}
