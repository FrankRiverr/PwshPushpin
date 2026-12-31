using System;
using System.Collections.Generic;
using System.IO;

namespace PwshPushpin.Runtime {
    internal enum TemplateRole {
        User,
        Admin,
        SharedLayer,
        PublishedLayer
    }

    internal sealed class TemplateDefinition {
        internal readonly string Name;
        internal readonly TemplateRole Role;
        internal readonly int MinimumBuild;
        internal readonly string CurrentId, PublishedId;

        internal TemplateDefinition(string name, TemplateRole role, int minimumBuild, string currentId, string publishedId) {
            Name = name;
            Role = role;
            MinimumBuild = minimumBuild;
            CurrentId = currentId;
            PublishedId = publishedId;
        }

        internal TemplateRole LayerFor(string runtimeId) {
            return runtimeId == PublishedId ? TemplateRole.PublishedLayer : TemplateRole.SharedLayer;
        }

        internal string FileName {
            get { return Name + ".bin"; }
        }
    }

    internal sealed class LauncherCatalog {
        private readonly Dictionary<string, TemplateDefinition> templates =
            new Dictionary<string, TemplateDefinition>(StringComparer.Ordinal);

        // The manager is built first. It reads the user templates beside its own executable.
        // The authoring library is built last and has all identities compiled in.
        internal LauncherCatalog(Func<string, string> readUserTemplate = null) {
            foreach (var entry in TemplateMap.Entries) {
                if (readUserTemplate != null && entry.Role == TemplateRole.Admin) {
                    continue;
                }

                string id = readUserTemplate == null ? entry.CurrentId : readUserTemplate(entry.FileName);
                templates.Add(id, entry);
                if (entry.PublishedId != null) {
                    templates.Add(entry.PublishedId, entry);
                }
            }
        }

        internal TemplateDefinition FindBase(string id, bool administrator) {
            TemplateDefinition entry;
            var expected = administrator ? TemplateRole.Admin : TemplateRole.User;
            return id != null && templates.TryGetValue(id, out entry) && entry.Role == expected ? entry : null;
        }

        internal bool TryIdentify(string runtimeId, bool administrator, string decoratorId,
                out TemplateDefinition entry, out TemplateDefinition layer) {
            entry = FindBase(runtimeId, administrator);
            layer = null;
            if (entry == null) {
                return false;
            }

            if (String.IsNullOrEmpty(decoratorId)) {
                return true;
            }

            return !administrator && templates.TryGetValue(decoratorId, out layer) &&
                layer.Role == entry.LayerFor(runtimeId);
        }

        internal static TemplateDefinition Select(TemplateRole role, int build) {
            TemplateDefinition best = null;
            foreach (var entry in TemplateMap.Entries) {
                if (entry.Role == role && entry.MinimumBuild <= build &&
                    (best == null || best.MinimumBuild < entry.MinimumBuild)) {
                    best = entry;
                }
            }

            if (best == null) {
                throw new InvalidDataException("No launcher supports the selected Windows build.");
            }

            return best;
        }
    }
}
