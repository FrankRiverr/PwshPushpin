using System;
using System.Diagnostics;
using System.IO;
using System.Management.Automation;
using System.Runtime.InteropServices;

namespace PwshPushpin.LocalEngine {
    public sealed partial class Engine {
        public static bool Interactive { get; private set; }
        public static bool LoadProfiles { get; private set; }

        private static bool AcceptTerminal(IntPtr handle, StandbyAssignment header, SessionState session) {
            if (Text(session.PSVariable.GetValue("PSEdition")) != "Core") {
                return false;
            }

            var request = new TerminalHandoff(handle, header, new TerminalContext(session, preset));
            preset = null;
            return request.Attach();
        }

        private sealed class TerminalHandoff {
            private readonly IntPtr channel;
            private readonly int client, size;
            private readonly TerminalContext context;

            internal TerminalHandoff(IntPtr channel, StandbyAssignment header, TerminalContext context) {
                this.channel = channel;
                this.context = context;
                client = header.Client;
                size = header.BodyLength;
                if (size <= 0 || size > TerminalPayload.MaxLength || client <= 0) {
                    throw new InvalidDataException("Invalid terminal assignment.");
                }
            }

            internal bool Attach() {
                var console = ConsoleBinding.Open();
                var bytes = Receive(channel, size);
                long start = Stopwatch.GetTimestamp();
                bool loadProfiles;
                try {
                    var request = TerminalPayload.Read(bytes);
                    context.Apply(request);
                    loadProfiles = request.LoadProfile;
                } finally {
                    Array.Clear(bytes, 0, bytes.Length);
                }

                long applied = Stopwatch.GetTimestamp();
                console.Attach(new ConsoleTarget(client));
                long attached = Stopwatch.GetTimestamp();
                Send(new TerminalReceipt(start, applied, attached, context.Changes, context.Removals, preparedMethods));
                if (Receive(channel, 1)[0] != StandbyAssignment.Commit) {
                    return false;
                }

                LoadProfiles = loadProfiles;
                Interactive = true;
                return true;
            }

            [DllImport("kernel32.dll", SetLastError = true, EntryPoint = "WriteFile")]
            private static extern bool WriteTimings(IntPtr pipe, byte[] bytes, int count, out int written, IntPtr overlapped);

            private void Send(TerminalReceipt receipt) {
                var reply = receipt.Encode();
                int written;
                if (!WriteTimings(channel, reply, reply.Length, out written, IntPtr.Zero) || written != reply.Length) {
                    throw new EndOfStreamException();
                }
            }
        }
    }
}
