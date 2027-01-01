using System;
using System.IO;
using System.IO.Pipes;
using System.Text;

namespace PwshPushpin.Runtime {
    internal enum ControlOperation : byte {
        Status = 1, Stop = 2
    }

    internal static class ControlProtocol {
        internal const int ConnectMs = 120;
        internal const int ResponseMs = 2000;
        internal const int QueryMs = ResponseMs + PrewarmWire.ReplyMarginMs;
        private const int MaxResponseBytes = 16 * 1024 * 1024;
        private static readonly Lazy<string> digest = new(() => TaskDigest.FromFile(Environment.ProcessPath));
        private static readonly Lazy<DesktopControllerPeer> peer = new(() => new DesktopControllerPeer(Digest));

        internal static string Digest => digest.Value;
        internal static DesktopControllerPeer Peer => peer.Value;
        internal static string Key => DesktopIdentity.Current.Scope.ControlKey;

        internal static void Send(PipeStream pipe, string response) {
            var data = Encoding.UTF8.GetBytes(response);
            using var writer = new BinaryWriter(pipe, Encoding.UTF8, true);
            writer.Write(data.Length);
            writer.Write(data);
            writer.Flush();
            pipe.ReadByte();
        }

        internal static string Receive(PipeStream pipe) {
            using var reader = new BinaryReader(pipe, Encoding.UTF8, true);
            var data = PrewarmWire.ReadBytes(reader, reader.ReadInt32(), MaxResponseBytes);
            pipe.WriteByte(PrewarmWire.Ready);
            return Encoding.UTF8.GetString(data);
        }
    }
}
