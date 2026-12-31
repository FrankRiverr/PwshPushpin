using System;
using System.Collections.Generic;

namespace PwshPushpin.Runtime {
    internal sealed class PreparationQueue {
        private readonly Queue<Action> waiting = new();
        private int running;

        internal int Parallelism { get; } = Math.Max(1, Environment.ProcessorCount / 3);

        internal void Schedule(Action prepare) {
            lock (waiting) {
                waiting.Enqueue(prepare);
                if (running < Parallelism) {
                    running++;
                    PrewarmWire.Start(Run);
                }
            }
        }

        private void Run() {
            while (true) {
                Action prepare;
                lock (waiting) {
                    if (!waiting.TryDequeue(out prepare)) {
                        running--;
                        return;
                    }
                }

                prepare();
            }
        }
    }
}
