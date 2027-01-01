using System;
using System.IO;

namespace PwshPushpin.Runtime {
    public sealed class LauncherInfo {
        public string Name { get; private set; }
        public string Catalog { get; private set; }
        public string Decorator { get; private set; }
        public string DecoratorCatalog { get; private set; }

        internal LauncherInfo(TemplateVersion entry, TemplateVersion layer) {
            Name = entry.Definition.Name;
            Catalog = entry.Current ? "Current" : "Published";
            if (layer != null) {
                Decorator = layer.Definition.Name;
                DecoratorCatalog = layer.Current ? "Current" : "Published";
            }
        }
    }

    public sealed class LauncherLibrary {
        private const string UnknownRuntime = "Unknown Pushpin runtime. Use the matching PwshPushpin build.";
        private const string PublishedTarget = "A published base can be preserved or upgraded. New bases require the current runtime.";
        private readonly LauncherCatalog catalog = new LauncherCatalog();
        private readonly int windowsBuild;
        public static readonly LauncherLibrary Current = new LauncherLibrary(Environment.OSVersion.Version.Build);

        public LauncherLibrary(int windowsBuild) {
            if (windowsBuild < 0) {
                throw new ArgumentOutOfRangeException("windowsBuild");
            }

            this.windowsBuild = windowsBuild;
        }

        private TemplateVersion RequireBase(string id, bool administrator) {
            var entry = catalog.FindBase(id, administrator);
            if (entry == null) {
                throw new InvalidDataException(UnknownRuntime);
            }

            return entry;
        }

        public LauncherInfo Identify(string id, bool administrator, string decoratorId) {
            TemplateVersion entry, layer;
            if (!catalog.TryIdentify(id, administrator, decoratorId, out entry, out layer)) {
                throw new InvalidDataException(entry == null ? UnknownRuntime :
                    "The prewarm layer does not match this base launcher.");
            }

            return new LauncherInfo(entry, layer);
        }

        public void RequireCurrent(string id, bool administrator) {
            var entry = RequireBase(id, administrator);
            if (!entry.Current) {
                throw new InvalidDataException(PublishedTarget);
            }
        }

        public byte[] ReadBase(string directory, bool administrator) {
            var role = administrator ? TemplateRole.Admin : TemplateRole.User;
            return Read(directory, LauncherCatalog.Select(role, windowsBuild));
        }

        public byte[] ReadLayer(string directory, string runtimeId) {
            var entry = RequireBase(runtimeId, false);
            return Read(directory, LauncherCatalog.Select(entry.RequiredLayer, windowsBuild));
        }

        private static byte[] Read(string directory, TemplateDefinition entry) {
            var file = new FileInfo(Path.Combine(directory, entry.FileName));
            if (!file.Exists || (file.Attributes & FileAttributes.ReparsePoint) != 0 ||
                file.Length < TaskLimits.MinimumImageBytes || file.Length > TaskLimits.MaxPackageBytes) {
                throw new InvalidDataException("Unexpected launcher file for " + entry.Name + ".");
            }

            var image = File.ReadAllBytes(file.FullName);
            string digest = Package.Digest(image);
            if (entry.WasPublished(digest)) {
                throw new InvalidDataException(PublishedTarget);
            }

            if (entry.CurrentId != digest) {
                throw new InvalidDataException("Damaged or unrecognized launcher template " + entry.Name + ".");
            }

            return image;
        }
    }
}
