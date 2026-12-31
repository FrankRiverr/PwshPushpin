#if !STANDARD_PUSHPIN
using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PwshPushpin.Runtime {
    // The inner EXE is immutable task data. It is never mapped, extracted or started as a child.
    internal sealed partial class TaskDecoration {
        private const ulong Magic = 0x31305243444E5050UL; // PPNDCR01
        private const string Format = "PwshPushpin.Prewarm/1";
        private const int FooterSize = 16;
        private const int ChecksumSize = TaskLimits.DigestBytes;
        private const int MaxPolicy = TaskLimits.MaxPolicyBytes;
        private const DataProtectionScope Scope = DataProtectionScope.CurrentUser;
        private readonly byte[] launcher;
        internal readonly string Id;
        internal readonly string Group;
        internal readonly string BaseDigest;

        private TaskDecoration(byte[] image, byte[] binding, string group) {
            launcher = image;
            Id = TaskDigest.Hex(binding, 0);
            BaseDigest = TaskDigest.Hex(binding, ChecksumSize);
            Group = group;
        }

        private static byte[] Bind(byte[] launcherHash, byte[] original) {
            var binding = new byte[2 * ChecksumSize];
            launcherHash.CopyTo(binding, 0);
            TaskDigest.Compute(original).CopyTo(binding, ChecksumSize);
            return binding;
        }

        internal static bool Present(byte[] bytes) {
            return bytes.Length >= FooterSize && BitConverter.ToUInt64(bytes, bytes.Length - sizeof(ulong)) == Magic;
        }

        internal sealed class Layout {
            internal readonly int Prefix, Content, Policy;

            internal Layout(int total, int content, int policy) {
                if (content < TaskLimits.MinimumImageBytes || content > TaskLimits.MaxPackageBytes || policy <= ChecksumSize ||
                        policy > MaxPolicy || total - content > TaskLimits.MaxDecoratorBytes ||
                        total - FooterSize - content - policy < TaskLimits.MinimumImageBytes) {
                    throw new InvalidDataException("Invalid prewarm envelope.");
                }

                Content = content;
                Policy = policy;
                Prefix = total - FooterSize - Content - Policy;
            }
        }

        internal static Layout Locate(Stream source) {
            var footer = new byte[FooterSize];
            source.Position = source.Length - FooterSize;
            TaskInput.ReadExactly(source, footer, footer.Length);
            if (!Present(footer)) {
                return null;
            }

            return new Layout((int)source.Length, BitConverter.ToInt32(footer, 0), BitConverter.ToInt32(footer, sizeof(int)));
        }

        internal static TaskDecoration Read(Stream source, Layout layout, byte[] original, bool editing) {
            // Only editors retain both images. A launch can reuse the base buffer after hashing the prefix.
            byte[] image = editing || layout.Prefix > original.Length ? new byte[layout.Prefix] : original;
            TaskInput.ReadExactly(source, image, layout.Prefix);
            if (image[0] != 'M' || image[1] != 'Z') {
                throw new InvalidDataException("Invalid prewarm launcher.");
            }

            byte[] launcherHash = TaskDigest.Compute(image, 0, layout.Prefix);
            TaskInput.ReadExactly(source, original, layout.Content);
            if (Present(original)) {
                throw new InvalidDataException("Nested prewarm layers are not supported.");
            }

            var expected = new byte[ChecksumSize];
            var protectedBytes = new byte[layout.Policy - ChecksumSize];
            TaskInput.ReadExactly(source, expected, expected.Length);
            TaskInput.ReadExactly(source, protectedBytes, protectedBytes.Length);

            byte[] check = TaskDigest.Compute(protectedBytes);
            for (int i = 0; i < check.Length; i++) {
                if (check[i] != expected[i]) {
                    throw new InvalidDataException("Prewarm policy checksum mismatch.");
                }
            }

            byte[] binding = Bind(launcherHash, original);
            var plain = ProtectedData.Unprotect(protectedBytes, binding, Scope);
            string group;
            using (var reader = new BinaryReader(new MemoryStream(plain, false), new UTF8Encoding(false, true))) {
                if (reader.ReadString() != Format) {
                    throw new InvalidDataException("Unsupported prewarm envelope.");
                }

                group = PrewarmGroup.Normalize(reader.ReadString());
                if (reader.BaseStream.Position != reader.BaseStream.Length) {
                    throw new InvalidDataException("Trailing prewarm settings.");
                }
            }

            return new TaskDecoration(editing ? image : null, binding, group);
        }
    }
}
#endif
