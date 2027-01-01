using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PwshPushpin.Runtime {
    internal sealed class ServiceOptions {
        internal ControllerPolicy Policy { get; }
        internal IReadOnlyList<PoolSpec> Pools { get; }
        internal int IdleSeconds { get; }
        internal string ServeArguments { get; }

        private ServiceOptions(ControllerPolicy policy, IReadOnlyList<PoolSpec> pools, int idleSeconds, string arguments) {
            foreach (var engine in pools.Where(p => p.Engine == "pwsh").Select(p => p.CorePath).Distinct()) {
                policy.CheckFile(engine);
            }

            Policy = policy;
            Pools = pools;
            IdleSeconds = policy.IdleTimeout(idleSeconds);
            ServeArguments = arguments;
        }

        internal static ServiceOptions Parse(ControllerOptions args, ControllerPolicy policy) {
            string selection = args.Next()?.ToLowerInvariant();
            string idle = args.Next();
            string path = args.Next();
            var options = args.Flags("--slots", "--fresh", "--config", "--group");

            bool inline = selection != null || options.Keys.Any(k => k != "--config");
            if (inline && options.ContainsKey("--config")) {
                throw new ArgumentException("Do not combine inline pool settings and --config.");
            }

            if (!inline) {
                var config = PoolConfiguration.Load(options.GetValueOrDefault("--config"), policy);
                if (config != null) {
                    return new ServiceOptions(policy, config.Pools, config.IdleSeconds, " --config \"" + config.FileName + "\"");
                }
            }

            int seconds = idle == null ? 0 : ControllerOptions.Integer(idle);
            bool fresh = policy.ResolveFresh(inline ? options.ContainsKey("--fresh") : null);
            return Inline(policy, selection ?? "both", seconds, path, fresh, options);
        }

        private static ServiceOptions Inline(ControllerPolicy policy, string selection, int idle, string path,
                bool fresh, Dictionary<string, string> options) {
            if (selection is not ("both" or "pwsh" or "powershell")) {
                throw new ArgumentException("Choose both, pwsh or powershell.");
            }

            string core = EngineLocator.Resolve(path, selection != "powershell");
            string group = PrewarmGroup.Normalize(options.GetValueOrDefault("--group", PrewarmGroup.Default));
            var counts = options.GetValueOrDefault("--slots", "1").Split(',');
            if (counts.Length > 2) {
                throw new ArgumentException("Use --slots N or --slots pwshCount,powershellCount.");
            }

            var pools = new List<PoolSpec>();
            if (selection != "powershell") {
                pools.Add(PoolSpec.ForTasks(group, "pwsh", ControllerOptions.Integer(counts[0]), fresh, core));
            }

            if (selection != "pwsh") {
                pools.Add(PoolSpec.ForTasks(group, "powershell", ControllerOptions.Integer(counts[^1]), fresh, core));
            }

            string arguments = " " + selection + " " + idle.ToString(CultureInfo.InvariantCulture) +
                (core == null ? "" : " \"" + core + "\"") + " --group " + group +
                " --slots " + string.Join(",", counts) + (fresh ? " --fresh" : "");
            return new ServiceOptions(policy, pools.AsReadOnly(), idle, arguments);
        }
    }
}
