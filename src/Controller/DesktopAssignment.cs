using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;

namespace PwshPushpin.Runtime {
    internal enum AssignmentState {
        Available, Staging, Committed
    }

    internal abstract class DesktopAssignment {
        private readonly DesktopPool owner;
        private AssignmentState state;

        protected PreparedProcess Worker { get; }
        protected NamedPipeServerStream Pipe { get; }
        protected DispatchRecord Record { get; }
        protected DispatchProgress Progress => Record.Progress;
        protected abstract int DispatchMs { get; }
        protected virtual int RefillDelay => 0;

        protected DesktopAssignment(DesktopPool owner, PreparedProcess worker, NamedPipeServerStream pipe) {
            this.owner = owner;
            Worker = worker;
            Pipe = pipe;
            Record = new DispatchRecord(worker.Child.Id, worker.Profile.Spec.Terminal);
        }

        internal static DesktopAssignment Create(DesktopPool owner, PreparedProcess worker, NamedPipeServerStream pipe) {
            return worker.Profile.Spec.Terminal
                ? new TerminalAssignment(owner, worker, pipe)
                : new TaskAssignment(owner, worker, pipe);
        }

        protected abstract string Admit();
        protected abstract void Stage();
        protected abstract int Deliver();

        protected virtual void ReleaseInput() {
        }

        internal void Execute() {
            using var connection = Pipe;
            string issue = null;
            DispatchFailure failure = null;
            try {
                using (PrewarmWire.Deadline(Pipe, PrewarmWire.AdmissionMs)) {
                    issue = Admit();
                    if (issue != null) {
                        failure = Progress.Describe(null);
                        return;
                    }
                }

                Offer();
                Commit();
                Progress.Enter(DispatchStep.Deliver);
                Record.Complete(Deliver());
            } catch (Exception error) {
                failure = Progress.Describe(error);
                issue = state switch {
                    AssignmentState.Available => "Handshake",
                    AssignmentState.Staging => "Stage",
                    _ => "Delivery"
                };

                if (state == AssignmentState.Committed) {
                    Record.Interrupt();
                }
            } finally {
                ReleaseInput();
                owner.Closed(Worker, state, issue, failure);
                if (state == AssignmentState.Available) {
                    Reject();
                }
            }
        }

        private void Offer() {
            using var timeout = PrewarmWire.Deadline(Pipe, DispatchMs);
            state = AssignmentState.Staging;
            long start = Stopwatch.GetTimestamp();
            Stage();
            Record.Staged((long)Stopwatch.GetElapsedTime(start).TotalMicroseconds);

            Progress.Enter(DispatchStep.Offer);
            Pipe.WriteByte(PrewarmWire.Ready);
            if (Pipe.ReadByte() != PrewarmWire.Commit) {
                throw new IOException("Client left before commit.");
            }
        }

        private void Commit() {
            Progress.Enter(DispatchStep.Commit);
            Worker.Commit();
            state = AssignmentState.Committed;
            owner.Committed(Record, RefillDelay);
        }

        private void Reject() {
            try {
                Pipe.WriteByte(0);
            } catch (Exception ex) when (ex is IOException or InvalidOperationException) {
                // The client may have abandoned an incomplete request.
            }
        }
    }
}
