using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Management.Automation;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using PwshPushpin.Batch;

namespace PwshPushpin.LocalEngine {
    public sealed partial class Engine {
        private static readonly string[] Channels = { "Output", "Errors", "Warnings", "Verbose", "Debug", "Information", "Progress", "Events" };

        public static void BeginCapture(IDictionary state, SessionState session) {
            state["StartDirectory"] = session.Path.CurrentLocation.Path;
            state["StartEnvironment"] = new Hashtable(Environment.GetEnvironmentVariables(), StringComparer.OrdinalIgnoreCase);
        }

        public static void EndCapture(IDictionary state, SessionState session) {
            state["EndDirectory"] = session.Path.CurrentLocation.Path;
            var before = Base(state["StartEnvironment"]) as IDictionary;
            if (before == null) {
                return;
            }

            var after = new Hashtable(Environment.GetEnvironmentVariables(), StringComparer.OrdinalIgnoreCase);
            var keys = new SortedSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (string k in before.Keys) {
                keys.Add(k);
            }

            foreach (string k in after.Keys) {
                keys.Add(k);
            }

            var changes = new List<object>();
            foreach (string k in keys) {
                string kind = !before.Contains(k) ? "Added" : !after.Contains(k) ? "Removed" :
                    !String.Equals((string)before[k], (string)after[k], StringComparison.Ordinal) ? "Changed" : null;
                if (kind == null) {
                    continue;
                }

                var row = new PSObject();
                row.Properties.Add(new PSNoteProperty("Name", k));
                row.Properties.Add(new PSNoteProperty("Kind", kind));
                row.Properties.Add(new PSNoteProperty("Before", before[k]));
                row.Properties.Add(new PSNoteProperty("After", after[k]));

                changes.Add(row);
            }

            state["Changes"] = changes.ToArray();
            state.Remove("StartEnvironment");
        }

        public static IDictionary RunBatch(string root, string id, string key, PSObject profile, bool text, bool load, bool compact) {
            var state = new Hashtable(StringComparer.OrdinalIgnoreCase) {
                { "Root", root },
                { "Id", id },
                { "SessionKey", key },
                { "Capture", true },
                { "Echo", false },
                { "Retain", false },
                { "Started", false },
                { "Complete", false },
                { "Code", 1 },
                { "Native", null },
                { "Shadow", new Hashtable() },
                { "TextInput", text },
                { "BatchProfile", load },
                { "Compact", compact },
                { "Changes", new object[0] }
            };

            foreach (string channel in Channels) {
                state[channel] = new List<object>();
            }

            try {
                InvokeBatch(state, profile);
            } catch (Exception problem) {
                state["Complete"] = false;
                state["Code"] = 1;

                var ex = problem as IContainsErrorRecord;
                ((List<object>)state["Errors"]).Add(ex != null ? ex.ErrorRecord :
                    new ErrorRecord(problem, "PushpinBatch", ErrorCategory.NotSpecified, null));
            }

            bool fileView = false;
            foreach (object item in (List<object>)state["Output"]) {
                if (Base(item) is FileInfo) {
                    fileView = true;
                    break;
                }
            }

            state["FileView"] = fileView;
            return state;
        }

        public static int CompleteBatch(IDictionary state) {
            var report = new PSObject();
            report.TypeNames.Insert(0, "PwshPushpin.Result");

            var fields = report.Properties;
            fields.Add(new PSNoteProperty("Protocol", 1));
            fields.Add(new PSNoteProperty("Complete", True(state["Complete"])));
            fields.Add(new PSNoteProperty("Started", True(state["Started"])));

            using (var self = System.Diagnostics.Process.GetCurrentProcess()) {
                fields.Add(new PSNoteProperty("ProcessId", self.Id));
                fields.Add(new PSNoteProperty("Engine", self.MainModule.FileName));
            }

            fields.Add(new PSNoteProperty("InitialWorkingDirectory", state["StartDirectory"]));
            fields.Add(new PSNoteProperty("WorkingDirectory", state["EndDirectory"]));
            fields.Add(new PSNoteProperty("LastNativeExitCode", Base(state["Native"])));
            fields.Add(new PSNoteProperty("HadErrors", ((List<object>)state["Errors"]).Count != 0));

            foreach (string channel in Channels) {
                fields.Add(new PSNoteProperty(channel, ((List<object>)state[channel]).ToArray()));
            }

            fields.Add(new PSNoteProperty("EnvironmentChanges", state["Changes"]));
            fields.Add(new PSNoteProperty("Interactive", false));

            WriteReceipt(state, PSSerializer.Serialize(report, 1));
            return Convert.ToInt32(Base(state["Code"]), CultureInfo.InvariantCulture);
        }

        // PROFILE is a string with additional path properties. Binding to object
        // unwraps it to the string and drops the paths needed by -LoadProfile.
        public static void InvokeBatch(IDictionary state, PSObject profile) {
            using (var ps = PowerShell.Create()) {
                using (var output = new PSDataCollection<PSObject>()) {
                    ps.Runspace.SessionStateProxy.SetVariable("__pushpinRuntime", state);
                    ps.Runspace.SessionStateProxy.SetVariable("PROFILE", profile);
                    var observers = new List<StreamObserver>();

                    try {
                        Observe(observers, output, "Output", state);
                        Observe(observers, ps.Streams.Error, "Errors", state);
                        Observe(observers, ps.Streams.Warning, "Warnings", state);
                        Observe(observers, ps.Streams.Verbose, "Verbose", state);
                        Observe(observers, ps.Streams.Debug, "Debug", state);
                        Observe(observers, ps.Streams.Information, "Information", state);
                        Observe(observers, ps.Streams.Progress, "Progress", state);

                        ps.AddCommand(Path.Combine(Text(state["Root"]), "Execute.ps1"));
                        ps.Invoke<PSObject, PSObject>(null, output, null);
                    } finally {
                        foreach (var observer in observers) {
                            observer.Dispose();
                        }
                    }
                }
            }
        }

        private static void Observe(List<StreamObserver> observers, IList items, string name, IDictionary state) {
            observers.Add(new StreamObserver(items, name, (List<object>)Base(state[name]), (List<object>)Base(state["Events"])));
        }
    }
}
