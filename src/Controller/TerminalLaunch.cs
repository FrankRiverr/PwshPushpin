using System;
using System.IO;
using System.IO.Pipes;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class TerminalLaunch : IDisposable {
        internal const int AttachMs = 1800;
        internal const int OfferMs = AttachMs + 500;
        internal const int ClientMs = OfferMs + 300;

        internal int Client { get; private init; }
        internal long SourceUs { get; private init; }
        internal int RefillDelay { get; private init; }
        internal byte[] Body { get; private set; }

        internal static TerminalLaunch Read(PipeStream pipe) {
            if (!DesktopIdentity.IsController(pipe, true, ControlProtocol.Digest, out int client)) {
                throw new InvalidDataException("Unexpected terminal client.");
            }

            using var reader = new BinaryReader(pipe, Encoding.UTF8, true);
            int length = reader.ReadInt32();
            if (length <= 0 || length > TerminalPayload.MaxLength) {
                throw new InvalidDataException("Invalid terminal frame size.");
            }

            long sourceUs = reader.ReadInt64();
            int delay = reader.ReadInt32();
            TerminalOptions.ValidateDelay(delay);
            var data = reader.ReadBytes(length);
            if (data.Length != length || PrewarmWire.Peer(pipe, true) != client) {
                Array.Clear(data);
                throw new EndOfStreamException();
            }

            return new TerminalLaunch { Client = client, SourceUs = sourceUs, RefillDelay = delay, Body = data };
        }

        internal string Mismatch(WorkerProfile profile) {
            var data = TerminalPayload.Read(Body);
            if (!string.Equals(data.Engine, profile.Engine, StringComparison.OrdinalIgnoreCase)) {
                return "EngineOrBuild";
            }

            if (data.PresetId != (profile.Spec.Preset?.Id ?? "") || (profile.Spec.Preset != null && data.LoadProfile)) {
                return "Preset";
            }

            data.Values.TryGetValue("PSModulePath", out string rawModulePath);
            if (profile.InitialModulePath != rawModulePath) {
                return "Startup:PSModulePath";
            }

            return profile.VerifyStart(data.Values, data.DirectoryName);
        }

        public void Dispose() {
            if (Body != null) {
                Array.Clear(Body);
                Body = null;
            }
        }
    }
}
