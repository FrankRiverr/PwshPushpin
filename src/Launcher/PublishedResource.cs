using System;
using System.IO;
using System.Text;

namespace PwshPushpin.Runtime {
    // Only published launchers may carry a task in the original RCDATA slot.
    internal sealed partial class PublishedResource {
        private const int SlotLength = 256 * 1024;
        private const int MarkerArea = 32;
        private const int HeaderLength = sizeof(ulong) + 2 * sizeof(int);
        private const int Capacity = SlotLength - MarkerArea - HeaderLength;
        private static readonly byte[] Marker = Encoding.ASCII.GetBytes("PwshPushpin.TaskResource/3");
        private readonly int header;

        private PublishedResource(int header) {
            this.header = header;
        }

        // Read just the bounded section table of this project's linked x64
        // template. No code is mapped or loaded when inspecting a task.
        internal static PublishedResource Find(byte[] image) {
            if (image.Length < SlotLength) {
                return null;
            }

            int header = BitConverter.ToInt32(image, 60);
            if (header < 64 || header > image.Length - 24 || BitConverter.ToUInt32(image, header) != 0x4550 ||
                BitConverter.ToUInt16(image, header + 4) != 0x8664) {
                return null;
            }

            int count = BitConverter.ToUInt16(image, header + 6);
            int sections = header + 24 + BitConverter.ToUInt16(image, header + 20);
            if (count > 96 || sections > image.Length - 40 * count) {
                return null;
            }

            for (int n = 0; n < count; n++) {
                int pos = sections + n * 40;
                if (Encoding.ASCII.GetString(image, pos, 8) != ".rsrc\0\0\0") {
                    continue;
                }

                int size = BitConverter.ToInt32(image, pos + 16), start = BitConverter.ToInt32(image, pos + 20);
                if (size < SlotLength || start < sections + 40 * count || start > image.Length - size) {
                    return null;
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
                        return new PublishedResource(at + MarkerArea);
                    }
                }

                return null;
            }

            return null;
        }

        internal TaskContainer Read(byte[] file, bool keepOriginal) {
            if (BitConverter.ToUInt64(file, header) != TaskContainer.Magic) {
                return null;
            }

            int length = BitConverter.ToInt32(file, header + sizeof(ulong));
            int policy = BitConverter.ToInt32(file, header + sizeof(ulong) + sizeof(int));
            if (length + (long)policy > Capacity) {
                throw new InvalidDataException("Resource size mismatch.");
            }

            byte[] image = keepOriginal ? (byte[])file.Clone() : file;
            var data = new TaskContainer(image, file, header + HeaderLength, length, policy, true);

            // Restore only the occupied bytes. The original padding stays part of the identity.
            Array.Clear(image, header, HeaderLength + length + policy);
            return data;
        }
    }
}
