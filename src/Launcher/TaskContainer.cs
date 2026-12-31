using System;
using System.IO;

namespace PwshPushpin.Runtime {
    internal sealed partial class TaskContainer {
        internal const int Limit = TaskLimits.MaxPackageBytes;
        internal const ulong Magic = 0x3130474B504E5050UL; // PPNPKG01
        private const int FooterSize = 2 * sizeof(int) + sizeof(ulong);

        internal readonly byte[] Image;
        internal readonly byte[] Task;
        internal readonly byte[] Policy;
        internal readonly bool UsesResource;

        internal TaskContainer(byte[] image, byte[] file, int offset, int taskLength, int policyLength, bool resource) {
            if (taskLength <= 0 || policyLength <= 0 || policyLength > TaskLimits.MaxPolicyBytes ||
                offset < 0 || offset + (long)taskLength + policyLength > file.Length) {
                throw new InvalidDataException("Invalid task size.");
            }

            Image = image;
            Task = new byte[taskLength];
            Policy = new byte[policyLength];
            UsesResource = resource;
            Buffer.BlockCopy(file, offset, Task, 0, taskLength);
            Buffer.BlockCopy(file, offset + taskLength, Policy, 0, policyLength);
        }

        internal static TaskContainer Read(byte[] file, bool keepOriginal) {
            if (file.Length < TaskLimits.MinimumImageBytes || file.Length > Limit || file[0] != 'M' || file[1] != 'Z') {
                throw new InvalidDataException("Invalid Pushpin executable.");
            }

#if !PUSHPIN_EXE || PUBLISHED_BASE
            var slot = PublishedResource.Find(file);
            if (slot != null) {
                var record = slot.Read(file, keepOriginal);
                if (record != null) {
                    return record;
                }
            }
#endif
            int footer = file.Length - FooterSize;
            if (BitConverter.ToUInt64(file, file.Length - sizeof(ulong)) != Magic) {
                throw new InvalidDataException("Unknown Pushpin package.");
            }

            int taskLength = BitConverter.ToInt32(file, footer);
            int policyLength = BitConverter.ToInt32(file, footer + sizeof(int));
            long prefix = (long)footer - taskLength - policyLength;
            if (prefix < TaskLimits.MinimumImageBytes || prefix >= footer) {
                throw new InvalidDataException("Invalid package length.");
            }

            var image = new byte[(int)prefix];
            Buffer.BlockCopy(file, 0, image, 0, image.Length);
            return new TaskContainer(image, file, image.Length, taskLength, policyLength, false);
        }
    }
}
