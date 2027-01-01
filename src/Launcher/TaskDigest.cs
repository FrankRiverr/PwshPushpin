using System;
using System.IO;
using System.Security.Cryptography;

namespace PwshPushpin.Runtime {
    // Launcher templates and the module target .NET Framework. Only the controller targets modern .NET.
    internal static class TaskDigest {
        internal static byte[] Compute(byte[] bytes) {
            return Compute(bytes, 0, bytes.Length);
        }

        internal static byte[] Compute(byte[] bytes, int offset, int length) {
#if DESKTOP_CONTROLLER
            return SHA256.HashData(bytes.AsSpan(offset, length));
#else
            using (var algorithm = SHA256.Create()) {
                return algorithm.ComputeHash(bytes, offset, length);
            }
#endif
        }

#if !STANDARD_PUSHPIN
        internal static string FromFile(string path) {
            using (var file = File.OpenRead(path)) {
                return FromStream(file);
            }
        }
#endif

        internal static string FromStream(Stream stream) {
#if DESKTOP_CONTROLLER
            return Convert.ToHexString(SHA256.HashData(stream));
#else
            using (var algorithm = SHA256.Create()) {
                return Hex(algorithm.ComputeHash(stream));
            }
#endif
        }

        internal static string Hex(byte[] bytes, int offset = 0) {
#if DESKTOP_CONTROLLER
            return Convert.ToHexString(bytes, offset, TaskLimits.DigestBytes);
#else
            return BitConverter.ToString(bytes, offset, TaskLimits.DigestBytes).Replace("-", "");
#endif
        }
    }
}
