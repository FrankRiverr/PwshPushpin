using System;
using System.Globalization;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class PoolReport {
        internal const string StateColumn = "State";
        internal const string SpecColumn = "Spec";
        internal const string IdleSecondsColumn = "IdleSeconds";
        internal const string ScopeColumn = "Scope";

        private readonly DesktopLevel level;
        private readonly StringBuilder header = new();
        private readonly StringBuilder rows = new();
        private bool firstRow = true;
        private int fields;

        internal PoolReport(DesktopLevel level) {
            this.level = level;
        }

        internal void Append(PoolSpec spec, StandbyQueue ready, PoolActivity activity,
                PoolState state, int deferred, int idle) {
            var last = activity.Last;
            var receipt = last?.Receipt;
            var progress = last?.Progress;
            var failure = activity.Failure;

            fields = 0;
            rows.AppendLine();
            Field("Engine", spec.Engine);
            Field("Controller", Environment.ProcessId);
            Field("Worker", ready.NextId);
            Field(StateColumn, state);
            Field("Active", activity.Active);
            Field("Starts", activity.Starts);
            Field("Hits", activity.Hits);

            Field("LastWorker", last?.WorkerId ?? 0);
            Field("Client", last?.Client ?? 0);
            Field("Parent", last?.Parent ?? 0);
            Field("Origin", last?.Origin);
            Field("Kind", last?.Kind);
            Field("Handles", last?.Handles);
            Field("Outcome", last?.Outcome);
            Field("Miss", activity.Miss);
            Field("TaskId", last?.TaskId);

            Field("Capacity", spec.Capacity);
            Field("ReadyCount", ready.Count);
            Field("Preparing", activity.Preparing);
            Field("Leased", activity.Leased);
            Field("ReadyPids", ready.ReadyIds());
            Field("TerminalHits", activity.TerminalHits);
            Field("Busy", activity.Busy);
            Field("Lost", activity.Lost);
            Field("Failures", activity.Failures);

            Field("SourceUs", last?.SourceUs);
            Field("StageUs", last?.StageUs);
            Field("ApplyUs", receipt?.ApplyUs);
            Field("ConsoleUs", receipt?.ConsoleUs);
            Field("Deferred", deferred);

            Field("TerminalWorker", spec.Terminal ? ready.NextId : 0);
            Field("TerminalReady", spec.Terminal ? ready.Count : 0);
            Field("LastEditor", last?.Terminal ?? false);
            Field("Changes", receipt?.Changes);
            Field("Removals", receipt?.Removals);
            Field("Methods", receipt?.Methods);
            Field("Preset", spec.Preset?.Id);
            Field("PrepareInput", spec.PrepareInput);
            Field("EditorSlots", spec.Terminal ? spec.Capacity : 0);

            Field("Source", spec.Fresh ? "Fresh" : "Inherited");
            Field("Group", spec.Group);
            Field("Purpose", spec.Terminal ? "Terminal" : "Task");
            Field(SpecColumn, spec.Identity);
            Field(IdleSecondsColumn, idle);

            Field("FailureStep", failure?.Step);
            Field("FailureReason", failure?.Reason);
            Field("FailureStepUs", failure?.StepUs);
            Field("FailureTotalUs", failure?.TotalUs);

            Field("BindUs", progress?.BindUs);
            Field("DecodeUs", progress?.DecodeUs);
            Field("RestoreUs", progress?.RestoreUs);
            Field("ReadUs", progress?.ReadUs);
            Field("UnprotectUs", progress?.UnprotectUs);
            Field("ParseUs", progress?.ParseUs);
            Field(ScopeColumn, level);
            firstRow = false;
        }

        private void Field(string name, object value) {
            bool first = fields++ == 0;
            if (firstRow) {
                if (!first) {
                    header.Append(',');
                }

                header.Append(name);
            }

            if (!first) {
                rows.Append(',');
            }

            // Diagnostic names may contain CSV separators. Preserve a single field without quoting.
            string text = Convert.ToString(value, CultureInfo.InvariantCulture) ?? "";
            rows.Append(text.Replace(',', '_').Replace('\r', '_').Replace('\n', '_').Replace('"', '_'));
        }

        public override string ToString() => header.ToString() + rows.ToString();
    }
}
