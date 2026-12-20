using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PwshPushpin.Runtime {
    public sealed class Package {
        internal byte[] SessionBlob {
            get; private set;
        }

        public string SessionKey {
            get; private set;
        }

        public bool UsesResource {
            get; private set;
        }

        public int FormatVersion {
            get {
                return Format;
            }
        }

        private const int Format = 3;
        private const DataProtectionScope Scope = DataProtectionScope.CurrentUser;

        private readonly byte[] image, task;
        public readonly string TaskId, RuntimeId, WindowMode;
        public readonly bool KeepOpen;
        public readonly TaskData Data;

        private Package(byte[] launcher, byte[] sealedTask, TaskData data, string mode, bool keep, bool launchOnly = false) {
            ValidatePolicy(mode, keep);

            image = launcher;
            task = sealedTask;
            Data = data;
            WindowMode = mode;
            KeepOpen = keep;

            // Binding has already verified the launcher digest on the execution path.
            RuntimeId = launchOnly ? null : Digest(image);
            TaskId = Digest(task);
        }

        public static void ValidatePolicy(string mode, bool keep) {
            bool independent = mode == "NewConsole" || mode == "NewWindow";
            if (!independent && (keep || (mode != "Auto" && mode != "Hidden" && mode != "Current"))) {
                throw new InvalidDataException("Invalid Pushpin window policy.");
            }
        }

        private static byte[] Hash(byte[] bytes) {
            using (var sha = SHA256.Create()) {
                return sha.ComputeHash(bytes);
            }
        }

        public static string Digest(byte[] bytes) {
            return BitConverter.ToString(Hash(bytes)).Replace("-", "");
        }

        public static Package Create(byte[] image, TaskData data, string mode, bool keep) {
            byte[] raw = TaskCodec.WriteLaunch(data);
            if (raw.Length > TaskContainer.Limit) {
                throw new InvalidDataException("Pushpin launch plan is too large.");
            }

            byte[] sources;

            using (var stream = new MemoryStream()) {
                using (var writer = new BinaryWriter(stream, new UTF8Encoding(false, true))) {
                    writer.Write("PwshPushpin.Source/2");
                    writer.Write(data.Script);
                    writer.Write(data.Functions.Count);

                    foreach (var f in data.Functions) {
                        writer.Write(f.Key);
                        writer.Write(f.Value);
                    }

                    writer.Flush();
                    sources = stream.ToArray();
                }
            }

            byte[] process;

            try {
                process = ProtectedData.Protect(raw, Binding(image, sources), Scope);
            } finally {
                Array.Clear(raw, 0, raw.Length);
            }

            string sessionKey = Digest(process);
            byte[] session = TaskCodec.WriteSession(data);
            byte[] blob;

            try {
                blob = ProtectedData.Protect(session, Encoding.ASCII.GetBytes(sessionKey), Scope);
            } finally {
                Array.Clear(session, 0, session.Length);
            }

            using (var stream = new MemoryStream()) {
                using (var writer = new BinaryWriter(stream)) {
                    writer.Write(-Format);
                    writer.Write(sources.Length);
                    writer.Write(sources);
                    writer.Write(process.Length);
                    writer.Write(process);
                    writer.Write(blob);

                    writer.Flush();
                    return new Package(image, stream.ToArray(), data, mode, keep) {
                        SessionKey = sessionKey,
                        SessionBlob = blob
                    };
                }
            }
        }

        private static byte[] Binding(byte[] image, byte[] source) {
            var key = new byte[64];
            Buffer.BlockCopy(Hash(image), 0, key, 0, 32);
            Buffer.BlockCopy(Hash(source), 0, key, 32, 32);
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

        private static Package ReadData(byte[] image, byte[] task, string mode, bool keep, bool launchOnly) {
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
                TaskData data = Decode(process, Binding(image, source));
                var pkg = new Package(image, task, data, mode, keep, launchOnly);

                pkg.SessionKey = Digest(process);
                pkg.SessionBlob = stream.ReadBytes(task.Length - (int)stream.BaseStream.Position);
                if (pkg.SessionBlob.Length == 0) {
                    throw new InvalidDataException("Missing session plan.");
                }

                // Inspection needs metadata, the actual launcher does not.
                if (!launchOnly) {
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

        public static int ResourceOffset(byte[] image) {
            return TaskContainer.Slot(image);
        }

        public static Package Open(string path) {
            return OpenFile(path, false);
        }

        internal static Package ForLaunch(string path) {
            return OpenFile(path, true);
        }

        private static Package OpenFile(string path, bool launchOnly) {
            using (var file = File.OpenRead(path)) {
                if (file.Length > TaskContainer.Limit) {
                    throw new InvalidDataException("File exceeds the Pushpin package limit.");
                }

                using (var reader = new BinaryReader(file)) {
                    return ParseCore(reader.ReadBytes((int)file.Length), launchOnly);
                }
            }
        }

        public static Package Parse(byte[] file) {
            return ParseCore((byte[])file.Clone(), false);
        }

        private static Package ParseCore(byte[] file, bool launchOnly) {
            var container = TaskContainer.Read(file);
            var task = container.Task;
            var policy = container.Policy;

            if (task.Length < sizeof(int) || BitConverter.ToInt32(task, 0) != -Format) {
                throw new InvalidDataException("Unsupported PwshPushpin task format.");
            }

            // Verify all policy bytes, including DPAPI metadata.
            if (policy.Length <= 32) {
                throw new InvalidDataException("Truncated policy.");
            }

            byte[] expected = HashRange(policy, 32, policy.Length - 32);

            for (int k = 0; k < expected.Length; k++) {
                if (expected[k] != policy[k]) {
                    throw new InvalidDataException("Policy checksum mismatch.");
                }
            }

            var encrypted = new byte[policy.Length - 32];
            Buffer.BlockCopy(policy, 32, encrypted, 0, encrypted.Length);
            policy = encrypted;

            using (var config = new BinaryReader(new MemoryStream(ProtectedData.Unprotect(policy, Hash(task), Scope)), Encoding.UTF8)) {
                if (config.ReadString() != "PwshPushpin.Policy/2") {
                    throw new InvalidDataException("Unknown policy version.");
                }

                string mode = config.ReadString();
                bool keep = config.ReadBoolean();
                if (config.BaseStream.Position != config.BaseStream.Length) {
                    throw new InvalidDataException("Trailing policy bytes.");
                }

                var pkg = ReadData(container.Image, task, mode, keep, launchOnly);
                pkg.UsesResource = container.UsesResource;
                return pkg;
            }
        }

        private static byte[] HashRange(byte[] bytes, int offset, int length) {
            using (var sha = SHA256.Create()) {
                return sha.ComputeHash(bytes, offset, length);
            }
        }

        public byte[] WithPolicy(string mode, bool keep) {
            ValidatePolicy(mode, keep);
            byte[] policy;

            using (var data = new MemoryStream()) {
                using (var writer = new BinaryWriter(data, Encoding.UTF8)) {
                    writer.Write("PwshPushpin.Policy/2");
                    writer.Write(mode);
                    writer.Write(keep);
                    writer.Flush();

                    policy = ProtectedData.Protect(data.ToArray(), Hash(task), Scope);
                }
            }

            byte[] block = new byte[32 + policy.Length];
            Buffer.BlockCopy(Hash(policy), 0, block, 0, 32);
            Buffer.BlockCopy(policy, 0, block, 32, policy.Length);
            policy = block;

            return TaskContainer.Write(image, task, policy);
        }
    }
}
