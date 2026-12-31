using System;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PwshPushpin {
    internal sealed class StandbyTicket {
        internal const string Marker = "Waiting.dat";
        internal const string Runner = "Wait.ps1";

        private readonly int ownerId, workerId;
        private readonly long ownerBirth, workerBirth;

        private StandbyTicket(BinaryReader data) {
            ownerId = data.ReadInt32();
            ownerBirth = data.ReadInt64();
            workerId = data.ReadInt32();
            workerBirth = data.ReadInt64();
            if (data.ReadString() != Runner || data.BaseStream.Position != data.BaseStream.Length) {
                throw new InvalidDataException("Invalid standby reservation.");
            }
        }

        private static byte[] Entropy(string root) {
            return Encoding.UTF8.GetBytes("Pushpin.Standby/1|" + root.ToUpperInvariant());
        }

        internal static void Write(string root, Process worker) {
            using (var owner = Process.GetCurrentProcess()) {
                using (var stream = new MemoryStream()) {
                    using (var data = new BinaryWriter(stream)) {
                        data.Write(owner.Id);
                        data.Write(owner.StartTime.ToFileTimeUtc());
                        data.Write(worker.Id);
                        data.Write(worker.StartTime.ToFileTimeUtc());
                        data.Write(Runner);
                        data.Flush();
                        var bytes = ProtectedData.Protect(stream.ToArray(), Entropy(root), DataProtectionScope.CurrentUser);
                        using (var output = File.Open(Path.Combine(root, Marker), FileMode.CreateNew, FileAccess.Write, FileShare.None)) {
                            output.Write(bytes, 0, bytes.Length);
                        }
                    }
                }
            }
        }

        internal static StandbyTicket Read(string root) {
            var file = new FileInfo(Path.Combine(root, Marker));
            if (!file.Exists || (file.Attributes & FileAttributes.ReparsePoint) != 0 || file.Length > 4096) {
                throw new InvalidDataException("Missing or invalid standby reservation.");
            }

            var payload = ProtectedData.Unprotect(File.ReadAllBytes(file.FullName), Entropy(root), DataProtectionScope.CurrentUser);
            using (var data = new BinaryReader(new MemoryStream(payload))) {
                return new StandbyTicket(data);
            }
        }

        private static bool Alive(int id, long birth) {
            try {
                using (var process = Process.GetProcessById(id)) {
                    return !process.HasExited && process.StartTime.ToFileTimeUtc() == birth;
                }
            } catch (ArgumentException) {
                return false;
            }
        }

        internal bool InUse {
            get { return Alive(ownerId, ownerBirth) || Alive(workerId, workerBirth); }
        }

        internal bool Matches(int server) {
            using (var worker = Process.GetCurrentProcess()) {
                return server == ownerId && worker.Id == workerId && worker.StartTime.ToFileTimeUtc() == workerBirth &&
                    Alive(ownerId, ownerBirth);
            }
        }
    }
}
