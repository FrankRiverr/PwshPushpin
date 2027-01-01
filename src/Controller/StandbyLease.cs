using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;

namespace PwshPushpin.Runtime {
    internal static class StandbyLease {
        private const string Marker = StandbyTicket.Marker;

        internal static void RecoverAbandoned(string parent) {
            try {
                // The protected ticket inside the session already records its owner and worker.
                foreach (string root in Directory.EnumerateDirectories(parent, SessionDirectory.Prefix + "*")) {
                    Recover(root, parent);
                }
            } catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException) {
                // Another session can be released during enumeration.
            }
        }

        internal static void Create(string root, Process child) {
            StandbyTicket.Write(root, child);
        }

        internal static void Remove(string root) {
            if (Directory.Exists(root) && Plain(root)) {
                File.Delete(Path.Combine(root, Marker));
            }
        }

        private static bool Plain(string path) {
            return (File.GetAttributes(path) & FileAttributes.ReparsePoint) == 0;
        }

        private static bool Matches(string root, string name, string resource) {
            string path = Path.Combine(root, name);
            if (!File.Exists(path) || !Plain(path)) {
                return false;
            }

            using (var known = typeof(StandbyLease).Assembly.GetManifestResourceStream(resource)) {
                using (var disk = File.OpenRead(path)) {
                    return known != null && known.Length == disk.Length &&
                        TaskDigest.FromStream(known) == TaskDigest.FromStream(disk);
                }
            }
        }

        private static bool Recover(string directory, string parent) {
            try {
                var root = Path.GetFullPath(directory);
                if (!String.Equals(Path.GetDirectoryName(root), parent.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase) ||
                        !Regex.IsMatch(Path.GetFileName(root), @"\A" + Regex.Escape(SessionDirectory.Prefix) + @"[a-f0-9]{32}\z") ||
                        !Directory.Exists(root) || !Plain(root) || !File.Exists(Path.Combine(root, Marker))) {
                    return false;
                }

                var marker = Path.Combine(root, Marker);
                if (StandbyTicket.Read(root).InUse) {
                    return false;
                }

                const string preset = "Preset.ps1";
                bool hasPreset = File.Exists(Path.Combine(root, preset));
                if ((hasPreset && !Matches(root, preset, preset)) ||
                        !Matches(root, StandbyTicket.Runner, StandbyTicket.Runner) ||
                        !Matches(root, "Pushpin.LocalEngine.dll", "Pushpin.LocalEngine.dll")) {
                    return false;
                }

                var entries = Directory.GetFileSystemEntries(root);
                foreach (string path in entries) {
                    string name = Path.GetFileName(path);
                    if (!Plain(path) || Directory.Exists(path) || (name != Marker && !SessionDirectory.OwnsFile(name))) {
                        return false;
                    }
                }

                foreach (string path in entries) {
                    if (path != marker) {
                        File.Delete(path);
                    }
                }

                Remove(root);
                Directory.Delete(root, false);
                return true;
            } catch (Exception) {
                return false;
            }
        }
    }
}
