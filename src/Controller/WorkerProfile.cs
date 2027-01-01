using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;

namespace PwshPushpin.Runtime {
    internal sealed class WorkerProfile {
        private readonly StartupEnvironment startup;
        internal PoolSpec Spec { get; }
        internal string WorkerRoot { get; }
        internal string Caller => Spec.CorePath;
        internal string Group => Spec.Group;
        internal readonly DispatchReader Reader;
        private readonly DateTime engineWrite;
        private readonly long engineSize;
        internal readonly string Engine, Key, Temp;
        internal readonly string InitialModulePath;
        private readonly Dictionary<string, string> editorSeed;

        internal WorkerProfile(PoolSpec spec, DispatchReader dispatch, string workerRoot) {
            Spec = spec;
            WorkerRoot = workerRoot;
            Reader = dispatch;
            Engine = spec.Engine switch {
                "pwsh" => Caller,
                "powershell" => Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                _ => throw new ArgumentException("Select pwsh or powershell.")
            };

            var file = new FileInfo(Engine);
            if (!file.Exists) {
                throw new FileNotFoundException("The selected PowerShell engine is not installed.");
            }

            Key = PrewarmGroup.Endpoint(Engine, Group, spec.Terminal);
            Temp = Path.GetTempPath();
            engineWrite = file.LastWriteTimeUtc;
            engineSize = file.Length;
            var baseline = TerminalEnvironment.Load(spec.Fresh);
            baseline.TryGetValue("PSModulePath", out InitialModulePath);
            if (spec.Terminal) {
                editorSeed = baseline;
            }

            startup = new StartupEnvironment(baseline);
        }

        internal ProcessStartInfo StartInfo(string root) {
            bool editor = Spec.Terminal;
            string args = "-NoLogo -NoProfile " + (editor ? "-NoExit " : "") + "-File \"" +
                Path.Combine(root, "Wait.ps1") + "\"" + (editor ? " -PrepareEditor" : "");
            var info = new ProcessStartInfo(Engine, args) {
                WorkingDirectory = Path.GetDirectoryName(Engine),
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            info.EnvironmentVariables.Clear();
            if (editor) {
                if (Spec.PrepareInput) {
                    info.Arguments += " -PrepareInput";
                }

                if (Spec.Preset != null) {
                    info.Arguments += Spec.Preset.WorkerArguments;
                }

                foreach (var item in editorSeed) {
                    info.EnvironmentVariables[item.Key] = item.Value;
                }

                return info;
            }

            startup.Apply(info);
            info.EnvironmentVariables["TEMP"] = info.EnvironmentVariables["TMP"] = Temp;
            info.EnvironmentVariables["PATH"] = Path.GetDirectoryName(Engine) + ";" + Environment.SystemDirectory;
            if (InitialModulePath != null) {
                info.EnvironmentVariables["PSModulePath"] = InitialModulePath;
            }

            return info;
        }

        internal string Mismatch(LaunchPlan plan) {
            if (!DesktopRequest.Eligible(plan) || !DesktopIdentity.Current.Available) {
                return "Policy";
            }

            var task = plan.Package.Data;
            if (!String.Equals(task.Engine, Engine, StringComparison.OrdinalIgnoreCase)) {
                return "EngineOrBuild";
            }

            return VerifyStart(task.Environment, task.DirectoryName);
        }

        internal string VerifyStart(IDictionary<string, string> environment, string directory) {
            var file = new FileInfo(Engine);
            if (!file.Exists || file.LastWriteTimeUtc != engineWrite || file.Length != engineSize || !Directory.Exists(Temp)) {
                return "HostChanged";
            }

            if (!Directory.Exists(directory)) {
                return "MissingDirectory";
            }

            return startup.Mismatch(environment);
        }
    }
}
