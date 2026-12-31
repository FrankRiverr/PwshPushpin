using System;
using System.Collections;
using System.IO;
using System.Management.Automation;
using System.Runtime.InteropServices;

namespace PwshPushpin.LocalEngine {
    public sealed partial class Engine {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        internal static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr security,
            uint creation, uint flags, IntPtr template);

        [DllImport("kernel32.dll")]
        private static extern bool WriteFile(IntPtr pipe, ref byte value, int count, out int written, IntPtr overlapped);

        [DllImport("kernel32.dll")]
        private static extern bool ReadFile(IntPtr pipe, [Out] byte[] value, int count, out int read, IntPtr overlapped);

        [DllImport("kernel32.dll")]
        private static extern bool CloseHandle(IntPtr handle);

        [DllImport("kernel32.dll")]
        private static extern bool GetNamedPipeServerProcessId(IntPtr pipe, out int processId);

        private static void Reply(IntPtr handle, byte value) {
            int count;
            if (!WriteFile(handle, ref value, 1, out count, IntPtr.Zero) || count != 1) {
                throw new EndOfStreamException();
            }
        }

        private static byte[] Receive(IntPtr handle, int length) {
            var data = new byte[length];
            var block = new byte[Math.Min(length, 32 * 1024)];
            int offset = 0;
            while (offset < length) {
                int count;
                if (!ReadFile(handle, block, Math.Min(block.Length, length - offset), out count, IntPtr.Zero) || count <= 0) {
                    throw new EndOfStreamException();
                }

                Buffer.BlockCopy(block, 0, data, offset, count);
                offset += count;
            }

            return data;
        }

        private static void BindLaunch(IntPtr handle, string root, SessionState session, IDictionary parameters, StandbyAssignment request) {
            int flags = request.Flags;
            if (request.Terminal || (flags & 0xf0) != 0) {
                throw new InvalidDataException("Invalid assignment.");
            }

            string key = request.SessionKey;
            parameters["TaskId"] = request.TaskId;
            parameters["SessionKey"] = key;
            parameters["Mode"] = (flags & 1) == 0 ? "Auto" : "Hidden";
            if ((flags & 2) != 0) {
                parameters["CaptureResult"] = true;
                if ((flags & 4) != 0) {
                    parameters["Compact"] = true;
                }

                if ((flags & 8) != 0) {
                    parameters["TextInput"] = true;
                }
            } else {
                parameters["Echo"] = true;
            }

            Reply(handle, StandbyAssignment.Decoding);
            var protectedSession = Receive(handle, request.BodyLength);
            Reply(handle, StandbyAssignment.Unprotecting);
            var snapshot = DecodeSession(protectedSession, key, delegate { Reply(handle, StandbyAssignment.Parsing); });
            var context = new Engine { Data = snapshot };
            Reply(handle, StandbyAssignment.Restoring);
            TerminalContext.ResetUnmappedVariables(context.Data.Environment.Keys);
            context.RestoreEnvironment(session);
            TerminalContext.RepairTemp(session);
            context.CheckEnvironment();
            pending = new PreparedData { Root = root, Key = key, Data = context.Data };
        }

        // Keep the control channel separate from stdin. No script or module runs during binding.
        public static bool Accept(string root, SessionState session, IDictionary parameters) {
            const uint readWrite = 0xC0000000, openExisting = 3, identifyOnly = 0x00110000;
            string name = @"\\.\pipe\Pushpin.Wait." + Path.GetFileName(root);
            var handle = CreateFileW(name, readWrite, 0, IntPtr.Zero, openExisting, identifyOnly, IntPtr.Zero);
            if (handle == new IntPtr(-1)) {
                return false;
            }

            bool bindingConsole = false;
            try {
                int owner;
                if (Receive(handle, 1)[0] != StandbyAssignment.Reserved ||
                        !GetNamedPipeServerProcessId(handle, out owner) || !StandbyTicket.Read(root).Matches(owner)) {
                    return false;
                }

                Reply(handle, StandbyAssignment.Ready);
                var request = new StandbyAssignment(Receive(handle, StandbyAssignment.HeaderSize));
                bool editor = parameters.Contains("PrepareEditor");
                if (request.Terminal != editor) {
                    return false;
                }

                if (request.Terminal) {
                    bindingConsole = true;
                    return AcceptTerminal(handle, request, session);
                }

                if (request.NeedsConsole) {
                    bindingConsole = true;
                    ConsoleBinding.Open().Attach(ConsoleTarget.Read(Receive(handle, ConsoleTarget.Size)));
                }

                BindLaunch(handle, root, session, parameters, request);
                Reply(handle, StandbyAssignment.Bound);
                return Receive(handle, 1)[0] == StandbyAssignment.Commit;
            } catch (EndOfStreamException) {
                return false;
            } catch (Exception ex) {
                if (!bindingConsole) {
                    Console.Error.WriteLine("Shared worker initialization failed. " + ex.Message);
                }

                return false;
            } finally {
                CloseHandle(handle);
            }
        }
    }
}
