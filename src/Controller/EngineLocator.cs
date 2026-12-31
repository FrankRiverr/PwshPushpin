using System;
using System.Diagnostics;
using System.IO;
using System.Linq;

namespace PwshPushpin.Runtime {
    internal static class EngineLocator {
        internal static string Resolve(string requested, bool required) {
            if (requested != null) {
                if (!Path.IsPathFullyQualified(requested) || requested.StartsWith(@"\\", StringComparison.Ordinal) ||
                        requested.Contains('"') || !Path.GetFileName(requested).Equals("pwsh.exe", StringComparison.OrdinalIgnoreCase) ||
                        !File.Exists(requested)) {
                    throw new ArgumentException("Choose the installed local pwsh.exe by absolute path.");
                }

                return Path.GetFullPath(requested);
            }

            string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "PowerShell");
            if (Directory.Exists(folder)) {
                var available = Directory.EnumerateDirectories(folder)
                    .Where(d => !Path.GetFileName(d).Contains('-'))
                    .Select(d => Path.Combine(d, "pwsh.exe")).Where(File.Exists)
                    .Select(path => (path, info: FileVersionInfo.GetVersionInfo(path)))
                    .OrderByDescending(p => p.info.FileMajorPart).ThenByDescending(p => p.info.FileMinorPart);
                foreach (var item in available) {
                    return item.path;
                }
            }

            if (required) {
                throw new FileNotFoundException("Supply the absolute path of pwsh.exe in the configuration.");
            }

            return null;
        }
    }
}
