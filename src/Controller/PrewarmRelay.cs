using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal sealed class PrewarmRelay : IDisposable {
        private readonly PreparedProcess worker;
        private readonly NamedPipeServerStream pipe;
        private readonly BinaryWriter writer;
        private readonly object send = new object();
        private volatile bool disconnected;
        private volatile string failure;

        internal PrewarmRelay(PreparedProcess worker, NamedPipeServerStream pipe) {
            this.worker = worker;
            this.pipe = pipe;
            writer = new BinaryWriter(pipe, Encoding.UTF8, true);
        }

        internal int Execute(LaunchPlan plan, bool forwardInput) {
            var result = new Receipt(plan.Mode);
            var child = worker.Child;
            var stdout = PrewarmWire.Start(delegate { SendStream(child.StandardOutput.BaseStream, PrewarmWire.Output); });
            var stderr = PrewarmWire.Start(delegate { SendStream(child.StandardError.BaseStream, PrewarmWire.Error); });
            if (child.StartInfo.RedirectStandardInput) {
                var input = child.StandardInput.BaseStream;
                if (forwardInput) {
                    PrewarmWire.Start(delegate { Feed(input); });
                } else {
                    input.Dispose();
                }
            }

            bool drained = false;
            try {
                child.WaitForExit();
                if (!Drain(stdout, stderr)) {
                    throw new IOException(RuntimeHost.DrainTimeoutMessage);
                }

                if (failure != null) {
                    throw new IOException(failure);
                }

                drained = true;
                RuntimeHost.Finish(child, plan, worker.Session, result);
            } catch (Exception ex) {
                result.Fail(ex);
            }

            lock (send) {
                if (disconnected) {
                    return result.Code;
                }

                DesktopCompletion.Write(writer, result, drained);
                disconnected = true;
            }

            return result.Code;
        }

        private static bool Drain(Thread stdout, Thread stderr) {
            // Share the same post-exit budget as the ordinary launcher.
            const int timeout = RuntimeHost.DrainTimeoutMs;
            long start = Stopwatch.GetTimestamp();
            if (!stdout.Join(timeout)) {
                return false;
            }

            int elapsed = (int)Stopwatch.GetElapsedTime(start).TotalMilliseconds;
            return stderr.Join(Math.Max(0, timeout - elapsed));
        }

        public void Dispose() {
            lock (send) {
                disconnected = true;
                try {
                    writer.Dispose();
                } catch (IOException) {
                    // A completed task can outlive the client receiving its output.
                }
            }
        }

        private void Feed(Stream sink) {
            try {
                using (sink) {
                    using var reader = new BinaryReader(pipe, Encoding.UTF8, true);
                    int size;
                    while ((size = reader.ReadInt32()) != 0) {
                        var data = PrewarmWire.ReadBytes(reader, size);
                        sink.Write(data, 0, data.Length);
                        sink.Flush();
                    }
                }
            } catch (Exception) {
                // The task may stop reading or the invoking EXE may go away after commit.
            }
        }

        private void SendStream(Stream stream, byte kind) {
            try {
                byte[] buffer = new byte[PrewarmWire.Chunk];
                int length;
                while ((length = stream.Read(buffer, 0, buffer.Length)) != 0) {
                    lock (send) {
                        if (disconnected) {
                            continue;
                        }

                        try {
                            writer.Write(kind);
                            writer.Write(length);
                            writer.Write(buffer, 0, length);
                        } catch (IOException) {
                            // Keep draining a committed task even after its observer exits.
                            disconnected = true;
                        }
                    }
                }
            } catch (Exception ex) {
                failure = ex.Message;
            }
        }
    }
}
