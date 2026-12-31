#if DESKTOP_CONTROLLER || LOCAL_ENGINE
using System;
using System.Diagnostics;
using System.IO;
using System.Text;

namespace PwshPushpin {
    internal sealed class TerminalReceipt {
        internal long ApplyUs, ConsoleUs;
        internal int Changes, Removals, Methods;

#if LOCAL_ENGINE
        internal TerminalReceipt(long start, long applied, long attached, int changes, int removals, int methods) {
            ApplyUs = Microseconds(start, applied);
            ConsoleUs = Microseconds(applied, attached);
            Changes = changes;
            Removals = removals;
            Methods = methods;
        }

        private static long Microseconds(long from, long to) {
            return (to - from) * 1000000L / Stopwatch.Frequency;
        }

        internal byte[] Encode() {
            using (var data = new MemoryStream()) {
                using (var writer = new BinaryWriter(data, Encoding.UTF8)) {
                    writer.Write(StandbyAssignment.Bound);
                    writer.Write(ApplyUs);
                    writer.Write(ConsoleUs);
                    writer.Write(Changes);
                    writer.Write(Removals);
                    writer.Write(Methods);
                    writer.Flush();
                    return data.ToArray();
                }
            }
        }
#else
        internal TerminalReceipt(Stream channel) {
            using (var reader = new BinaryReader(channel, Encoding.UTF8, true)) {
                if (reader.ReadByte() != StandbyAssignment.Bound) {
                    throw new IOException("Terminal binding failed.");
                }

                ApplyUs = reader.ReadInt64();
                ConsoleUs = reader.ReadInt64();
                Changes = reader.ReadInt32();
                Removals = reader.ReadInt32();
                Methods = reader.ReadInt32();
            }
        }
#endif
    }
}
#endif
