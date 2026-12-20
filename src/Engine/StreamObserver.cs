using System;
using System.Collections;
using System.Collections.Generic;
using System.Reflection;

namespace PwshPushpin.Batch {
    // DataAdded runs on the producer thread. Keep callbacks independent of the parent runspace.
    public sealed class StreamObserver : IDisposable {
        public sealed class Entry {
            public int Sequence {
                get; internal set;
            }

            public string Stream {
                get; internal set;
            }

            public int Index {
                get; internal set;
            }
        }

        private readonly IList source;
        private readonly List<object> records, events;
        private readonly string stream;
        private readonly EventInfo added;
        private readonly Delegate handler;
        private readonly PropertyInfo index;

        public StreamObserver(IList source, string stream, List<object> records, List<object> events) {
            this.source = source;
            this.stream = stream;
            this.records = records;
            this.events = events;

            // Bind the public event for the running engine (5.1 or 7.x).
            added = source.GetType().GetEvent("DataAdded");
            index = added.EventHandlerType.GetGenericArguments()[0].GetProperty("Index");
            handler = Delegate.CreateDelegate(added.EventHandlerType, this, GetType().GetMethod("Receive"));
            added.AddEventHandler(source, handler);
        }

        public void Receive(object sender, EventArgs args) {
            int i = (int)index.GetValue(args, null);
            var value = source[i];

            lock (events) {
                events.Add(new Entry { Sequence = events.Count, Stream = stream, Index = records.Count });

                records.Add(value);
            }
        }

        public void Dispose() {
            added.RemoveEventHandler(source, handler);
        }
    }
}
