using System;
using System.IO.Pipes;
using System.Security.Principal;

namespace PwshPushpin.Runtime {
    internal sealed class ControlRequest {
        internal static ControlRequest Status { get; } = new(ControlOperation.Status);
        internal static ControlRequest Stop { get; } = new(ControlOperation.Stop);

        private readonly ControlOperation operation;
        private readonly DesktopScope observation;

        private ControlRequest(ControlOperation operation) {
            this.operation = operation;
        }

        private ControlRequest(DesktopScope standard) : this(ControlOperation.Status) {
            observation = standard;
        }

        internal static string ReadLinkedStatus() {
            var standard = DesktopIdentity.Current.LinkedStandard();
            return standard == null ? null : new ControlRequest(standard).Send(out _);
        }

        internal string Send(out int pid) {
            pid = 0;
            string key = observation?.ControlKey ?? ControlProtocol.Key;
            var options = PipeOptions.Asynchronous;
            if (observation == null) {
                options |= PipeOptions.CurrentUserOnly;
            }

            using var pipe = new NamedPipeClientStream(".", key, PipeDirection.InOut,
                options, TokenImpersonationLevel.Identification);
            try {
                pipe.Connect(ControlProtocol.ConnectMs);
            } catch (TimeoutException) {
                return null;
            }

            using var deadline = PrewarmWire.Deadline(pipe, ControlProtocol.QueryMs);
            bool trusted = observation == null
                ? ControlProtocol.Peer.IsServer(pipe, out pid)
                : ControlProtocol.Peer.IsLinkedStatusServer(pipe, observation, out pid);
            if (!trusted) {
                throw new InvalidOperationException("Unexpected control endpoint.");
            }

            pipe.WriteByte((byte)operation);
            return ControlProtocol.Receive(pipe);
        }
    }
}
