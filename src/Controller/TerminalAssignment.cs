using System.IO;
using System.IO.Pipes;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class TerminalAssignment : DesktopAssignment {
        private TerminalLaunch launch;
        protected override int DispatchMs => TerminalLaunch.OfferMs;
        protected override int RefillDelay => launch.RefillDelay;

        internal TerminalAssignment(DesktopPool owner, PreparedProcess worker, NamedPipeServerStream pipe)
                : base(owner, worker, pipe) {
        }

        protected override string Admit() {
            launch = TerminalLaunch.Read(Pipe);
            Record.Identify(launch);
            return launch.Mismatch(Worker.Profile);
        }

        protected override void Stage() {
            Progress.Enter(DispatchStep.Attach);
            Record.Attached(Worker.StageTerminal(launch));
            launch.Dispose();
        }

        protected override int Deliver() {
            int code = Worker.WaitForShell();
            using var writer = new BinaryWriter(Pipe, Encoding.UTF8, true);
            writer.Write(PrewarmWire.Complete);
            writer.Write(Record.WorkerId);
            writer.Write(code);
            return code;
        }

        protected override void ReleaseInput() {
            launch?.Dispose();
        }
    }
}
