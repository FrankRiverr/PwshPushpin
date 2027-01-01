using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class TerminalClient {
        private readonly TerminalOptions options;
        private readonly TerminalTimeline timeline;

        internal TerminalClient(TerminalOptions options, long entered) {
            this.options = options;
            if (options.Metrics) {
                timeline = new TerminalTimeline(entered);
            }
        }

        internal int Run() {
            if (Console.IsInputRedirected || Console.IsOutputRedirected || Console.IsErrorRedirected) {
                throw new InvalidOperationException("An interactive console with three console handles is required.");
            }

            var timer = Stopwatch.StartNew();
            var env = TerminalEnvironment.Load(options.Fresh);
            var environmentUs = (long)timer.Elapsed.TotalMicroseconds;
            var data = new TerminalPayload {
                Engine = options.CorePath, DirectoryName = Environment.CurrentDirectory,
                LoadProfile = options.Profile, PresetId = options.Preset?.Id, Values = env
            };

            Console.CancelKeyPress += KeepClient;
            timeline?.Prepared();
            int pid = 0;
            try {
                int? code = options.Cold || !DesktopIdentity.Current.Available ? null : TryHandoff(data, environmentUs, out pid);
                bool hit = code.HasValue;
                if (!hit) {
                    code = Cold(data, options.Preset, out pid);
                }

                timeline?.Report(hit, pid, environmentUs, code.Value);

                return code.Value;
            } finally {
                Console.CancelKeyPress -= KeepClient;
            }
        }

        private static void KeepClient(object sender, ConsoleCancelEventArgs e) {
            e.Cancel = true;
        }

        private static int Cold(TerminalPayload data, TerminalPreset preset, out int pid) {
            using var files = preset == null ? null : new SessionDirectory();
            var info = new ProcessStartInfo(data.Engine, data.LoadProfile ? "-NoLogo" : "-NoLogo -NoProfile") {
                WorkingDirectory = data.DirectoryName,
                UseShellExecute = false
            };

            if (files != null) {
                files.PrepareStandby(true);
                info.Arguments = "-NoLogo -NoProfile -NoExit -File \"" + Path.Combine(files.Root, "Wait.ps1") +
                    "\" -PushpinCold" + preset.WorkerArguments;
            }

            info.Environment.Clear();
            foreach (var item in data.Values) {
                info.Environment[item.Key] = item.Value;
            }

            using (var child = Process.Start(info)) {
                pid = child.Id;
                child.WaitForExit();
                return child.ExitCode;
            }
        }

        private int? TryHandoff(TerminalPayload data, long environmentUs, out int pid) {
            bool committed = false;
            pid = 0;
            try {
                string endpoint = PrewarmGroup.Endpoint(data.Engine, options.Group, true);
                timeline?.Located();
                using (var pipe = new NamedPipeClientStream(".", endpoint, PipeDirection.InOut,
                        PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly, TokenImpersonationLevel.Identification)) {
                    try {
                        pipe.Connect(15);
                    } catch (TimeoutException) {
                        if (DesktopIdentity.Current.Elevated) {
                            DesktopActivation.Request(ControlProtocol.Digest);
                        }

                        return null;
                    }
                    timeline?.Connected();
                    using (var deadline = PrewarmWire.Deadline(pipe, TerminalLaunch.ClientMs)) {
                        var peer = ControlProtocol.Peer;
                        timeline?.LocalVerified();
                        if (!peer.IsServer(pipe, out int controller)) {
                            return null;
                        }

                        timeline?.PeerVerified();
                        var body = data.Encode();
                        try {
                            if (body.Length > TerminalPayload.MaxLength) {
                                return null;
                            }

                            pipe.Write(BitConverter.GetBytes(body.Length));
                            pipe.Write(BitConverter.GetBytes(environmentUs));
                            pipe.Write(BitConverter.GetBytes(options.RefillDelay));
                            pipe.Write(body);
                            timeline?.Sent();
                        } finally {
                            Array.Clear(body);
                        }

                        if (pipe.ReadByte() != PrewarmWire.Ready || PrewarmWire.Peer(pipe, false) != controller) {
                            return null;
                        }
                    }

                    timeline?.Ready();
                    committed = true;
                    pipe.WriteByte(PrewarmWire.Commit);
                    timeline?.Committed();

                    using var reader = new BinaryReader(pipe, Encoding.UTF8, true);
                    if (reader.ReadByte() != PrewarmWire.Complete) {
                        throw new InvalidDataException("Missing shell completion.");
                    }

                    pid = reader.ReadInt32();
                    return reader.ReadInt32();
                }
            } catch (Exception ex) {
                if (!committed) {
                    return null;
                }

                throw new IOException("Terminal handoff was committed. No second shell was started. " + ex.Message, ex);
            }
        }
    }
}
