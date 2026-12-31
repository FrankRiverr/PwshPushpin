using System;
using System.Diagnostics;

namespace PwshPushpin.Runtime {
    internal sealed class TerminalTimeline {
        private readonly long entered;
        private long configured, prepared, located, connected, localVerified, peerVerified, sent, ready, committed;

        internal TerminalTimeline(long entered) {
            this.entered = entered;
            configured = Stopwatch.GetTimestamp();
        }

        internal void Prepared() => prepared = Stopwatch.GetTimestamp();
        internal void Located() => located = Stopwatch.GetTimestamp();
        internal void Connected() => connected = Stopwatch.GetTimestamp();
        internal void LocalVerified() => localVerified = Stopwatch.GetTimestamp();
        internal void PeerVerified() => peerVerified = Stopwatch.GetTimestamp();
        internal void Sent() => sent = Stopwatch.GetTimestamp();
        internal void Ready() => ready = Stopwatch.GetTimestamp();
        internal void Committed() => committed = Stopwatch.GetTimestamp();

        private static long Elapsed(long start, long end) {
            return (long)Stopwatch.GetElapsedTime(start, end).TotalMicroseconds;
        }

        internal void Report(bool hit, int pid, long environmentUs, int code) {
            Console.WriteLine("PushpinTerminal hit={0} pid={1} environmentUs={2} code={3}", hit ? 1 : 0, pid, environmentUs, code);
            if (!hit) {
                return;
            }

            Console.WriteLine("PushpinTiming entry={0} commit={1} optionsUs={2} prepareUs={3}", entered, committed,
                Elapsed(entered, configured), Elapsed(configured, prepared));
            Console.WriteLine("PushpinTiming locateUs={0} connectUs={1} selfUs={2} peerUs={3}",
                Elapsed(prepared, located), Elapsed(located, connected), Elapsed(connected, localVerified), Elapsed(localVerified, peerVerified));
            Console.WriteLine("PushpinTiming sendUs={0} replyUs={1} commitUs={2}",
                Elapsed(peerVerified, sent), Elapsed(sent, ready), Elapsed(ready, committed));
        }
    }
}
