using System.IO;

namespace PwshPushpin.Runtime {
    internal sealed partial class PublishedResource {
        internal byte[] WithPolicy(byte[] image, byte[] task, byte[] policy) {
            if (task.Length + (long)policy.Length > Capacity) {
                return null;
            }

            var result = (byte[])image.Clone();
            using (var writer = new BinaryWriter(new MemoryStream(result))) {
                writer.BaseStream.Position = header;
                writer.Write(TaskContainer.Magic);
                writer.Write(task.Length);
                writer.Write(policy.Length);
                writer.Write(task);
                writer.Write(policy);
            }

            return result;
        }
    }
}
