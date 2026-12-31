using System;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class PoolSpec {
        private sealed record EditorSettings(bool PrepareInput, TerminalPreset Preset);
        private readonly EditorSettings editor;

        internal string CorePath { get; }
        internal string Group { get; }
        internal string Engine { get; }
        internal int Capacity { get; }
        internal bool Fresh { get; }
        internal bool Terminal => editor != null;
        internal bool PrepareInput => editor?.PrepareInput ?? false;
        internal TerminalPreset Preset => editor?.Preset;
        internal string Identity { get; }

        internal static PoolSpec ForTasks(string group, string engine, int slots, bool fresh, string corePath) {
            return new PoolSpec(group, engine, slots, fresh, corePath, null);
        }

        internal static PoolSpec ForTerminal(string group, int slots, bool fresh, string corePath,
                bool prepareInput, TerminalPreset preset) {
            return new PoolSpec(group, "pwsh", slots, fresh, corePath, new EditorSettings(prepareInput, preset));
        }

        private PoolSpec(string group, string engine, int slots, bool fresh, string corePath, EditorSettings editor) {
            Group = PrewarmGroup.Normalize(group);
            if (slots <= 0 || engine is not ("pwsh" or "powershell")) {
                throw new ArgumentException("Each pool requires a supported engine and positive capacity.");
            }

            CorePath = corePath;
            Engine = engine;
            Capacity = slots;
            Fresh = fresh;
            this.editor = editor;

            string shape = string.Join("|", Group, engine, slots.ToString(CultureInfo.InvariantCulture),
                Terminal, fresh, PrepareInput, Preset?.Id, corePath?.ToUpperInvariant());
            Identity = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(shape)));
        }
    }
}
