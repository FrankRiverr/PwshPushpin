using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal static class PrewarmWire {
        internal const byte Version = 5;
        internal const byte Preparing = 0x50, Ready = StandbyAssignment.Ready, Commit = StandbyAssignment.Commit;
        internal const int AdmissionMs = 2400;
        internal const int TaskBindingMs = 5000;
        internal const int DispatchMs = TaskBindingMs + 1000;
        internal const int ReplyMarginMs = 500;
        internal const byte Output = 1, Error = 2, Complete = 3;
        internal const int Chunk = 32768;
        internal const PipeOptions Private = (PipeOptions)0x20000000; // CurrentUserOnly on modern .NET.

        [DllImport("kernel32.dll")]
        private static extern bool GetNamedPipeClientProcessId(IntPtr pipe, out uint id);

        [DllImport("kernel32.dll")]
        private static extern bool GetNamedPipeServerProcessId(IntPtr pipe, out uint id);

        [StructLayout(LayoutKind.Sequential)]
        private struct BasicInfo {
            internal IntPtr exitStatus, peb, affinity, priority, pid, parent;
        }

        [DllImport("ntdll.dll")]
        private static extern int NtQueryInformationProcess(IntPtr handle, int kind, out BasicInfo info, int size, out int length);

        internal static int Parent(Process process) {
            BasicInfo info;
            int length;
            int size = IntPtr.Size * 6;
            if (NtQueryInformationProcess(process.Handle, 0, out info, size, out length) != 0 ||
                    length != size || info.pid.ToInt64() != process.Id) {
                return 0;
            }

            return (int)info.parent.ToInt64();
        }

        internal static int Peer(PipeStream pipe, bool server) {
            uint id;
            var handle = pipe.SafePipeHandle.DangerousGetHandle();
            bool ok = server ? GetNamedPipeClientProcessId(handle, out id) : GetNamedPipeServerProcessId(handle, out id);
            GC.KeepAlive(pipe);
            return ok ? (int)id : 0;
        }

        internal static bool UserContext() {
            using (var id = WindowsIdentity.GetCurrent()) {
                return !id.IsSystem && !new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator);
            }
        }

        internal static byte InputType(string source) {
            switch (source) {
                case "None": return 1;
                case "Character": return 2;
                case "Console": return 3;
                case "Pipe": return 4;
                default: return 0;
            }
        }

        internal static byte[] ReadBytes(BinaryReader reader, int count, int limit = Chunk) {
            if (count <= 0 || count > limit) {
                throw new InvalidDataException("Invalid Pushpin stream length.");
            }

            var bytes = reader.ReadBytes(count);
            if (bytes.Length != count) {
                throw new EndOfStreamException();
            }

            return bytes;
        }

        internal static IDisposable Deadline(IDisposable pipe, int milliseconds) {
            return new PipeDeadline(pipe, milliseconds);
        }

        // A callback already queued when the timer is disposed cannot close the next phase's pipe.
        private sealed class PipeDeadline : IDisposable {
            private readonly Timer timer;
            private IDisposable target;

            internal PipeDeadline(IDisposable pipe, int milliseconds) {
                target = pipe;
                timer = new Timer(Expire, null, milliseconds, Timeout.Infinite);
            }

            private void Expire(object state) {
                try {
                    var pipe = Interlocked.Exchange(ref target, null);
                    if (pipe != null) {
                        pipe.Dispose();
                    }
                } catch (IOException) {
                }
            }

            public void Dispose() {
                Interlocked.Exchange(ref target, null);
                timer.Dispose();
            }
        }

        internal static Thread Start(ThreadStart work) {
            var thread = new Thread(work) { IsBackground = true };
            thread.Start();
            return thread;
        }
    }
}
