namespace PwshPushpin.Runtime {
    // The pool may retain the latest result. Never keep the process, request or pipe here.
    internal sealed class DispatchRecord {
        private volatile string outcome;

        internal DispatchRecord(int workerId, bool terminal) {
            WorkerId = workerId;
            Terminal = terminal;
        }

        internal int WorkerId { get; }
        internal bool Terminal { get; }
        internal DispatchProgress Progress { get; } = new();
        internal string Outcome => outcome;
        internal int Parent { get; private set; }
        internal int Client { get; private set; }
        internal string Origin { get; private set; }
        internal string Kind { get; private set; }
        internal string Handles { get; private set; }
        internal string TaskId { get; private set; }
        internal long SourceUs { get; private set; }
        internal long StageUs { get; private set; }
        internal TerminalReceipt Receipt { get; private set; }

        internal void Identify(DesktopRequest request) {
            Client = request.Client;
            Parent = request.Parent;
            Origin = request.ParentName;
            Kind = request.Kind;
            TaskId = request.Plan.Package.TaskId;
            Handles = string.Concat(request.Input, request.Output, request.Error);
        }

        internal void Identify(TerminalLaunch terminal) {
            Client = terminal.Client;
            SourceUs = terminal.SourceUs;
            Kind = "Terminal";
            Origin = "terminal";
            Handles = string.Concat(ConsoleTarget.Device, ConsoleTarget.Device, ConsoleTarget.Device);
        }

        internal void Staged(long elapsed) => StageUs = elapsed;
        internal void Attached(TerminalReceipt receipt) => Receipt = receipt;

        internal void Complete(int exitCode) {
            outcome = exitCode.ToString(System.Globalization.CultureInfo.InvariantCulture);
        }

        internal void Interrupt() {
            outcome = "Interrupted";
        }
    }
}
