using System;
using System.Diagnostics;

namespace PwshPushpin.Runtime {
    internal enum PoolState {
        Starting, Ready, Leased, Refilling, Failed, Stopped
    }

    internal sealed class PoolActivity {
        private long lastActivity = Stopwatch.GetTimestamp();
        internal bool Initialized { get; private set; }
        internal bool StartupFailed { get; private set; }
        internal int Preparing { get; private set; }
        internal int Leased { get; private set; }
        internal int Active { get; private set; }
        internal int Retiring { get; private set; }
        internal long Starts { get; private set; }
        internal long Hits { get; private set; }
        internal long TerminalHits { get; private set; }
        internal long Lost { get; private set; }
        internal long Busy { get; private set; }
        internal long Failures { get; private set; }
        internal string Miss { get; private set; }
        internal DispatchFailure Failure { get; private set; }
        internal DispatchRecord Last { get; private set; }

        internal bool Drained => Preparing == 0 && Active == 0 && Leased == 0 && Retiring == 0;

        internal bool IdleFor(long now, int seconds) {
            return Drained && Stopwatch.GetElapsedTime(lastActivity, now).TotalSeconds >= seconds;
        }

        internal PoolState State(bool stopping, int ready) {
            if (stopping) {
                return PoolState.Stopped;
            }

            if (ready > 0) {
                return PoolState.Ready;
            }

            if (Leased > 0) {
                return PoolState.Leased;
            }

            if (StartupFailed) {
                return PoolState.Failed;
            }

            return Initialized ? PoolState.Refilling : PoolState.Starting;
        }

        internal void BeginPreparation() {
            Preparing++;
            Starts++;
        }

        internal void EndPreparation() {
            Preparing--;
        }

        internal void Published() {
            Initialized = true;
            lastActivity = Stopwatch.GetTimestamp();
        }

        internal void PreparationFailed() {
            Failures++;
            Miss = "Prepare";
            if (!Initialized) {
                StartupFailed = true;
                lastActivity = Stopwatch.GetTimestamp();
            }
        }

        internal void Reject() => Busy++;
        internal void LostWorker() => Lost++;
        internal void BeginRetirement() => Retiring++;
        internal void EndRetirement() => Retiring--;
        internal void Lease() => Leased++;

        internal void Commit(DispatchRecord record) {
            Last = record;
            Leased--;
            Active++;
            Hits++;
            if (record.Terminal) {
                TerminalHits++;
            }

            lastActivity = Stopwatch.GetTimestamp();
        }

        internal void Close(AssignmentState state, string issue, DispatchFailure failure) {
            if (issue != null) {
                Miss = issue;
                Failure = failure;
            }

            if (state == AssignmentState.Committed) {
                Active--;
                lastActivity = Stopwatch.GetTimestamp();
            } else {
                Leased--;
            }
        }

        internal void CleanupFailed() {
            Failures++;
            Miss = "Cleanup";
        }
    }
}
