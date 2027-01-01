using System;

namespace PwshPushpin.Runtime {
    public static class PrewarmGroup {
        public const string Default = "1";

        public static string Normalize(string group) {
            if (string.IsNullOrEmpty(group) || group.Length > 48) {
                throw new ArgumentException("Use a group ID of 1 to 48 characters.");
            }

            foreach (char c in group) {
                if (!(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' ||
                        c >= '0' && c <= '9' || c == '-' || c == '_')) {
                    throw new ArgumentException("Group IDs may contain ASCII letters, digits, underscore and hyphen.");
                }
            }

            if (group[0] == '-') {
                throw new ArgumentException("Group IDs cannot start with a hyphen.");
            }

            return group.ToLowerInvariant();
        }

#if !STANDARD_PUSHPIN
        internal static string Endpoint(string engine, string id, bool interactive) {
            return DesktopIdentity.Current.Scope.Key(engine) + ".groups." + Normalize(id) +
                (interactive ? ".terminal" : ".task");
        }
#endif
    }
}
