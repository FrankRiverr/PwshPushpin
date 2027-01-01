#if !STANDARD_PUSHPIN
using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal sealed class PrewarmClient : IPrewarmDispatcher {
        private readonly string group;
#if PUSHPIN_EXE || DESKTOP_CONTROLLER
        private const bool Native = true;
#else
        private const bool Native = false;
#endif
#if PUSHPIN_EXE
        private const PipeOptions ConnectionOptions = PipeOptions.Asynchronous;
#else
        private const PipeOptions ConnectionOptions = PrewarmWire.Private | PipeOptions.Asynchronous;
#endif

        internal PrewarmClient(string group) {
            this.group = PrewarmGroup.Normalize(group);
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool WaitNamedPipeW(string name, uint timeout);

        private static string ExpectedController {
            get {
#if DESKTOP_CONTROLLER
                return ControlProtocol.Digest;
#else
                return ControllerBuild.Sha256;
#endif
            }
        }

        public bool TryExecute(LaunchPlan plan, Receipt receipt) {
            bool committed = false;
            try {
                if (!DesktopRequest.Eligible(plan) || !DesktopIdentity.Current.Available) {
                    return false;
                }

                string key = PrewarmGroup.Endpoint(plan.Package.Data.Engine, group, false);
                if (!WaitNamedPipeW(@"\\.\pipe\" + key, 20)) {
                    const int FileNotFound = 2;
                    if (Marshal.GetLastWin32Error() == FileNotFound && DesktopIdentity.Current.Elevated &&
                            DesktopRequest.Create(plan, Native) != null) {
                        DesktopActivation.Request(ExpectedController);
                    }

                    return false;
                }

                var request = DesktopRequest.Create(plan, Native);
                if (request == null) {
                    return false;
                }

                using (var pipe = new NamedPipeClientStream(".", key, PipeDirection.InOut,
                        ConnectionOptions, TokenImpersonationLevel.Identification)) {
                    pipe.Connect(40);
                    int controller;
                    using (var timeout = PrewarmWire.Deadline(pipe, PrewarmWire.AdmissionMs + PrewarmWire.ReplyMarginMs)) {
                        if (!new DesktopControllerPeer(ExpectedController).IsServer(pipe, out controller)) {
                            return false;
                        }

                        request.Send(pipe);
                        if (pipe.ReadByte() != PrewarmWire.Preparing) {
                            return false;
                        }
                    }

                    using (var timeout = PrewarmWire.Deadline(pipe, PrewarmWire.DispatchMs + PrewarmWire.ReplyMarginMs)) {
                        if (pipe.ReadByte() != PrewarmWire.Ready || PrewarmWire.Peer(pipe, false) != controller) {
                            return false;
                        }
                    }

                    // A failed write can still deliver the commitment. Never replay it.
                    committed = true;
                    pipe.WriteByte(PrewarmWire.Commit);
                    if (request.ForwardInput) {
                        PrewarmWire.Start(delegate { ForwardInput(pipe, plan.Input); });
                    }

                    Receive(pipe, plan.Batch, receipt);
                    return true;
                }
            } catch (Exception ex) {
                if (!committed) {
                    return false;
                }

                throw new IOException("Desktop dispatch failed after commit. The task was not retried. " + ex.Message, ex);
            }
        }

        private static void ForwardInput(PipeStream pipe, byte[] payload = null) {
            try {
                using (var source = payload == null ? Console.OpenStandardInput() : new MemoryStream(payload, false)) {
                    using (var writer = new BinaryWriter(pipe, Encoding.UTF8, true)) {
                        var buffer = new byte[PrewarmWire.Chunk];
                        int count;
                        do {
                            count = source.Read(buffer, 0, buffer.Length);
                            writer.Write(count);
                            if (count > 0) {
                                writer.Write(buffer, 0, count);
                            }
                        } while (count > 0);
                    }
                }
            } catch (Exception) {
                // Closing input early is legal. This thread never owns the task or the receipt.
            }
        }

        private static void Receive(PipeStream pipe, bool capture, Receipt receipt) {
            using (var reader = new BinaryReader(pipe, Encoding.UTF8, true)) {
                using (Stream output = capture ? new MemoryStream() : Console.OpenStandardOutput()) {
                    using (Stream error = capture ? new MemoryStream() : Console.OpenStandardError()) {
                        ReceiveFrames(reader, output, error, capture, receipt);
                    }
                }
            }
        }

        private static void ReceiveFrames(BinaryReader reader, Stream output, Stream error, bool capture, Receipt receipt) {
            while (true) {
                int kind = reader.ReadByte();
                if (kind == PrewarmWire.Complete) {
                    bool drained = DesktopCompletion.Read(reader, receipt);
                    if (capture && drained) {
                        receipt.CaptureStreams(((MemoryStream)output).ToArray(), ((MemoryStream)error).ToArray());
                    }

                    return;
                }

                if (kind != PrewarmWire.Output && kind != PrewarmWire.Error) {
                    throw new InvalidDataException("Unknown Pushpin stream.");
                }

                var data = PrewarmWire.ReadBytes(reader, reader.ReadInt32());
                var sink = kind == PrewarmWire.Output ? output : error;
                sink.Write(data, 0, data.Length);
                sink.Flush();
            }
        }
    }
}
#endif
