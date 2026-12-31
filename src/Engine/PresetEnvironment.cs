using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;

namespace PwshPushpin.LocalEngine {
    public sealed partial class Engine {
        private static PresetEnvironment preset;

        public static void BeginPreset() {
            preset = new PresetEnvironment();
        }

        public static void ObservePresetFile(string path) {
            preset.Observe(path);
        }

        public static void SealPreset() {
            preset.Seal();
        }
    }

    internal sealed class PresetEnvironment {
        private Dictionary<string, string> baseline = Snapshot();
        private readonly Dictionary<string, long> stamps = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        private readonly List<Change> overlay = new List<Change>();

        private sealed class Change {
            internal string Name, Before, After;
        }

        private static Dictionary<string, string> Snapshot() {
            var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (DictionaryEntry pair in Environment.GetEnvironmentVariables()) {
                result.Add((string)pair.Key, (string)pair.Value);
            }

            return result;
        }

        internal void Observe(string file) {
            if (!stamps.ContainsKey(file)) {
                stamps.Add(file, File.GetLastWriteTimeUtc(file).Ticks);
            }
        }

        internal void Seal() {
            var prepared = Snapshot();
            var names = new HashSet<string>(baseline.Keys, StringComparer.OrdinalIgnoreCase);
            names.UnionWith(prepared.Keys);
            foreach (var key in names) {
                string before, after;
                baseline.TryGetValue(key, out before);
                prepared.TryGetValue(key, out after);
                if (before != after) {
                    overlay.Add(new Change { Name = key, Before = before, After = after });
                }
            }

            baseline = null;
        }

        internal void Apply(Dictionary<string, string> live) {
            foreach (var stamp in stamps) {
                if (File.GetLastWriteTimeUtc(stamp.Key).Ticks != stamp.Value) {
                    throw new IOException("A preset input changed during standby.");
                }
            }

            foreach (var change in overlay) {
                // The expanded module path already includes the prepared edits. Admission checked the original input.
                if (string.Equals(change.Name, "PSModulePath", StringComparison.OrdinalIgnoreCase)) {
                    if (change.After == null) {
                        live.Remove(change.Name);
                    }

                    continue;
                }

                string current;
                live.TryGetValue(change.Name, out current);
                if (current == change.Before) {
                    if (change.After == null) {
                        live.Remove(change.Name);
                    } else {
                        live[change.Name] = change.After;
                    }
                } else if (string.Equals(change.Name, "Path", StringComparison.OrdinalIgnoreCase)) {
                    live[change.Name] = RebasePath(change.Before, change.After, current);
                } else {
                    throw new InvalidOperationException("A preset and the caller changed the same environment entry.");
                }
            }
        }

        private static string RebasePath(string before, string after, string live) {
            if (!string.IsNullOrEmpty(before) && !string.IsNullOrEmpty(after) && !string.IsNullOrEmpty(live)) {
                int at = after.IndexOf(before, StringComparison.Ordinal);
                int end = at + before.Length;
                if (at >= 0 && at == after.LastIndexOf(before, StringComparison.Ordinal) &&
                        (at == 0 || after[at - 1] == ';') && (end == after.Length || after[end] == ';')) {
                    return after.Substring(0, at) + live + after.Substring(end);
                }
            }

            // A filtered or reordered path needs a fresh evaluation of the original script.
            throw new InvalidOperationException("Cannot safely rebase the prepared PATH.");
        }
    }
}
