using System;
using System.Collections.Generic;
using System.Diagnostics;

namespace PwshPushpin.Runtime {
    internal sealed class PoolRegistry : IDisposable {
        private readonly List<DesktopPool> pools = new();
        private readonly int idle;
        private readonly DesktopLevel level;

        internal PoolRegistry(ServiceOptions options) {
            idle = options.IdleSeconds;
            level = options.Policy.Level;
            try {
                var scheduling = new PreparationQueue();
                DispatchReader reader = null;
                foreach (var spec in options.Pools) {
                    var dispatcher = spec.Terminal ? null : (reader ??= new DispatchReader(options.Policy));
                    var profile = new WorkerProfile(spec, dispatcher, options.Policy.WorkerRoot);
                    pools.Add(new DesktopPool(profile, scheduling));
                }
            } catch {
                Dispose();
                throw;
            }
        }

        internal bool Idle {
            get {
                if (idle == 0) {
                    return false;
                }

                long now = Stopwatch.GetTimestamp();
                foreach (var pool in pools) {
                    if (!pool.IsIdle(now, idle)) {
                        return false;
                    }
                }

                return true;
            }
        }

        internal string Status() {
            var response = new PoolReport(level);
            foreach (var pool in pools) {
                pool.AppendStatus(response, idle);
            }

            return response.ToString();
        }

        public void Dispose() {
            foreach (var pool in pools) {
                pool.Dispose();
            }

            foreach (var pool in pools) {
                pool.Drain();
            }

            pools.Clear();
        }
    }
}
