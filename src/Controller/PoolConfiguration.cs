using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;

namespace PwshPushpin.Runtime {
    internal sealed class PoolConfiguration {
        private readonly List<PoolSpec> pools = new();
        internal IReadOnlyList<PoolSpec> Pools => pools;
        internal string CorePath { get; private set; }
        internal int IdleSeconds { get; private set; }
        internal string FileName { get; private set; }
        internal string TerminalGroup { get; private set; }

        internal static PoolConfiguration Load(string path, ControllerPolicy policy) {
            if (path == null) {
                path = policy.ConfigPath;
                if (!File.Exists(path)) {
                    return null;
                }
            }

            return Read(path, policy);
        }

        private static PoolConfiguration Read(string path, ControllerPolicy policy) {
            var result = new PoolConfiguration { FileName = Path.GetFullPath(path) };
            if (result.FileName.StartsWith(@"\\", StringComparison.Ordinal)) {
                throw new ArgumentException("Choose a local configuration file.");
            }

            policy.CheckFile(result.FileName);
            using var file = File.OpenRead(result.FileName);
            using var json = JsonDocument.Parse(file);
            var root = json.RootElement;
            CheckKeys(root, "groups", "pwshPath", "idleSeconds", "terminalGroup");
            string folder = Path.GetDirectoryName(result.FileName);
            result.CorePath = EngineLocator.Resolve(ResolvePath(root, "pwshPath", folder), false);
            result.IdleSeconds = Count(root, "idleSeconds");
            var ids = new HashSet<string>(StringComparer.Ordinal);
            foreach (var group in root.GetProperty("groups").EnumerateArray()) {
                CheckKeys(group, "id", "pwsh", "powershell", "environment", "terminal");
                string id = ReadId(group.GetProperty("id"));
                if (!ids.Add(id)) {
                    throw new InvalidDataException("Duplicate group " + id + ".");
                }

                result.AddGroup(id, group, folder, policy);
            }

            if (result.Pools.Count == 0) {
                throw new InvalidDataException("Define at least one nonempty group.");
            }

            if (root.TryGetProperty("terminalGroup", out var selected)) {
                result.TerminalGroup = ReadId(selected);
                if (!result.pools.Exists(p => p.Terminal && p.Group == result.TerminalGroup)) {
                    throw new InvalidDataException("terminalGroup must select an interactive group.");
                }
            }

            return result;
        }

        private void AddGroup(string id, JsonElement group, string folder, ControllerPolicy policy) {
            int core = Count(group, "pwsh"), desktop = Count(group, "powershell");
            if (core == 0 && desktop == 0) {
                throw new InvalidDataException("Group " + id + " has no workers.");
            }

            bool? requested = !group.TryGetProperty("environment", out var value) ? null : value.GetString() switch {
                "windows" => true,
                "inherit" => false,
                _ => throw new InvalidDataException("Use windows or inherit for environment.")
            };

            bool fresh = policy.ResolveFresh(requested);
            if (core > 0 && CorePath == null) {
                throw new FileNotFoundException("Supply the absolute path of pwsh.exe in the configuration.");
            }

            if (group.TryGetProperty("terminal", out var options)) {
                if (desktop != 0) {
                    throw new ArgumentException("Interactive sessions require pwsh.");
                }

                CheckKeys(options, "preset", "prepareInput");
                bool prepare = options.TryGetProperty("prepareInput", out var flag) && flag.GetBoolean();
                string file = ResolvePath(options, "preset", folder);
                policy.CheckPreload(prepare, file);

                var preset = file == null ? null : new TerminalPreset(file);
                pools.Add(PoolSpec.ForTerminal(id, core, fresh, CorePath, prepare, preset));
                return;
            }

            if (core > 0) {
                pools.Add(PoolSpec.ForTasks(id, "pwsh", core, fresh, CorePath));
            }

            if (desktop > 0) {
                pools.Add(PoolSpec.ForTasks(id, "powershell", desktop, fresh, CorePath));
            }
        }

        private static string ResolvePath(JsonElement element, string key, string folder) {
            if (!element.TryGetProperty(key, out var node)) {
                return null;
            }

            string value = node.GetString();
            if (string.IsNullOrWhiteSpace(value)) {
                throw new InvalidDataException("Empty path for " + key + ".");
            }

            return Path.GetFullPath(value, folder);
        }

        private static string ReadId(JsonElement value) {
            string id = value.ValueKind == JsonValueKind.Number
                ? value.GetInt32().ToString(System.Globalization.CultureInfo.InvariantCulture) : value.GetString();
            return PrewarmGroup.Normalize(id);
        }

        private static int Count(JsonElement element, string key) {
            if (!element.TryGetProperty(key, out var value)) {
                return 0;
            }

            int count = value.GetInt32();
            if (count < 0) {
                throw new InvalidDataException(key + " must be nonnegative.");
            }

            return count;
        }

        private static void CheckKeys(JsonElement element, params string[] allowed) {
            var names = new HashSet<string>(allowed, StringComparer.Ordinal);
            foreach (var property in element.EnumerateObject()) {
                if (!names.Remove(property.Name)) {
                    throw new InvalidDataException("Unknown or duplicate property " + property.Name + ".");
                }
            }
        }
    }
}
