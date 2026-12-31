using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Threading.Tasks;

namespace PwshPushpin.Runtime {
    internal sealed class PreparedProcess : IDisposable {
        private const int StartupTimeoutMs = 12000;
        private const int ProbeIntervalMs = 25;
        private const int DrainTimeoutMs = 1000;
        private const int StopTimeoutMs = 3000;
        private const int KillTimeoutMs = 2000;

        private readonly NamedPipeServerStream gate;
        private readonly Task earlyOutput;
        private readonly Task earlyError;
        private bool released;
        private bool disposed;

        internal WorkerProfile Profile { get; }
        internal SessionDirectory Session { get; }
        internal Process Child { get; }

        internal PreparedProcess(WorkerProfile profile) {
            Profile = profile;
            Session = new SessionDirectory(profile.Temp);

            try {
                bool hasPreset = profile.Spec.Preset != null;
                Session.PrepareStandby(hasPreset);
                gate = new NamedPipeServerStream("Pushpin.Wait." + Path.GetFileName(Session.Root),
                    PipeDirection.InOut, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PrewarmWire.Private);
                Child = WindowsConsole.Start(profile.StartInfo(Session.Root), "Hidden");
                if (hasPreset) {
                    earlyOutput = Child.StandardOutput.BaseStream.CopyToAsync(Stream.Null);
                    earlyError = Child.StandardError.BaseStream.CopyToAsync(Stream.Null);
                }

                AwaitReadiness();
            } catch {
                Dispose();
                throw;
            }
        }

        private void AwaitReadiness() {
            using var deadline = PrewarmWire.Deadline(gate, StartupTimeoutMs);
            var connected = gate.WaitForConnectionAsync();
            while (!connected.Wait(ProbeIntervalMs)) {
                if (!Child.HasExited) {
                    continue;
                }

                if (earlyError != null) {
                    throw new IOException("The terminal preset failed. Use terminal --cold --preset to see the error.");
                }

                throw new IOException("The worker exited before readiness. " + Child.StandardError.ReadToEnd());
            }

            if (PrewarmWire.Peer(gate, true) != Child.Id) {
                throw new IOException("Unexpected prewarm worker.");
            }

            StandbyLease.Create(Session.Root, Child);
            gate.WriteByte(StandbyAssignment.Reserved);
            Expect(StandbyAssignment.Ready);
        }

        internal void Stage(DesktopRequest desktop, DispatchProgress progress) {
            var plan = desktop.Plan;
            if (Profile.Spec.Terminal || Child.HasExited || !Directory.Exists(plan.Package.Data.DirectoryName) ||
                    !PrewarmWire.UserContext()) {
                throw new InvalidOperationException("The prepared worker is no longer eligible.");
            }

            Session.PrepareScripts(plan);
            var target = desktop.ConsoleBinding();
            byte flags = (byte)((plan.Mode == "Hidden" ? 1 : 0) | (plan.Batch ? 2 : 0) |
                (plan.Batch && plan.Package.Data.Compact ? 4 : 0) | (plan.TextInput ? 8 : 0));
            var snapshot = plan.Package.SessionBlob;
            var request = StandbyAssignment.ForTask(plan.Package.TaskId, plan.Package.SessionKey, flags, target, snapshot.Length);

            progress.Enter(DispatchStep.Bind);
            using (var timeout = PrewarmWire.Deadline(gate, PrewarmWire.TaskBindingMs)) {
                gate.Write(request, 0, request.Length);
                Expect(StandbyAssignment.Decoding);
                progress.Enter(DispatchStep.Read);
                gate.Write(snapshot, 0, snapshot.Length);
                Expect(StandbyAssignment.Unprotecting);
                progress.Enter(DispatchStep.Unprotect);
                Expect(StandbyAssignment.Parsing);
                progress.Enter(DispatchStep.Parse);
                Expect(StandbyAssignment.Restoring);
                progress.Enter(DispatchStep.Restore);
                Expect(StandbyAssignment.Bound);
            }
        }

        private void Expect(byte step) {
            int response = gate.ReadByte();
            if (response < 0) {
                throw new EndOfStreamException("The standby closed during task preparation.");
            }

            if (response != step) {
                throw new InvalidDataException("Unexpected standby response.");
            }
        }

        internal TerminalReceipt StageTerminal(TerminalLaunch launch) {
            if (!Profile.Spec.Terminal || Child.HasExited || !PrewarmWire.UserContext()) {
                throw new IOException("Terminal worker is unavailable.");
            }

            var request = StandbyAssignment.ForTerminal(launch.Client, launch.Body.Length);
            using var timeout = PrewarmWire.Deadline(gate, TerminalLaunch.AttachMs);
            gate.Write(request);
            gate.Write(launch.Body);
            return new TerminalReceipt(gate);
        }

        internal void Commit() {
            released = true;
            gate.WriteByte(PrewarmWire.Commit);
            gate.Dispose();
        }

        internal int WaitForShell() {
            Child.StandardInput.Close();
            var output = earlyOutput ?? Child.StandardOutput.BaseStream.CopyToAsync(Stream.Null);
            var error = earlyError ?? Child.StandardError.BaseStream.CopyToAsync(Stream.Null);
            Child.WaitForExit();
            output.Wait(DrainTimeoutMs);
            error.Wait(DrainTimeoutMs);
            return Child.ExitCode;
        }

        private void StopStandby() {
            if (released || Child.WaitForExit(StopTimeoutMs)) {
                return;
            }

            try {
                Child.Kill();
                Child.WaitForExit(KillTimeoutMs);
            } catch (InvalidOperationException) {
                // The standby exited while the termination request was in flight.
            }
        }

        public void Dispose() {
            if (disposed) {
                return;
            }

            disposed = true;
            bool finished = Child == null;
            try {
                gate?.Dispose();
                if (Child != null) {
                    StopStandby();
                    finished = Child.HasExited;
                    if (Child.StartInfo.RedirectStandardInput) {
                        Child.StandardInput.BaseStream.Dispose();
                    }

                    Child.StandardOutput.Dispose();
                    Child.StandardError.Dispose();
                }
            } finally {
                Child?.Dispose();
                if (finished) {
                    StandbyLease.Remove(Session.Root);
                    Session.Dispose();
                }
            }
        }
    }
}
