using System;
using System.Diagnostics;
using System.IO;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal static class ControlClient {
        private const int StartupTimeoutMs = 30000;
        private const int ReadinessTimeoutMs = StartupTimeoutMs - 5000;
        private const int StartupLockMs = StartupTimeoutMs + 2000;
        private const int PollMs = 60;

        internal static int Stop() {
            return Print(ControlRequest.Stop.Send(out _));
        }

        internal static int Status(bool includeLinked) {
            string current = ControlRequest.Status.Send(out _);
            return Print(includeLinked ? IncludeStandard(current) : current);
        }

        private static int Print(string response) {
            if (response == null) {
                Console.Error.WriteLine($"No matching desktop controller is available for {DesktopIdentity.Current.Scope.Level}.");
                return 3;
            }

            Console.WriteLine(response);
            return 0;
        }

        private static string IncludeStandard(string current) {
            try {
                return PoolStatus.Combine(current, ControlRequest.ReadLinkedStatus());
            } catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or IOException or
                    UnauthorizedAccessException or InvalidOperationException or OperationCanceledException) {
                Console.Error.WriteLine("The linked standard controller could not be verified. " + ex.Message);
            }

            return current;
        }

        internal static int Start(ServiceOptions options) {
            using var startup = new Mutex(false, @"Local\" + ControlProtocol.Key + ".start");
            try {
                if (!startup.WaitOne(StartupLockMs)) {
                    throw new TimeoutException("Another controller is still starting.");
                }
            } catch (AbandonedMutexException) {
                // The operating system transferred ownership to this thread.
            }

            try {
                string existing = ControlRequest.Status.Send(out _);
                if (existing != null) {
                    return ReportStartup(existing, PoolStatus.CheckActive(existing, options));
                }

                using var child = WindowsConsole.StartController(options.ServeArguments);
                return AwaitStartup(child, options);
            } finally {
                startup.ReleaseMutex();
            }
        }

        private static int AwaitStartup(Process child, ServiceOptions options) {
            var watch = Stopwatch.StartNew();
            while (watch.ElapsedMilliseconds < StartupTimeoutMs) {
                if (child.HasExited) {
                    throw new IOException("The desktop controller exited during startup. Use serve with the same options for details.");
                }

                string status = Poll(child.Id);
                if (status != null) {
                    var readiness = PoolStatus.CheckActive(status, options);
                    if (!readiness.Starting || watch.ElapsedMilliseconds > ReadinessTimeoutMs) {
                        return ReportStartup(status, readiness);
                    }
                }

                Thread.Sleep(PollMs);
            }

            throw new TimeoutException("The controller did not acknowledge startup.");
        }

        private static string Poll(int expectedPid) {
            try {
                string response = ControlRequest.Status.Send(out int pid);
                return pid == expectedPid ? response : null;
            } catch (Exception ex) when (ex is IOException or ObjectDisposedException) {
                // Only retry a read-only startup observation. Never repeat a task or a stop request.
                return null;
            }
        }

        private static int ReportStartup(string status, PoolReadiness readiness) {
            Console.WriteLine(status);
            if (readiness.Failed) {
                Console.Error.WriteLine("At least one pool failed. Check status or run serve in the foreground for details.");
                return 2;
            }

            return 0;
        }
    }
}
