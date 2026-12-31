using System;
using System.IO;
using System.IO.Pipes;
using System.Threading.Tasks;

namespace PwshPushpin.Runtime {
    // Each endpoint keeps a bounded set of pending asynchronous accepts.
    internal sealed class AdmissionPort : IDisposable {
        private readonly object sync = new object();
        private readonly string name;
        private readonly Action<NamedPipeServerStream> accept;
        private NamedPipeServerStream pending;
        private readonly Task loop;
        private bool stopped;

        internal AdmissionPort(string name, Action<NamedPipeServerStream> accept) {
            this.name = name;
            this.accept = accept;
            pending = DesktopChannel.Create(name, false);
            loop = Listen();
        }

        private async Task Listen() {
            while (true) {
                NamedPipeServerStream current;
                lock (sync) {
                    if (stopped) {
                        return;
                    }

                    current = pending;
                }

                try {
                    await current.WaitForConnectionAsync().ConfigureAwait(false);
                    lock (sync) {
                        if (stopped) {
                            return;
                        }

                        pending = DesktopChannel.Create(name, false);
                    }

                    accept(current);
                } catch (Exception ex) when (ex is IOException || ex is ObjectDisposedException || ex is OperationCanceledException) {
                    await current.DisposeAsync().ConfigureAwait(false);
                    lock (sync) {
                        if (stopped) {
                            return;
                        }

                        if (current == pending) {
                            pending = DesktopChannel.Create(name, false);
                        }
                    }
                }
            }
        }

        public void Dispose() {
            lock (sync) {
                stopped = true;
                pending.Dispose();
            }

            loop.GetAwaiter().GetResult();
        }
    }
}
