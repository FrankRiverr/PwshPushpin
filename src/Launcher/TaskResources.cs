using System;
using System.IO;

namespace PwshPushpin.Runtime {
    internal interface IRunnerFiles {
        Stream Open(string name);
    }

    internal sealed class ManifestRunnerFiles : IRunnerFiles {
        internal static readonly ManifestRunnerFiles Instance = new ManifestRunnerFiles();

        private ManifestRunnerFiles() {
        }

        public Stream Open(string name) {
            return typeof(ManifestRunnerFiles).Assembly.GetManifestResourceStream(name);
        }
    }

#if PUSHPIN_EXE
    internal sealed class CompactRunnerFiles : IRunnerFiles {
        private readonly IRunnerFiles source;

        internal static IRunnerFiles ForBase(byte[] image, string runtimeId) {
#if SHARED_RUNNERS
            return new CompactRunnerFiles(new BaseRunnerFiles(image, runtimeId));
#else
#if PUBLISHED_BASE
            if (Array.IndexOf(PublishedBases.UserTemplates, runtimeId) < 0) {
                throw new InvalidDataException("This compatibility layer requires a published base.");
            }
#endif
            return new CompactRunnerFiles(ManifestRunnerFiles.Instance);
#endif
        }

        private CompactRunnerFiles(IRunnerFiles source) {
            this.source = source;
        }

        public Stream Open(string name) {
            if (name != "Execute.ps1") {
                return source.Open(name);
            }

            // The batch host expects the exact original UTF-8 file including its preamble.
            using (var script = source.Open("Direct.ps1")) {
                if (script == null || !script.CanSeek || script.Length < ExecuteSection.Offset + ExecuteSection.Length) {
                    throw new InvalidDataException("Missing inline batch script.");
                }

                byte[] prefix = System.Text.Encoding.UTF8.GetPreamble();
                var bytes = new byte[prefix.Length + ExecuteSection.Length];
                prefix.CopyTo(bytes, 0);
                script.Position = ExecuteSection.Offset;
                TaskInput.ReadExactly(script, bytes, ExecuteSection.Length, prefix.Length);
                return new MemoryStream(bytes, false);
            }
        }
    }
#endif

#if SHARED_RUNNERS
    internal sealed class BaseRunnerFiles : IRunnerFiles {
        private readonly byte[] image;
        private readonly RunnerAsset[] assets;

        internal BaseRunnerFiles(byte[] verifiedTemplate, string runtimeId) {
            image = verifiedTemplate;
            assets = RunnerCatalog.For(runtimeId);
        }

        public Stream Open(string name) {
            foreach (var asset in assets) {
                if (String.Equals(name, asset.Name, StringComparison.Ordinal)) {
                    return new MemoryStream(image, asset.Start, asset.Length, false, false);
                }
            }

            throw new InvalidDataException("Missing standalone runner resource.");
        }
    }

    internal sealed class RunnerAsset {
        internal readonly string Name;
        internal readonly int Start, Length;

        internal RunnerAsset(string name, int start, int length) {
            Name = name;
            Start = start;
            Length = length;
        }
    }
#endif
}
