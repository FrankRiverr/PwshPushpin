using System.IO;

namespace PwshPushpin.Runtime {
    internal sealed partial class TaskContainer {
        internal static byte[] Write(byte[] image, byte[] task, byte[] policy, bool preserveResource) {
            if (preserveResource) {
                var slot = PublishedResource.Find(image);
                if (slot == null) {
                    throw new InvalidDataException("Missing published resource slot.");
                }

                var original = slot.WithPolicy(image, task, policy);
                if (original != null) {
                    return original;
                }
            }

            long length = image.Length + (long)task.Length + policy.Length + FooterSize;
            if (length > Limit) {
                throw new InvalidDataException("Pushpin package is too large.");
            }

            var output = new byte[(int)length];
            using (var writer = new BinaryWriter(new MemoryStream(output))) {
                writer.Write(image);
                writer.Write(task);
                writer.Write(policy);
                writer.Write(task.Length);
                writer.Write(policy.Length);
                writer.Write(Magic);
            }

            return output;
        }
    }
}
