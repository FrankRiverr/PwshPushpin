using System;
using System.IO;

namespace PwshPushpin.Runtime {
    // All entry points resolve pool settings against the same desktop.
    internal sealed class ControllerPolicy {
        private const int ElevatedIdleSeconds = 600;
        private readonly DesktopScope scope;

        internal static ControllerPolicy Current { get; } = new(DesktopIdentity.Current.Scope);
        internal DesktopLevel Level => scope.Level;
        private bool Elevated => Level == DesktopLevel.Elevated;
        internal string WorkerRoot { get; }
        internal string ConfigPath { get; }

        internal ControllerPolicy(DesktopScope scope) {
            this.scope = scope;
            WorkerRoot = Elevated ? AppContext.BaseDirectory : Path.GetTempPath();
            var folder = Elevated
                ? Path.Combine(MachineLayout.ProgramFiles, "PwshPushpin", scope.User)
                : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PwshPushpin");

            ConfigPath = Path.Combine(folder, "prewarm.json");
        }

        internal int IdleTimeout(int seconds) {
            return Elevated && seconds == 0 ? ElevatedIdleSeconds : seconds;
        }

        internal bool ResolveFresh(bool? requested) {
            if (Elevated && requested == true) {
                throw new ArgumentException("Elevated prewarm uses the calling environment. Remove --fresh or set environment to inherit.");
            }

            return requested ?? !Elevated;
        }

        internal void CheckPreload(bool prepareInput, string preset) {
            if (Elevated && (prepareInput || preset != null)) {
                throw new ArgumentException("Elevated standby terminals cannot preload a preset or editor.");
            }
        }

        internal void CheckFile(string path) {
            if (Elevated) {
                ElevatedStorage.CheckFile(path);
            }
        }

        internal DemandConsent RequireConsentStore() {
            if (!Elevated || !string.Equals(Environment.ProcessPath, MachineLayout.Controller, StringComparison.OrdinalIgnoreCase)) {
                throw new InvalidOperationException("Use the installed controller from an elevated interactive desktop.");
            }

            CheckFile(Environment.ProcessPath);
            return new DemandConsent(scope.User);
        }
    }
}
