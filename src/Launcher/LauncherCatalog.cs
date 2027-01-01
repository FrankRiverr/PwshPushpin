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
        internal readonly string CurrentId;
        private readonly string[] published;

        internal TemplateDefinition(string name, TemplateRole role, int minimumBuild, string currentId, params string[] releasedIds) {
            Name = name;
            Role = role;
            MinimumBuild = minimumBuild;
            CurrentId = currentId;
            published = releasedIds;
        }

        internal string FileName {
            get { return Name + ".bin"; }
        }

        internal int CurrentGeneration {
            get { return published.Length; }
        }

        internal bool WasPublished(string id) {
            return id != null && Array.IndexOf(published, id) >= 0;
        }

        internal IEnumerable<TemplateVersion> Versions(string current) {
            // Missing roles keep their position in the release sequence.
            for (int i = 0; i < published.Length; ++i) {
                if (published[i] != null) {
                    yield return new TemplateVersion(this, published[i], i);
                }
            }

            yield return new TemplateVersion(this, current, CurrentGeneration);
        }
    }

    internal sealed class TemplateVersion {
        internal readonly string Id;
        internal readonly TemplateDefinition Definition;
        private readonly int generation;

        internal TemplateVersion(TemplateDefinition definition, string id, int generation) {
            Definition = definition;
            Id = id;
            this.generation = generation;
        }

        internal bool Current {
            get { return generation == Definition.CurrentGeneration; }
        }

        internal TemplateRole RequiredLayer {
            get { return Current ? TemplateRole.SharedLayer : TemplateRole.PublishedLayer; }
        }

        internal bool Accepts(TemplateVersion layer) {
            if (Definition.Role != TemplateRole.User) {
                return false;
            }

            if (generation == layer.generation) {
                return layer.Definition.Role == TemplateRole.SharedLayer;
            }

            return generation < layer.generation && layer.Definition.Role == TemplateRole.PublishedLayer;
        }
    }

    internal sealed class LauncherCatalog {
        private readonly Dictionary<string, TemplateVersion> templates =
            new Dictionary<string, TemplateVersion>(StringComparer.Ordinal);

        // The manager is built first. It reads the user templates beside its own executable.
        // The authoring library is built last and has all identities compiled in.
        internal LauncherCatalog(Func<string, string> readUserTemplate = null) {
            foreach (var entry in TemplateMap.Entries) {
                if (readUserTemplate != null && entry.Role == TemplateRole.Admin) {
                    continue;
                }

                string id = readUserTemplate == null ? entry.CurrentId : readUserTemplate(entry.FileName);
                foreach (var version in entry.Versions(id)) {
                    templates.Add(version.Id, version);
                }
            }
        }

        internal TemplateVersion FindBase(string id, bool administrator) {
            TemplateVersion entry;
            var expected = administrator ? TemplateRole.Admin : TemplateRole.User;
            return id != null && templates.TryGetValue(id, out entry) && entry.Definition.Role == expected ? entry : null;
        }

        internal bool TryIdentify(string runtimeId, bool administrator, string decoratorId,
                out TemplateVersion entry, out TemplateVersion layer) {
            entry = FindBase(runtimeId, administrator);
            layer = null;
            if (entry == null) {
                return false;
            }

            if (String.IsNullOrEmpty(decoratorId)) {
                return true;
            }

            return templates.TryGetValue(decoratorId, out layer) && entry.Accepts(layer);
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
