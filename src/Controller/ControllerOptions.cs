using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PwshPushpin.Runtime {
    internal sealed class ControllerOptions {
        private readonly Queue<string> words;
        internal string Command { get; }

        internal ControllerOptions(string[] args) {
            Command = args.Length == 0 ? "help" : args[0].ToLowerInvariant();
            words = new Queue<string>(args.Skip(1));
        }

        internal string Next() {
            return words.TryPeek(out var word) && !word.StartsWith("--", StringComparison.Ordinal)
                ? words.Dequeue() : null;
        }

        internal void RequireEnd() {
            if (words.Count != 0) {
                throw new ArgumentException("Unexpected controller argument.");
            }
        }

        internal static int Integer(string value) => int.Parse(value, NumberStyles.None, CultureInfo.InvariantCulture);

        internal Dictionary<string, string> Flags(params string[] allowed) {
            var flags = new Dictionary<string, string>(StringComparer.Ordinal);
            while (words.TryDequeue(out string flag)) {
                if (!allowed.Contains(flag) || flags.ContainsKey(flag)) {
                    throw new ArgumentException("Unexpected or repeated controller option " + flag + ".");
                }

                bool toggle = flag is "--fresh" or "--inherit" or "--cold" or "--metrics" or "--profile";
                flags.Add(flag, toggle ? "" : Next() ?? throw new ArgumentException("Missing value for " + flag + "."));
            }

            return flags;
        }
    }
}
