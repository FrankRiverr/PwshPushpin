using System;
using System.Collections.Generic;
using System.IO;

namespace PwshPushpin.Runtime {
    public sealed partial class Package {
        internal byte[] LauncherImage {
            get { return image; }
        }

        internal static Package Inspect(FileStream file) {
            return ReadFile(file, ReadPurpose.Inspect);
        }

        private Package WithLayer(TaskDecoration value) {
            var changed = (Package)MemberwiseClone();
            changed.decoration = value;
            return changed;
        }

        public Package Decorate(byte[] launcher, string group) {
            if (Data.Administrator || Prewarm) {
                throw new InvalidOperationException("Only ordinary user tasks can be decorated.");
            }

            var layer = TaskDecoration.Create(launcher, group);
            LauncherLibrary.Current.Identify(RuntimeId, Data.Administrator, layer.Id);
            return WithLayer(layer);
        }

        public string PrewarmRestriction(string mode, bool keep) {
            return DesktopRequest.Restriction(Data, mode, keep, Data.OutputMode == "Object");
        }

        public Package WithPrewarmGroup(string directory, string group) {
            if (String.IsNullOrEmpty(group)) {
                return Undecorate();
            }

            if (Prewarm) {
                return Group == group ? this : ChangeGroup(group);
            }

            return Decorate(LauncherLibrary.Current.ReadLayer(directory, RuntimeId), group);
        }

        public Package ChangeGroup(string group) {
            if (decoration == null) {
                throw new InvalidOperationException("Select a prewarm layer before changing its group.");
            }

            return WithLayer(decoration.WithGroup(group));
        }

        public Package Undecorate() {
            return Prewarm ? WithLayer(null) : this;
        }
    }

    // Keep the verified input separate from the replacement and its new identity.
    public sealed class PackageEdit {
        private readonly string path;
        private readonly string originalDigest;
        public Package Source { get; private set; }

        public PackageEdit(string fileName, bool replace) {
            path = Path.GetFullPath(fileName);
            if (replace && (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0) {
                throw new IOException("Choose a regular file for an in-place update.");
            }

            using (var file = File.OpenRead(path)) {
                Source = Package.Inspect(file);
                if (replace) {
                    originalDigest = FileDigest(file);
                }
            }
        }

        public bool Unchanged(Package candidate, string mode, bool keep) {
            return candidate.TaskId == Source.TaskId && candidate.RuntimeId == Source.RuntimeId &&
                mode == Source.WindowMode && keep == Source.KeepOpen && candidate.Group == Source.Group &&
                candidate.DecoratorId == Source.DecoratorId;
        }

        public Package WithLauncher(Package reference, string mode, bool keep) {
            return LauncherEdit.FromReference(Source, reference, null).SelectBase(mode, keep);
        }

        public void VerifyContent(Package saved) {
            if (saved.TaskId == Source.TaskId) {
                if (saved.RuntimeId != Source.RuntimeId || (saved.WindowMode == Source.WindowMode &&
                        saved.KeepOpen == Source.KeepOpen && saved.BaseDigest != Source.BaseDigest)) {
                    throw new InvalidDataException("The decorator changed the original starter.");
                }

                return;
            }

            var before = Source.Data;
            var after = saved.Data;
            if (before.Script != after.Script || !SameFunctions(before.Functions, after.Functions) ||
                    !SamePlan(before, after, TaskCodec.WriteLaunch) ||
                    !SamePlan(before, after, TaskCodec.WriteSession)) {
                throw new InvalidDataException("The launcher update changed the saved command or snapshot.");
            }
        }

        private static bool SameFunctions(Dictionary<string, string> before, Dictionary<string, string> after) {
            if (before.Count != after.Count) {
                return false;
            }

            using (var items = after.GetEnumerator()) {
                foreach (var item in before) {
                    if (!items.MoveNext() || items.Current.Key != item.Key || items.Current.Value != item.Value) {
                        return false;
                    }
                }
            }

            return true;
        }

        private static bool SamePlan(TaskData before, TaskData after, Func<TaskData, byte[]> encode) {
            byte[] first = encode(before);
            byte[] second = null;
            try {
                second = encode(after);
                if (first.Length != second.Length) {
                    return false;
                }

                for (int i = 0; i < first.Length; i++) {
                    if (first[i] != second[i]) {
                        return false;
                    }
                }

                return true;
            } finally {
                Array.Clear(first, 0, first.Length);
                if (second != null) {
                    Array.Clear(second, 0, second.Length);
                }
            }
        }

        private static string FileDigest(Stream file) {
            file.Position = 0;
            return TaskDigest.FromStream(file);
        }

        private void SaveOriginal(Stream original, string backup) {
            if (String.IsNullOrEmpty(backup)) {
                return;
            }

            string temp = Path.Combine(Path.GetDirectoryName(backup), ".pushpin-" + Guid.NewGuid().ToString("N") + ".tmp");
            var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None);
            try {
                using (stream) {
                    original.Position = 0;
                    original.CopyTo(stream);
                    stream.Flush(true);
                    if (FileDigest(stream) != originalDigest) {
                        throw new IOException("Backup verification failed.");
                    }
                }

                File.Move(temp, backup);
            } finally {
                if (File.Exists(temp)) {
                    File.Delete(temp);
                }
            }
        }

        public void Commit(string staged, string backup) {
            if (originalDigest == null) {
                throw new InvalidOperationException("This edit was opened for copying only.");
            }

            using (var input = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete)) {
                if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0 || input.Length > TaskLimits.MaxDecoratedBytes ||
                        FileDigest(input) != originalDigest) {
                    throw new IOException("The source changed during editing. Open it again.");
                }

                SaveOriginal(input, backup);
                if (!String.IsNullOrEmpty(staged)) {
                    File.Replace(staged, path, null);
                }
            }
        }
    }
}
