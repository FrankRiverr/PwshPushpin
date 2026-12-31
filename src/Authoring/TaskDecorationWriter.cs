using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed partial class TaskDecoration {
        private TaskDecoration(byte[] image, string id, string group) {
            launcher = image;
            Id = id;
            Group = PrewarmGroup.Normalize(group);
        }

        internal static TaskDecoration Create(byte[] image, string group) {
            if (image == null || image.Length < TaskLimits.MinimumImageBytes || image.Length > TaskLimits.MaxDecoratorBytes - FooterSize) {
                throw new InvalidDataException("Invalid prewarm launcher length.");
            }

            var owned = (byte[])image.Clone();
            return new TaskDecoration(owned, Package.Digest(owned), group);
        }

        internal TaskDecoration WithGroup(string group) {
            return new TaskDecoration(launcher, Id, group);
        }

        internal byte[] Write(byte[] original) {
            if (launcher == null || original.Length > TaskLimits.MaxPackageBytes || Present(original)) {
                throw new InvalidDataException("Expected one ordinary Pushpin task.");
            }

            var binding = Bind(TaskDigest.Compute(launcher), original);
            byte[] wrapped;
            using (var stream = new MemoryStream()) {
                using (var writer = new BinaryWriter(stream, Encoding.UTF8)) {
                    writer.Write(Format);
                    writer.Write(Group);
                    writer.Flush();
                    wrapped = ProtectedData.Protect(stream.ToArray(), binding, Scope);
                }
            }

            int policy = ChecksumSize + wrapped.Length;
            int overhead = launcher.Length + policy + FooterSize;
            if (policy > MaxPolicy || overhead > TaskLimits.MaxDecoratorBytes) {
                throw new InvalidDataException("Prewarm settings exceed the envelope limit.");
            }

            var bytes = new byte[original.Length + overhead];
            using (var writer = new BinaryWriter(new MemoryStream(bytes))) {
                writer.Write(launcher);
                writer.Write(original);
                writer.Write(TaskDigest.Compute(wrapped));

                writer.Write(wrapped);
                writer.Write(original.Length);
                writer.Write(policy);
                writer.Write(Magic);
            }

            return bytes;
        }
    }
}
