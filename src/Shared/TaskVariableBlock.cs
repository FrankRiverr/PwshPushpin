#if !PUSHPIN_EXE
using System;
using System.IO;
using System.IO.Compression;
using System.Text;

#if LOCAL_ENGINE
namespace PwshPushpin.LocalEngine {
#else
namespace PwshPushpin.Runtime {
#endif
    internal static class TaskVariableBlock {
        internal const int Threshold = 64 * 1024;

        internal static string Read(BinaryReader reader, Encoding encoding) {
            int expected = reader.ReadInt32();
            int length = reader.ReadInt32();
            var stream = reader.BaseStream;
            if (expected < Threshold || expected > TaskLimits.MaxPackageBytes ||
                length <= 0 || length >= expected || length > stream.Length - stream.Position ||
                stream.Length - length + expected > TaskLimits.MaxPackageBytes) {
                throw new InvalidDataException("Invalid compressed variable size.");
            }

            var data = reader.ReadBytes(length);
            var raw = new byte[expected];
            try {
                using (var input = new DeflateStream(new MemoryStream(data, false), CompressionMode.Decompress)) {
                    int position = 0;
                    while (position < expected) {
                        int count = input.Read(raw, position, expected - position);
                        if (count <= 0) {
                            throw new InvalidDataException("Incomplete variable snapshot.");
                        }

                        position += count;
                    }

                    if (input.ReadByte() != -1) {
                        throw new InvalidDataException("Expanded variable snapshot exceeds the expected size.");
                    }
                }

                return encoding.GetString(raw);
            } finally {
                Array.Clear(raw, 0, raw.Length);
                Array.Clear(data, 0, data.Length);
            }
        }
    }
}
#endif
