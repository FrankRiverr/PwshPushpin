using System;
using System.IO;
using System.Text;

namespace PwshPushpin.Runtime {
    // One layout for both sides of the desktop handshake.
    internal sealed class DesktopFrame {
        private const int IdOffset = 8;
        private const int IdLength = TaskLimits.DigestBytes * 2;
        private const int Size = IdOffset + IdLength;
        private const byte Invocation = 1, Capture = 2, Hidden = 4, Text = 8;
        private const byte KnownFlags = Invocation | Capture | Hidden | Text;
        internal const byte FileHandle = 5;

        internal static void Write(Stream pipe, DesktopRequest request, byte[] path) {
            if (path.Length > PrewarmWire.Chunk) {
                throw new InvalidDataException("Package path is too long.");
            }

            var plan = request.Plan;
            var header = new byte[Size];
            header[0] = PrewarmWire.Version;
            header[1] = (byte)((request.Native ? 0 : Invocation) | (plan.Batch ? Capture : 0) |
                (plan.Mode == "Hidden" ? Hidden : 0) | (plan.TextInput ? Text : 0));
            header[2] = request.Input;
            header[3] = request.Output;
            header[4] = request.Error;
            header[5] = (byte)path.Length;
            header[6] = (byte)(path.Length >> 8);
            Encoding.ASCII.GetBytes(plan.Package.TaskId, 0, IdLength, header, IdOffset);

            pipe.Write(header, 0, header.Length);
            if (path.Length != 0) {
                pipe.Write(path, 0, path.Length);
            }
        }

#if DESKTOP_CONTROLLER
        private readonly byte[] header;
        private byte Flags => header[1];
        internal bool Native => (Flags & Invocation) == 0;
        internal bool Batch => (Flags & Capture) != 0;
        internal bool TextInput => (Flags & Text) != 0;
        internal string Mode => (Flags & Hidden) == 0 ? "Auto" : "Hidden";
        internal byte Input => header[2];
        internal byte Output => header[3];
        internal byte Error => header[4];
        internal int PathLength => header[5] + (header[6] << 8);
        internal bool Manager => Native && PathLength != 0;
        internal string Kind => Manager ? "Manager" : Native ? (Batch ? "Result" : "Command") : "Invoke";

        internal DesktopFrame(BinaryReader reader) {
            header = PrewarmWire.ReadBytes(reader, Size);
        }

        internal bool Valid {
            get {
                if (header[0] != PrewarmWire.Version || (Flags & ~KnownFlags) != 0 || header[7] != 0 ||
                        Input < 1 || Input > ConsoleTarget.Pipe || Output < 1 || Output > FileHandle ||
                        Error < 1 || Error > FileHandle || PathLength > PrewarmWire.Chunk) {
                    return false;
                }

                return Native ? !TextInput :
                    Batch && PathLength > 0 && Output == ConsoleTarget.Pipe && Error == ConsoleTarget.Pipe;
            }
        }

        internal bool Matches(Package package, string group) {
            if (package.TaskId != Encoding.ASCII.GetString(header, IdOffset, IdLength)) {
                return false;
            }

            if (!Native) {
                return true;
            }

            if (!Manager && package.Group != group) {
                return false;
            }

            bool redirected = Output == ConsoleTarget.Pipe || Output == FileHandle;
            var output = LaunchPlan.OutputFor(package, redirected);
            return Mode == package.WindowMode && !package.KeepOpen && output != LaunchOutput.Objects &&
                Batch == (output == LaunchOutput.Result);
        }
#endif
    }
}
