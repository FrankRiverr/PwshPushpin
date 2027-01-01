using System;
using System.IO;

namespace PwshPushpin.Runtime {
    public enum LauncherEditKind {
        Policy, RefreshDecorator, ReplaceRuntime
    }

    // A validated plan is safe to preview. It creates no replacement package until Apply.
    public sealed class LauncherEdit {
        private readonly Package source;
        private readonly byte[] replacement;

        public LauncherEditKind Kind { get; private set; }
        public string Group { get; private set; }

        private LauncherEdit(Package source, string group, LauncherEditKind kind, byte[] replacement = null) {
            this.source = source;
            this.replacement = replacement;
            Kind = kind;
            Group = String.IsNullOrEmpty(group) ? null : PrewarmGroup.Normalize(group);
            if (Group != null && source.Data.Administrator) {
                throw new InvalidOperationException("Administrator tasks require ordinary startup.");
            }
        }

        public static LauncherEdit Policy(Package source, string group) {
            return new LauncherEdit(source, group, LauncherEditKind.Policy);
        }

        public static LauncherEdit Refresh(Package source) {
            if (!source.Prewarm) {
                throw new InvalidOperationException("Use -Prewarm to wrap a standalone task before updating the layer.");
            }

            return new LauncherEdit(source, source.Group, LauncherEditKind.RefreshDecorator);
        }

        public static LauncherEdit FromReference(Package source, Package reference, string group) {
            if (reference == null || reference.LauncherImage == null ||
                    source.Data.Administrator != reference.Data.Administrator) {
                throw new InvalidDataException("The reference and input must have the same elevation policy.");
            }

            return FromTemplate(source, reference.LauncherImage, group);
        }

        public static LauncherEdit FromTemplate(Package source, byte[] image, string group) {
            string id = Package.Digest(image);
            if (source.RuntimeId == id) {
                return Policy(source, group);
            }

            LauncherLibrary.Current.RequireCurrent(id, source.Data.Administrator);
            return new LauncherEdit(source, group, LauncherEditKind.ReplaceRuntime, (byte[])image.Clone());
        }

        internal Package SelectBase(string mode, bool keep) {
            if (Kind == LauncherEditKind.RefreshDecorator) {
                if (mode != source.WindowMode || keep != source.KeepOpen) {
                    throw new InvalidOperationException("A layer refresh must preserve the window policy.");
                }

                return source.Undecorate();
            }

            return Kind == LauncherEditKind.ReplaceRuntime ? Package.Create(replacement, source.Data, mode, keep) : source;
        }

        public Package Apply(string directory, string mode, bool keep) {
            return SelectBase(mode, keep).WithPrewarmGroup(directory, Group);
        }
    }
}
