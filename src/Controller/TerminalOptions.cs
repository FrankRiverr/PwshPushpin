using System;
using System.Collections.Generic;
using System.Linq;

namespace PwshPushpin.Runtime {
    internal sealed class TerminalOptions {
        private const int MaxRefillMs = 2000;
        internal string CorePath { get; }
        internal string Group { get; }
        internal TerminalPreset Preset { get; }
        internal int RefillDelay { get; }
        internal bool Fresh { get; }
        internal bool Cold { get; }
        internal bool Profile { get; }
        internal bool Metrics { get; }

        internal TerminalOptions(ControllerOptions args, ControllerPolicy policy) {
            var flags = args.Flags("--cold", "--profile", "--preset", "--inherit", "--metrics",
                "--refill-ms", "--pwsh", "--group", "--config");
            var config = PoolConfiguration.Load(flags.GetValueOrDefault("--config"), policy);
            Group = flags.TryGetValue("--group", out string selected) ? PrewarmGroup.Normalize(selected) :
                config?.TerminalGroup ?? PrewarmGroup.Default;
            var target = config?.Pools.FirstOrDefault(p => p.Group == Group && p.Terminal);

            CorePath = EngineLocator.Resolve(flags.GetValueOrDefault("--pwsh") ?? config?.CorePath, true);
            Fresh = policy.ResolveFresh(flags.ContainsKey("--inherit") ? false : target?.Fresh);
            Profile = flags.ContainsKey("--profile");
            Cold = flags.ContainsKey("--cold");
            Metrics = flags.ContainsKey("--metrics");
            Preset = flags.TryGetValue("--preset", out string preset) ? new TerminalPreset(preset) : target?.Preset;
            if (Profile && Preset != null) {
                throw new ArgumentException("Set Profile in the preset instead of combining --profile and --preset.");
            }

            if (flags.TryGetValue("--refill-ms", out string delay)) {
                RefillDelay = ControllerOptions.Integer(delay);
                ValidateDelay(RefillDelay);
            }
        }

        internal static void ValidateDelay(int delay) {
            if (delay < 0 || delay > MaxRefillMs) {
                throw new ArgumentException($"Use a terminal refill delay from 0 to {MaxRefillMs} ms.");
            }
        }
    }
}
