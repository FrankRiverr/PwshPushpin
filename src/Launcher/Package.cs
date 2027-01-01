using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PwshPushpin.Runtime {
    public sealed partial class Package {
        internal byte[] SessionBlob {
            get; private set;
        }

        internal string SourceFile { get; private set; }
        internal IRunnerFiles Runners { get; private set; }

        public string SessionKey {
            get; private set;
        }

        public bool UsesResource {
            get; private set;
        }

        public string VariableCompression {
            get { return Data.CompressedVariables ? "Deflate" : "None"; }
        }

        public int FormatVersion {
            get {
                return Format;
            }
        }

        private const int Format = 3;
        private const DataProtectionScope Scope = DataProtectionScope.CurrentUser;

        private enum ReadPurpose {
            Inspect,
            Launch,
            Handoff
        }

        private readonly byte[] image, task;
        private byte[] original;
#if !STANDARD_PUSHPIN
        private TaskDecoration decoration;
#endif

        public string TaskId { get; private set; }
        public string RuntimeId { get; private set; }
        public string WindowMode { get; private set; }
        public bool KeepOpen { get; private set; }
        public TaskData Data { get; private set; }

        public string Group {
            get {
#if STANDARD_PUSHPIN
                return null;
#else
                return decoration == null ? null : decoration.Group;
#endif
            }
        }

        public bool Prewarm { get { return Group != null; } }

        public string DecoratorId {
            get {
#if STANDARD_PUSHPIN
                return null;
#else
                return decoration == null ? null : decoration.Id;
#endif
            }
        }

        public string BaseDigest {
            get {
#if !STANDARD_PUSHPIN
                if (decoration != null && decoration.BaseDigest != null) {
                    return decoration.BaseDigest;
                }
#endif
                return original == null ? null : Digest(original);
            }
        }

        private Package(byte[] launcher, byte[] sealedTask, TaskData data, string mode, bool keep,
                ReadPurpose purpose = ReadPurpose.Inspect, string runtimeId = null) {
            ValidatePolicy(mode, keep);

            if (purpose == ReadPurpose.Inspect) {
                image = launcher;
                task = sealedTask;
            }

            Data = data;
            WindowMode = mode;
            KeepOpen = keep;

            RuntimeId = runtimeId ?? Digest(launcher);
            TaskId = Digest(sealedTask);
        }

        public static void ValidatePolicy(string mode, bool keep) {
            bool independent = mode == "NewConsole" || mode == "NewWindow";
            if (!independent && (keep || (mode != "Auto" && mode != "Hidden" && mode != "Current"))) {
                throw new InvalidDataException("Invalid Pushpin window policy.");
            }
        }

        public static string Digest(byte[] bytes) {
            return TaskDigest.Hex(TaskDigest.Compute(bytes));
        }

        private static byte[] Binding(byte[] image, byte[] source) {
            var key = new byte[2 * TaskLimits.DigestBytes];
            Buffer.BlockCopy(TaskDigest.Compute(image), 0, key, 0, TaskLimits.DigestBytes);
            Buffer.BlockCopy(TaskDigest.Compute(source), 0, key, TaskLimits.DigestBytes, TaskLimits.DigestBytes);
            return key;
        }

        private static TaskData Decode(byte[] block, byte[] key) {
            byte[] bytes = ProtectedData.Unprotect(block, key, Scope);

            try {
                return TaskCodec.Decode(bytes);
            } finally {
                Array.Clear(bytes, 0, bytes.Length);
            }
        }

        private static Package ReadData(byte[] image, byte[] task, string mode, bool keep, ReadPurpose purpose) {
            using (var stream = new BinaryReader(new MemoryStream(task))) {
                stream.BaseStream.Position = sizeof(int);
                int length = stream.ReadInt32();
                if (length < 1 || length >= task.Length - stream.BaseStream.Position) {
                    throw new InvalidDataException("Invalid source size.");
                }

                byte[] source = stream.ReadBytes(length);
                int processSize = stream.ReadInt32();
                if (processSize <= 0 || processSize > task.Length - stream.BaseStream.Position) {
                    throw new InvalidDataException("Invalid launch plan size.");
                }

                byte[] process = stream.ReadBytes(processSize);
                var binding = Binding(image, source);
                TaskData data = Decode(process, binding);
                string runtimeId = TaskDigest.Hex(binding);
                var pkg = new Package(image, task, data, mode, keep, purpose, runtimeId);

                pkg.SessionKey = Digest(process);
                pkg.SessionBlob = stream.ReadBytes(task.Length - (int)stream.BaseStream.Position);
                if (pkg.SessionBlob.Length == 0) {
                    throw new InvalidDataException("Missing session plan.");
                }

                // Inspection needs metadata, the actual launcher does not.
                if (purpose != ReadPurpose.Launch) {
                    data.MergeSession(Decode(pkg.SessionBlob, Encoding.ASCII.GetBytes(pkg.SessionKey)));
                }

                using (var reader = new BinaryReader(new MemoryStream(source), new UTF8Encoding(false, true))) {
                    if (reader.ReadString() != "PwshPushpin.Source/2") {
                        throw new InvalidDataException("Invalid task version.");
                    }

                    data.Script = reader.ReadString();
                    int count = reader.ReadInt32();
                    if (count < 0 || count > 10000) {
                        throw new InvalidDataException("Invalid function count.");
                    }

                    for (int i = 0; i < count; i++) {
                        data.Functions.Add(reader.ReadString(), reader.ReadString());
                    }

                    if (reader.BaseStream.Position != source.Length) {
                        throw new InvalidDataException("Invalid task size.");
                    }
                }

                return pkg;
            }
        }

        public static Package Open(string path) {
            return OpenFile(path, ReadPurpose.Inspect);
        }

        internal static Package ForLaunch(string path) {
            return OpenFile(path, ReadPurpose.Launch);
        }

        private static Package OpenFile(string path, ReadPurpose purpose) {
            using (var file = File.OpenRead(path)) {
                return ReadFile(file, purpose);
            }
        }

        private static Package ReadFile(FileStream file, ReadPurpose purpose) {
            var input = new TaskInput(file);
            var package = ParseCore(input, purpose, new byte[input.Length]);
            package.SourceFile = file.Name;
            return package;
        }

        public static Package Parse(byte[] file) {
            using (var stream = new MemoryStream(file, false)) {
                var input = new TaskInput(stream);
                return ParseCore(input, ReadPurpose.Inspect, new byte[input.Length]);
            }
        }

#if DESKTOP_CONTROLLER
        internal static Package ForHandoff(TaskInput input, byte[] scratch) {
            return ParseCore(input, ReadPurpose.Handoff, scratch);
        }
#endif

        private static Package ParseCore(TaskInput input, ReadPurpose purpose, byte[] file) {
            bool editing = purpose == ReadPurpose.Inspect;
            var container = input.Read(file, editing);
            var task = container.Task;
            var policy = container.Policy;

            if (task.Length < sizeof(int) || BitConverter.ToInt32(task, 0) != -Format) {
                throw new InvalidDataException("Unsupported PwshPushpin task format.");
            }

            // Verify all policy bytes, including DPAPI metadata.
            if (policy.Length <= TaskLimits.DigestBytes) {
                throw new InvalidDataException("Truncated policy.");
            }

            byte[] expected = TaskDigest.Compute(policy, TaskLimits.DigestBytes, policy.Length - TaskLimits.DigestBytes);

            for (int k = 0; k < expected.Length; k++) {
                if (expected[k] != policy[k]) {
                    throw new InvalidDataException("Policy checksum mismatch.");
                }
            }

            var encrypted = new byte[policy.Length - TaskLimits.DigestBytes];
            Buffer.BlockCopy(policy, TaskLimits.DigestBytes, encrypted, 0, encrypted.Length);
            policy = encrypted;

            using (var config = new BinaryReader(new MemoryStream(ProtectedData.Unprotect(policy, TaskDigest.Compute(task), Scope)), Encoding.UTF8)) {
                string revision = config.ReadString();
                if (revision != "PwshPushpin.Policy/2") {
                    throw new InvalidDataException("Unsupported standalone task policy. Use the module that created the task.");
                }

                string mode = config.ReadString();
                bool keep = config.ReadBoolean();
                if (config.BaseStream.Position != config.BaseStream.Length) {
                    throw new InvalidDataException("Trailing policy bytes.");
                }

                var pkg = ReadData(container.Image, task, mode, keep, purpose);
                if (editing) {
                    pkg.original = file;
                }

#if !STANDARD_PUSHPIN
                var layer = input.Decoration;
                if (layer != null && pkg.Data.Administrator) {
                    throw new InvalidDataException("A prewarm layer requires a standard user task.");
                }

                pkg.decoration = layer;
#endif
#if PUSHPIN_EXE
                pkg.Runners = CompactRunnerFiles.ForBase(container.Image, pkg.RuntimeId);
#endif
                pkg.UsesResource = container.UsesResource;
                return pkg;
            }
        }
    }
}
