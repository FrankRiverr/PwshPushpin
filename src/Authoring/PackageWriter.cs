using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PwshPushpin.Runtime {
    public sealed partial class Package {
        public static Package Create(byte[] image, TaskData data, string mode, bool keep) {
            LauncherLibrary.Current.RequireCurrent(Digest(image), data.Administrator);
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
            byte[] session = TaskCodec.EncodeSession(data);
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

        public byte[] WithPolicy(string mode, bool keep) {
            if (image == null || task == null) {
                throw new InvalidOperationException("Reopen the package for editing.");
            }

            ValidatePolicy(mode, keep);
            bool unchanged = original != null && mode == WindowMode && keep == KeepOpen;
            var bytes = unchanged ? original : WriteStandalone(mode, keep);
            if (decoration != null) {
                return decoration.Write(bytes);
            }

            return unchanged ? (byte[])bytes.Clone() : bytes;
        }

        private byte[] WriteStandalone(string mode, bool keep) {
            byte[] policy;

            using (var data = new MemoryStream()) {
                using (var writer = new BinaryWriter(data, Encoding.UTF8)) {
                    writer.Write("PwshPushpin.Policy/2");
                    writer.Write(mode);
                    writer.Write(keep);

                    writer.Flush();

                    policy = ProtectedData.Protect(data.ToArray(), TaskDigest.Compute(task), Scope);
                }
            }

            byte[] block = new byte[TaskLimits.DigestBytes + policy.Length];
            Buffer.BlockCopy(TaskDigest.Compute(policy), 0, block, 0, TaskLimits.DigestBytes);
            Buffer.BlockCopy(policy, 0, block, TaskLimits.DigestBytes, policy.Length);
            policy = block;

            return TaskContainer.Write(image, task, policy, UsesResource);
        }
    }
}
