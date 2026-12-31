using System;
using System.IO;
using System.Text;

namespace PwshPushpin {
    internal sealed class StandbyAssignment {
        internal const byte Ready = 0x52, Bound = 0x42, Commit = 0x43;
        internal const byte Reserved = 0x53, Decoding = 0x44, Restoring = 0x45;
        internal const byte Unprotecting = 0x55, Parsing = 0x46;
        private const byte Task = 1, ConsoleTask = 2, Interactive = 3;
        private const int IdSize = 64;
        private const int SizeOffset = 2 + 2 * IdSize;
        internal const int HeaderSize = SizeOffset + sizeof(int);

        private readonly byte[] header;

        internal StandbyAssignment(byte[] header) {
            if (header.Length != HeaderSize || (header[0] != Task && header[0] != ConsoleTask && header[0] != Interactive)) {
                throw new InvalidDataException("Invalid standby header.");
            }

            this.header = header;
            if (BodyLength <= 0 || BodyLength > TaskLimits.MaxPackageBytes) {
                throw new InvalidDataException("Invalid handoff body length.");
            }
        }

        internal bool Terminal { get { return header[0] == Interactive; } }
        internal bool NeedsConsole { get { return header[0] == ConsoleTask; } }
        internal int Client { get { return BitConverter.ToInt32(header, 1); } }
        internal int BodyLength { get { return BitConverter.ToInt32(header, SizeOffset); } }
        internal byte Flags { get { return header[1]; } }
        internal string TaskId { get { return ReadId(2); } }
        internal string SessionKey { get { return ReadId(2 + IdSize); } }

        private string ReadId(int offset) {
            for (int i = offset; i < offset + IdSize; i++) {
                if (!Uri.IsHexDigit((char)header[i])) {
                    throw new InvalidDataException("Invalid assignment identity.");
                }
            }

            return Encoding.ASCII.GetString(header, offset, IdSize);
        }

        internal static byte[] ForTerminal(int client, int size) {
            var bytes = new byte[HeaderSize];
            bytes[0] = Interactive;
            BitConverter.GetBytes(client).CopyTo(bytes, 1);
            BitConverter.GetBytes(size).CopyTo(bytes, SizeOffset);
            return bytes;
        }

        internal static byte[] ForTask(string id, string key, byte flags, ConsoleTarget console, int size) {
            if (id.Length != IdSize || key.Length != IdSize) {
                throw new InvalidDataException("Invalid assignment identity length.");
            }

            var bytes = new byte[HeaderSize + (console == null ? 0 : ConsoleTarget.Size)];
            bytes[0] = console == null ? Task : ConsoleTask;
            bytes[1] = flags;
            Encoding.ASCII.GetBytes(id, 0, IdSize, bytes, 2);
            Encoding.ASCII.GetBytes(key, 0, IdSize, bytes, 2 + IdSize);
            BitConverter.GetBytes(size).CopyTo(bytes, SizeOffset);
            if (console != null) {
                console.WriteTo(bytes, HeaderSize);
            }

            return bytes;
        }
    }

    internal sealed class ConsoleTarget {
        internal const byte Device = 3, Pipe = 4;
        internal const int Streams = 3;
        internal const int Size = sizeof(int) + Streams;

        internal readonly int Client;
        private readonly byte[] streams;

        internal ConsoleTarget(int client, byte input = Device, byte output = Device, byte error = Device) {
            Client = client;
            streams = new byte[] { input, output, error };
        }

        internal bool IsConsole(int index) {
            return streams[index] == Device;
        }

        internal static ConsoleTarget Read(byte[] bytes) {
            if (bytes.Length != Size) {
                throw new InvalidDataException("Invalid console target.");
            }

            const int offset = sizeof(int);
            return new ConsoleTarget(BitConverter.ToInt32(bytes, 0), bytes[offset], bytes[offset + 1], bytes[offset + 2]);
        }

        internal void WriteTo(byte[] buffer, int offset) {
            BitConverter.GetBytes(Client).CopyTo(buffer, offset);
            streams.CopyTo(buffer, offset + sizeof(int));
        }
    }
}
