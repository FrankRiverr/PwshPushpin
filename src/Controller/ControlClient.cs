using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Security.Principal;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal static class ControlClient {
        private const int StartupTimeoutMs = 30000;
        private const int ReadinessTimeoutMs = StartupTimeoutMs - 5000;
        private const int StartupLockMs = StartupTimeoutMs + 2000;
        private const int PollMs = 60;

        internal static int Execute(ControlOperation operation) {
            var response = Query(operation, out _);
            if (response == null) {
                Console.Error.WriteLine("No matching desktop controller is available.");
                return 3;
            }

            Console.WriteLine(response);
            return 0;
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
                string existing = Query(ControlOperation.Status, out _);
                if (existing != null) {
                    return ReportStartup(existing, PoolReport.CheckActive(existing, options));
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
                    var readiness = PoolReport.CheckActive(status, options);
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
                string response = Query(ControlOperation.Status, out int pid);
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

        private static string Query(ControlOperation operation, out int pid) {
            pid = 0;
            using var pipe = new NamedPipeClientStream(".", ControlProtocol.Key, PipeDirection.InOut,
                PipeOptions.CurrentUserOnly | PipeOptions.Asynchronous, TokenImpersonationLevel.Identification);
            try {
                pipe.Connect(ControlProtocol.ConnectMs);
            } catch (TimeoutException) {
                return null;
            }

            using var deadline = PrewarmWire.Deadline(pipe, ControlProtocol.QueryMs);
            if (!DesktopIdentity.IsController(pipe, false, ControlProtocol.Digest, out pid)) {
                throw new InvalidOperationException("Unexpected control endpoint.");
            }

            pipe.WriteByte((byte)operation);
            return ControlProtocol.Receive(pipe);
        }
    }
}
