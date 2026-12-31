using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Text;

namespace PwshPushpin.Runtime {
    // Queue and exit notifications use the owning pool's lock.
    internal sealed class StandbyQueue {
        private const int StatusLimit = 8192;
        private readonly LinkedList<PreparedProcess> ready = new();
        private readonly Dictionary<Process, LinkedListNode<PreparedProcess>> index = new();
        private readonly EventHandler onExit;

        internal StandbyQueue(EventHandler onExit) {
            this.onExit = onExit;
        }

        internal int Count => ready.Count;
        internal int NextId => ready.First?.Value.Child.Id ?? 0;

        internal void Publish(PreparedProcess worker, bool first = false) {
            var child = worker.Child;
            child.Exited += onExit;
            try {
                child.EnableRaisingEvents = true;
                // HasExited can raise Exited synchronously. Do not index a dead child.
                if (child.HasExited) {
                    throw new InvalidOperationException("The standby exited before it could be queued.");
                }

                var node = new LinkedListNode<PreparedProcess>(worker);
                index.Add(child, node);
                if (first) {
                    ready.AddFirst(node);
                } else {
                    ready.AddLast(node);
                }
            } catch {
                child.Exited -= onExit;
                throw;
            }
        }

        internal PreparedProcess Take() {
            return ready.First == null ? null : Remove(ready.First.Value.Child);
        }

        internal PreparedProcess Remove(Process child) {
            if (!index.Remove(child, out var node)) {
                return null;
            }

            ready.Remove(node);
            child.Exited -= onExit;
            return node.Value;
        }

        internal string ReadyIds() {
            var ids = new StringBuilder();
            foreach (var worker in ready) {
                if (ids.Length > StatusLimit) {
                    ids.Append("|...");
                    break;
                }

                if (ids.Length != 0) {
                    ids.Append('|');
                }

                ids.Append(worker.Child.Id);
            }

            return ids.ToString();
        }
    }
}
