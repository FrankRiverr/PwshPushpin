using System;
using System.IO;
using System.IO.Compression;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class CompressedVariables : IDisposable {
        private const int LengthFields = 2 * sizeof(int);
        private const int MinimumSavingDivisor = 8;
        private readonly byte[] bytes;
        private readonly int originalLength;

        private CompressedVariables(byte[] data, int length) {
            bytes = data;
            originalLength = length;
        }

        internal static CompressedVariables TryPack(string value, Encoding encoding) {
            if (String.IsNullOrEmpty(value)) {
                return null;
            }

            int size = encoding.GetByteCount(value);
            if (size < TaskVariableBlock.Threshold) {
                return null;
            }

            if (size > TaskLimits.MaxPackageBytes) {
                throw new InvalidDataException("The original variable snapshot exceeds the package limit.");
            }

            var raw = encoding.GetBytes(value);
            try {
                using (var buffer = new MemoryStream()) {
                    try {
                        using (var output = new DeflateStream(buffer, CompressionLevel.Optimal, true)) {
                            output.Write(raw, 0, raw.Length);
                        }

                        if ((size - buffer.Length - LengthFields) * MinimumSavingDivisor < size) {
                            return null;
                        }

                        return new CompressedVariables(buffer.ToArray(), size);
                    } finally {
                        Array.Clear(buffer.GetBuffer(), 0, (int)buffer.Length);
                    }
                }
            } finally {
                Array.Clear(raw, 0, raw.Length);
            }
        }

        internal void Write(BinaryWriter writer) {
            writer.Write(originalLength);
            writer.Write(bytes.Length);
            writer.Write(bytes);
        }

        internal void ValidateSize(long length) {
            if (length - bytes.Length + originalLength > TaskLimits.MaxPackageBytes) {
                throw new InvalidDataException("The expanded session exceeds the package limit.");
            }
        }

        public void Dispose() {
            Array.Clear(bytes, 0, bytes.Length);
        }
    }
}
