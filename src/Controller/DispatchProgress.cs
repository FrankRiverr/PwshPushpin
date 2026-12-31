using System;
using System.Diagnostics;
using System.Globalization;

namespace PwshPushpin.Runtime {
    internal enum DispatchStep {
        Identify, Verify, Materialize, Bind, Read, Unprotect, Parse, Restore, Attach, Offer, Commit, Deliver
    }

    internal sealed record DispatchFailure(DispatchStep Step, string Reason, long StepUs, long TotalUs);

    // Status must never keep a failed client's snapshot, exception text or file paths.
    internal sealed class DispatchProgress {
        private readonly long started = Stopwatch.GetTimestamp();
        private long since;
        private DispatchStep step;

        internal long BindUs { get; private set; }
        internal long ReadUs { get; private set; }
        internal long UnprotectUs { get; private set; }
        internal long ParseUs { get; private set; }
        internal long DecodeUs => ReadUs + UnprotectUs + ParseUs;
        internal long RestoreUs { get; private set; }

        internal DispatchProgress() {
            since = started;
            step = DispatchStep.Identify;
        }

        internal void Enter(DispatchStep next) {
            long now = Stopwatch.GetTimestamp();
            long elapsedUs = (long)Stopwatch.GetElapsedTime(since, now).TotalMicroseconds;
            switch (step) {
                case DispatchStep.Bind: BindUs = elapsedUs; break;
                case DispatchStep.Read: ReadUs = elapsedUs; break;
                case DispatchStep.Unprotect: UnprotectUs = elapsedUs; break;
                case DispatchStep.Parse: ParseUs = elapsedUs; break;
                case DispatchStep.Restore: RestoreUs = elapsedUs; break;
            }

            step = next;
            since = now;
        }

        internal DispatchFailure Describe(Exception error) {
            long now = Stopwatch.GetTimestamp();
            string reason = error == null ? "Rejected" :
                error.GetType().Name + "/" + error.HResult.ToString("X8", CultureInfo.InvariantCulture);
            long stepUs = (long)Stopwatch.GetElapsedTime(since, now).TotalMicroseconds;
            long totalUs = (long)Stopwatch.GetElapsedTime(started, now).TotalMicroseconds;
            return new DispatchFailure(step, reason, stepUs, totalUs);
        }
    }
}
