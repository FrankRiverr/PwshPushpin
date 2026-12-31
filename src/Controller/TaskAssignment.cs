using System.IO.Pipes;

namespace PwshPushpin.Runtime {
    internal sealed class TaskAssignment : DesktopAssignment {
        private DesktopRequest request;
        protected override int DispatchMs => PrewarmWire.DispatchMs;

        internal TaskAssignment(DesktopPool owner, PreparedProcess worker, NamedPipeServerStream pipe)
                : base(owner, worker, pipe) {
        }

        protected override string Admit() {
            request = DesktopRequest.Read(Pipe, Worker.Profile);
            if (request == null) {
                return "Caller";
            }

            var issue = Worker.Profile.Mismatch(request.Plan);
            if (issue != null) {
                return issue;
            }

            Progress.Enter(DispatchStep.Verify);
            request.Plan.VerifyDependencies();
            Record.Identify(request);
            Pipe.WriteByte(PrewarmWire.Preparing);
            return null;
        }

        protected override void Stage() {
            Progress.Enter(DispatchStep.Materialize);
            Worker.Stage(request, Progress);
        }

        protected override int Deliver() {
            using var relay = new PrewarmRelay(Worker, Pipe);
            return relay.Execute(request.Plan, request.ForwardInput);
        }
    }
}
