using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO.Pipes;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal sealed class DesktopPool : IDisposable {
        private const int ListenerLimit = 8;
        private const int InitialRetryMs = 250;
        private const int MaxRetryMs = 10000;

        private readonly object sync = new();
        private readonly StandbyQueue queue;
        private readonly PoolActivity activity = new();
        private readonly PreparationQueue scheduling;
        private readonly WorkerProfile profile;
        private readonly int parallelism;
        private readonly List<AdmissionPort> endpoints = new();
        private readonly HashSet<Timer> deferred = new();
        private Timer retry;
        private int retryDelay = InitialRetryMs;
        private bool stopping;

        internal DesktopPool(WorkerProfile profile, PreparationQueue scheduling) {
            this.profile = profile;
            this.scheduling = scheduling;
            var spec = profile.Spec;
            queue = new StandbyQueue(LostIdle);
            parallelism = Math.Min(spec.Capacity, scheduling.Parallelism);

            try {
                int listeners = Math.Min(spec.Capacity, ListenerLimit);
                for (int i = 0; i < listeners; i++) {
                    endpoints.Add(new AdmissionPort(profile.Key, Admit));
                }

                lock (sync) {
                    Fill();
                }
            } catch {
                Dispose();
                Drain();
                throw;
            }
        }

        internal bool IsIdle(long now, int seconds) {
            lock (sync) {
                return deferred.Count == 0 && activity.IdleFor(now, seconds);
            }
        }

        // Under sync, a lease occupies its slot until commit. Running jobs use no standby capacity.
        private int Reserved => queue.Count + activity.Preparing + activity.Leased + deferred.Count;

        private void Fill() {
            while (!stopping && retry == null && !activity.StartupFailed &&
                    activity.Preparing < parallelism && Reserved < profile.Spec.Capacity) {
                activity.BeginPreparation();
                scheduling.Schedule(Prepare);
            }
        }

        private void DeferRefill(int delay) {
            if (stopping || delay == 0) {
                return;
            }

            Timer hold = null;
            hold = new Timer(_ => {
                lock (sync) {
                    if (deferred.Remove(hold)) {
                        hold.Dispose();
                        Fill();
                    }
                }
            }, null, Timeout.Infinite, Timeout.Infinite);
            deferred.Add(hold);
            hold.Change(delay, Timeout.Infinite);
        }

        private void Retry(object _) {
            lock (sync) {
                retry?.Dispose();
                retry = null;
                Fill();
            }
        }

        private void Prepare() {
            PreparedProcess worker = null;
            Exception failure = null;
            try {
                lock (sync) {
                    if (stopping || activity.StartupFailed) {
                        return;
                    }
                }

                worker = new PreparedProcess(profile);
            } catch (Exception ex) {
                failure = ex;
            } finally {
                FinishPreparation(worker, failure);
            }
        }

        private void FinishPreparation(PreparedProcess worker, Exception failure) {
            lock (sync) {
                // A status reader must never see one worker as both preparing and ready.
                activity.EndPreparation();
                if (failure != null) {
                    PreparationFailed(failure);
                } else if (worker != null) {
                    PublishStandby(worker);
                }

                Reconcile();
            }
        }

        private void PublishStandby(PreparedProcess worker) {
            if (!stopping && !activity.StartupFailed) {
                try {
                    queue.Publish(worker);
                    activity.Published();
                    retryDelay = InitialRetryMs;
                    return;
                } catch (Exception ex) {
                    PreparationFailed(ex);
                }
            }

            Retire(worker);
        }

        private void PreparationFailed(Exception error) {
            activity.PreparationFailed();
            if (activity.StartupFailed) {
                var spec = profile.Spec;
                Console.Error.WriteLine($"Group {spec.Group} ({spec.Engine}) failed to prepare. {error.Message}");
            } else if (!stopping && retry == null) {
                retry = new Timer(Retry, null, retryDelay, Timeout.Infinite);
                retryDelay = Math.Min(MaxRetryMs, 2 * retryDelay);
            }
        }

        private void LostIdle(object sender, EventArgs args) {
            lock (sync) {
                var worker = queue.Remove((Process)sender);
                if (worker == null) {
                    return;
                }

                activity.LostWorker();
                Retire(worker);
                Fill();
            }
        }

        private void Cleanup(PreparedProcess worker) {
            try {
                worker.Dispose();
            } catch (Exception) {
                lock (sync) {
                    activity.CleanupFailed();
                }
            }
        }

        private void Retire(PreparedProcess worker) {
            activity.BeginRetirement();
            PrewarmWire.Start(() => {
                try {
                    Cleanup(worker);
                } finally {
                    lock (sync) {
                        activity.EndRetirement();
                        Monitor.PulseAll(sync);
                    }
                }
            });
        }

        private void Admit(NamedPipeServerStream pipe) {
            PreparedProcess worker;
            lock (sync) {
                worker = stopping ? null : queue.Take();
                if (worker == null) {
                    activity.Reject();
                    pipe.Dispose();
                    return;
                }

                activity.Lease();
            }

            try {
                var assignment = DesktopAssignment.Create(this, worker, pipe);
                PrewarmWire.Start(assignment.Execute);
            } catch {
                pipe.Dispose();
                Closed(worker, AssignmentState.Available, "Handshake", null);
                throw;
            }
        }

        internal void Committed(DispatchRecord record, int refillDelay) {
            lock (sync) {
                activity.Commit(record);
                DeferRefill(refillDelay);
                Fill();
            }
        }

        internal void Closed(PreparedProcess worker, AssignmentState state, string issue, DispatchFailure failure) {
            if (state != AssignmentState.Available) {
                Cleanup(worker);
            }

            lock (sync) {
                activity.Close(state, issue, failure);
                if (state == AssignmentState.Available) {
                    ReturnUnused(worker);
                } else if (state != AssignmentState.Committed && !stopping) {
                    activity.LostWorker();
                }

                Reconcile();
            }
        }

        private void ReturnUnused(PreparedProcess worker) {
            if (!stopping) {
                try {
                    queue.Publish(worker, first: true);
                    return;
                } catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception) {
                    // The caller returned a standby that has already exited.
                }

                activity.LostWorker();
            }

            Retire(worker);
        }

        private void Reconcile() {
            Fill();
            Monitor.PulseAll(sync);
        }

        internal void AppendStatus(PoolReport report, int idle) {
            lock (sync) {
                var state = activity.State(stopping, queue.Count);
                report.Append(profile.Spec, queue, activity, state, deferred.Count, idle);
            }
        }

        public void Dispose() {
            lock (sync) {
                if (stopping) {
                    return;
                }

                stopping = true;
                retry?.Dispose();
                foreach (var hold in deferred) {
                    hold.Dispose();
                }

                deferred.Clear();
            }

            foreach (var endpoint in endpoints) {
                endpoint.Dispose();
            }

            while (true) {
                PreparedProcess spare;
                lock (sync) {
                    spare = queue.Take();
                }

                if (spare == null) {
                    return;
                }

                Cleanup(spare);
            }
        }

        internal void Drain() {
            lock (sync) {
                while (!activity.Drained) {
                    Monitor.Wait(sync);
                }
            }
        }
    }
}
