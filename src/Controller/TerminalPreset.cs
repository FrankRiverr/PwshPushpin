using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class TerminalPreset {
        internal string FileName { get; }
        internal string Id { get; }

        internal TerminalPreset(string file) {
            if (file.Contains('"') || !Path.IsPathFullyQualified(file) ||
                    file.StartsWith(@"\\", StringComparison.Ordinal) ||
                    !string.Equals(Path.GetExtension(file), ".psd1", StringComparison.OrdinalIgnoreCase) ||
                    !File.Exists(file)) {
                throw new ArgumentException("Use an absolute path to a trusted local .psd1 terminal preset.");
            }

            FileName = Path.GetFullPath(file);
            Id = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(FileName.ToUpperInvariant())));
        }

        internal string WorkerArguments => " -PushpinPreset \"" + FileName + "\"";
    }
}
