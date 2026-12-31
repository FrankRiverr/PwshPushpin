using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

namespace PwshPushpin.Registration {
    internal sealed class NativeImage {
        private readonly string root;

        internal NativeImage(Installation installation) {
            root = installation.ActionPath;
        }

        internal int Install() {
            // NGen runs under the installer account. Only compile the exact MSI payload.
            if ((File.GetAttributes(root) & FileAttributes.ReparsePoint) != 0) {
                throw new IOException("The installed setup adapter cannot be a link.");
            }

            using (var payload = File.OpenRead(root))
            using (var installer = File.OpenRead(Assembly.GetExecutingAssembly().Location))
            using (var hash = SHA256.Create()) {
                if (payload.Length != installer.Length ||
                    !hash.ComputeHash(payload).SequenceEqual(hash.ComputeHash(installer))) {
                    throw new InvalidDataException("The installed setup adapter differs from the MSI.");
                }

                return Run("install");
            }
        }

        internal int Remove() {
            // The full path remains the NGen registration key after MSI removes the file.
            return Run("uninstall");
        }

        private int Run(string action) {
            string runtime = RuntimeEnvironment.GetRuntimeDirectory();
            var start = new ProcessStartInfo(Path.Combine(runtime, "ngen.exe"),
                action + " \"" + root + "\" /nologo /silent") {
                UseShellExecute = false,
                WorkingDirectory = runtime,
                CreateNoWindow = true
            };

            using (var compiler = Process.Start(start)) {
                compiler.WaitForExit();
                return compiler.ExitCode;
            }
        }
    }
}
