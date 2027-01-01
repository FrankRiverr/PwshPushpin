using System;
using System.IO;
using System.IO.Pipes;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal sealed class ControlServer {
        private const int IdleCheckMs = 500;
        private readonly string maintenanceFile = Path.Combine(AppContext.BaseDirectory, MachineLayout.Maintenance);
        private volatile bool closing;
        private bool Closing => closing || File.Exists(maintenanceFile);

        internal int Serve(ServiceOptions options) {
            using var reservation = new EventWaitHandle(false, EventResetMode.ManualReset,
                @"Local\" + ControlProtocol.Key, out bool created);
            if (!created) {
                throw new InvalidOperationException("Another desktop controller owns this session.");
            }

            StandbyLease.RecoverAbandoned(options.Policy.WorkerRoot);
            using var registry = new PoolRegistry(options);
            Console.CancelKeyPress += Cancel;
            try {
                Listen(registry);
            } finally {
                Console.CancelKeyPress -= Cancel;
            }

            return 0;
        }

        private void Cancel(object sender, ConsoleCancelEventArgs args) {
            args.Cancel = true;
            closing = true;
        }

        private void Listen(PoolRegistry registry) {
            while (!Closing && !registry.Idle) {
                using var pipe = DesktopChannel.Create(ControlProtocol.Key, true);
                var pending = pipe.WaitForConnectionAsync();
                while (!pending.Wait(IdleCheckMs)) {
                    if (Closing || registry.Idle) {
                        return;
                    }
                }

                try {
                    Respond(pipe, registry);
                } catch (Exception ex) when (ex is IOException or InvalidOperationException or OperationCanceledException or
                        UnauthorizedAccessException or System.ComponentModel.Win32Exception or ArgumentException) {
                    // A status client can disconnect without affecting active tasks.
                }
            }
        }

        private void Respond(NamedPipeServerStream pipe, PoolRegistry registry) {
            using var deadline = PrewarmWire.Deadline(pipe, ControlProtocol.ResponseMs);
            switch (pipe.ReadByte()) {
                case (byte)ControlOperation.Stop when ControlProtocol.Peer.IsClient(pipe, out _):
                    closing = true;
                    break;
                case (byte)ControlOperation.Status when ControlProtocol.Peer.IsClient(pipe, out _):
                    break;
                default:
                    return;
            }

            ControlProtocol.Send(pipe, closing ? "Draining committed tasks." : registry.Status());
        }
    }
}
