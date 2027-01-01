using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PwshPushpin.Runtime {
    internal readonly record struct PoolReadiness(bool Starting, bool Failed);

    internal sealed class PoolStatus {
        private readonly string header;
        private readonly string[] columns;
        private readonly string[][] rows;

        private PoolStatus(string response, DesktopLevel level) {
            var lines = response.Split('\n');
            if (lines.Length < 2) {
                throw new InvalidOperationException("The controller returned no pool status.");
            }

            header = lines[0].TrimEnd('\r');
            columns = header.Split(',');
            if (columns.Any(string.IsNullOrWhiteSpace) || columns.Distinct(StringComparer.OrdinalIgnoreCase).Count() != columns.Length) {
                throw new InvalidOperationException("Unexpected pool status header.");
            }

            string expected = level.ToString();
            int scope = Column(PoolReport.ScopeColumn);
            rows = new string[lines.Length - 1][];
            for (int i = 1; i < lines.Length; i++) {
                var fields = lines[i].TrimEnd('\r').Split(',');
                if (fields.Length != columns.Length || fields[scope] != expected) {
                    throw new InvalidOperationException("Unexpected desktop pool status.");
                }

                rows[i - 1] = fields;
            }
        }

        private int Column(string name) {
            int index = Array.IndexOf(columns, name);
            if (index == -1) {
                throw new InvalidOperationException("Missing pool status column " + name + ".");
            }

            return index;
        }

        internal static string Combine(string current, string standard) {
            if (standard == null) {
                return current;
            }

            var linked = new PoolStatus(standard, DesktopLevel.Standard);
            if (current == null) {
                return standard;
            }

            if (new PoolStatus(current, DesktopLevel.Elevated).header != linked.header) {
                throw new InvalidOperationException("Mismatched controller report headers.");
            }

            return current + Environment.NewLine + standard.Substring(standard.IndexOf('\n') + 1);
        }

        internal static PoolReadiness CheckActive(string response, ServiceOptions expected) {
            var report = new PoolStatus(response, expected.Policy.Level);
            int spec = report.Column(PoolReport.SpecColumn);
            int idle = report.Column(PoolReport.IdleSecondsColumn);
            int state = report.Column(PoolReport.StateColumn);
            string timeout = expected.IdleSeconds.ToString(CultureInfo.InvariantCulture);
            var pending = new HashSet<string>(expected.Pools.Select(p => p.Identity), StringComparer.Ordinal);

            bool starting = false;
            bool failed = false;
            foreach (var values in report.rows) {
                if (!pending.Remove(values[spec]) || values[idle] != timeout) {
                    throw new InvalidOperationException("A different configuration is active. Stop it before reconfiguring.");
                }

                if (!Enum.IsDefined(typeof(PoolState), values[state])) {
                    throw new InvalidOperationException("Unexpected pool state.");
                }

                starting |= values[state] == nameof(PoolState.Starting);
                failed |= values[state] == nameof(PoolState.Failed);
            }

            if (pending.Count != 0) {
                throw new InvalidOperationException("The active groups differ from the selected configuration.");
            }

            return new PoolReadiness(starting, failed);
        }
    }
}
