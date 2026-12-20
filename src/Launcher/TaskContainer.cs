using System;
using System.IO;
using System.Text;

namespace PwshPushpin.Runtime {
    // Small tasks use the reserved RCDATA record. Larger tasks use the trailer.
    internal sealed class TaskContainer {
        internal const int Limit = 64 * 1024 * 1024;
        private const ulong Magic = 0x3130474B504E5050UL; // PPNPKG01
        private const int SlotLength = 262144;
        private const int HeaderLength = 48;
        private static readonly byte[] Marker = Encoding.ASCII.GetBytes("PwshPushpin.TaskResource/3");

        internal readonly byte[] Image;
        internal readonly byte[] Task;
        internal readonly byte[] Policy;
        internal readonly bool UsesResource;

        private TaskContainer(byte[] image, byte[] task, byte[] policy, bool usesResource) {
            Image = image;
            Task = task;
            Policy = policy;
            UsesResource = usesResource;
        }

        // Read just the bounded section table of this project's linked x64
        // template. No code is mapped or loaded when inspecting a task.
        internal static int Slot(byte[] image) {
            if (image.Length < SlotLength) {
                return -1;
            }

            int header = BitConverter.ToInt32(image, 60);
            if (header < 64 || header > image.Length - 24 || BitConverter.ToUInt32(image, header) != 0x4550 ||
                BitConverter.ToUInt16(image, header + 4) != 0x8664) {
                return -1;
            }

            int count = BitConverter.ToUInt16(image, header + 6);
            int sections = header + 24 + BitConverter.ToUInt16(image, header + 20);
            if (count > 96 || sections > image.Length - 40 * count) {
                return -1;
            }

            for (int n = 0; n < count; n++) {
                int pos = sections + n * 40;
                if (Encoding.ASCII.GetString(image, pos, 8) != ".rsrc\0\0\0") {
                    continue;
                }

                int size = BitConverter.ToInt32(image, pos + 16), start = BitConverter.ToInt32(image, pos + 20);
                if (size < SlotLength || start < sections + 40 * count || start > image.Length - size) {
                    return -1;
                }

                // Locate the fixed RCDATA record, which starts on a DWORD boundary.
                for (int at = start; at <= start + size - SlotLength; at += 4) {
                    if (image[at] != Marker[0]) {
                        continue;
                    }

                    int k = 1;

                    while (k < Marker.Length && image[at + k] == Marker[k]) {
                        k++;
                    }

                    if (k == Marker.Length) {
                        return at;
                    }
                }

                return -1;
            }

            return -1;
        }

        internal static TaskContainer Read(byte[] file) {
            if (file.Length < 512 || file.Length > Limit || file[0] != 'M' || file[1] != 'Z') {
                throw new InvalidDataException("Invalid Pushpin executable.");
            }

            int at = Slot(file);
            bool resource = at >= 0 && BitConverter.ToUInt64(file, at + 32) == Magic;
            int taskLength, policyLength, offset;
            byte[] image;
            if (resource) {
                taskLength = BitConverter.ToInt32(file, at + 40);
                policyLength = BitConverter.ToInt32(file, at + 44);
                offset = at + HeaderLength;
                if (taskLength + (long)policyLength > SlotLength - HeaderLength) {
                    throw new InvalidDataException("Resource size mismatch.");
                }

                image = file;
            } else {
                if (BitConverter.ToUInt64(file, file.Length - 8) != Magic) {
                    throw new InvalidDataException("Unknown Pushpin package.");
                }

                taskLength = BitConverter.ToInt32(file, file.Length - 16);
                policyLength = BitConverter.ToInt32(file, file.Length - 12);
                long prefix = file.Length - 16L - taskLength - policyLength;
                if (prefix < 512 || prefix >= file.Length) {
                    throw new InvalidDataException("Invalid package length.");
                }

                offset = (int)prefix;
                image = new byte[offset];
                Buffer.BlockCopy(file, 0, image, 0, offset);
            }

            if (taskLength <= 0 || policyLength <= 0 || policyLength > 65536) {
                throw new InvalidDataException("Invalid task size.");
            }

            var task = new byte[taskLength];
            var policy = new byte[policyLength];
            Buffer.BlockCopy(file, offset, task, 0, taskLength);
            Buffer.BlockCopy(file, offset + taskLength, policy, 0, policyLength);

            if (resource) {
                // Reconstruct the original linked template for the digest.
                // Bytes outside the occupied data, including padding, stay authenticated.
                Array.Clear(image, at + 32, HeaderLength - 32 + taskLength + policyLength);
            }

            return new TaskContainer(image, task, policy, resource);
        }

        internal static byte[] Write(byte[] image, byte[] task, byte[] policy) {
            int at = Slot(image);
            if (at >= 0 && HeaderLength + (long)task.Length + policy.Length <= SlotLength) {
                var result = (byte[])image.Clone();

                using (var data = new MemoryStream(result)) {
                    using (var writer = new BinaryWriter(data)) {
                        data.Position = at + 32;
                        writer.Write(Magic);
                        writer.Write(task.Length);
                        writer.Write(policy.Length);

                        writer.Write(task);
                        writer.Write(policy);
                    }
                }

                return result;
            }

            if (image.Length + (long)task.Length + policy.Length + 16 > Limit) {
                throw new InvalidDataException("Pushpin package is too large.");
            }

            using (var output = new MemoryStream()) {
                using (var writer = new BinaryWriter(output)) {
                    writer.Write(image);
                    writer.Write(task);
                    writer.Write(policy);

                    writer.Write(task.Length);
                    writer.Write(policy.Length);
                    writer.Write(Magic);

                    writer.Flush();
                    return output.ToArray();
                }
            }
        }
    }
}
