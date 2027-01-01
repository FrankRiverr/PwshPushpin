using System;
using System.IO;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal sealed class DispatchReader {
        private readonly LauncherCatalog catalog;
        private int cacheLimit;
        private byte[] cached;

        internal DispatchReader(ControllerPolicy policy) {
            catalog = new LauncherCatalog(name => ReadTemplate(name, policy));
        }

        private string ReadTemplate(string name, ControllerPolicy policy) {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            policy.CheckFile(path);
            using var file = File.OpenRead(path);
            if (file.Length < TaskLimits.MinimumImageBytes || file.Length > TaskContainer.Limit) {
                throw new InvalidDataException("Unexpected launcher length.");
            }

            cacheLimit = Math.Max(cacheLimit, (int)file.Length);
            return TaskDigest.FromStream(file);
        }

        internal bool Supports(Package package) {
            return !package.Data.Administrator &&
                catalog.TryIdentify(package.RuntimeId, false, package.DecoratorId, out _, out _);
        }

        internal Package Read(string path) {
            using var file = File.OpenRead(path);
            var input = new TaskInput(file);
            if (input.Length > cacheLimit) {
                return Package.ForHandoff(input, new byte[input.Length]);
            }

            // Share at most one cleared base buffer. Concurrent reads never share live task data.
            var bytes = Interlocked.Exchange(ref cached, null);
            if (bytes == null || bytes.Length != input.Length) {
                bytes = new byte[input.Length];
            }

            try {
                return Package.ForHandoff(input, bytes);
            } finally {
                Array.Clear(bytes);
                Interlocked.CompareExchange(ref cached, bytes, null);
            }
        }
    }
}
