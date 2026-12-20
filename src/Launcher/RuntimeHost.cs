using System;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;

namespace PwshPushpin.Runtime {
    public sealed class Receipt {
        public int Code;
        public string Report, Message, Mode;
        public byte[] Output, Error;
        public bool Retained;
    }

    public static class RuntimeHost {
        public static Receipt Run(Package p, string mode, bool retain, bool capture, byte[] input, bool text) {
            return Run(p, mode, retain, capture, input, text, false);
        }

        internal static Receipt Run(Package p, string mode, bool retain, bool capture, byte[] input, bool text, bool objects) {
            var plan = new LaunchPlan(p, mode, retain, capture, input, text, objects);
            var result = new Receipt { Code = 1, Mode = mode };

            using (var session = new SessionDirectory()) {
                try {
                    plan.VerifyDependencies();
                    session.Prepare(plan);
                    var info = plan.CreateStartInfo(session.Root);

                    using (var child = WindowsConsole.Start(info, mode)) {
                        RunChild(child, plan, session, result);
                        ReadReport(session.ReportPath, p.TaskId, result);
                        VerifyResult(child, plan, result);
                        result.Retained = retain;
                    }
                } catch (Exception ex) {
                    result.Code = 1;
                    result.Report = null;
                    result.Message = ex.Message;
                }
            }

            return result;
        }

        private static void RunChild(Process child, LaunchPlan plan, SessionDirectory session, Receipt result) {
            // Drain both pipes before writing input. The child can fill either pipe while reading.
            var output = plan.Batch ? Drain(child.StandardOutput.BaseStream) : null;
            var error = plan.Batch ? Drain(child.StandardError.BaseStream) : null;
            if (plan.Input != null) {
                using (var target = child.StandardInput.BaseStream) {
                    try {
                        target.Write(plan.Input, 0, plan.Input.Length);
                    } catch (IOException) {
                        /* The task may close its input early. */
                    }
                }
            }

            WaitForCompletion(child, plan, session);
            if (!plan.Batch) {
                return;
            }

            if (!Task.WaitAll(new Task[] { output, error }, 3000)) {
                throw new IOException("The task left its output streams open.");
            }

            result.Output = output.GetAwaiter().GetResult();
            result.Error = error.GetAwaiter().GetResult();
        }

        private static void WaitForCompletion(Process child, LaunchPlan plan, SessionDirectory session) {
            if (!plan.KeepOpen && plan.Mode != "NewWindow") {
                child.WaitForExit();
                return;
            }

            // A terminal client may exit immediately after dispatching the real shell.
            using (var shell = WindowsConsole.WaitForShell(session.Root, child, plan.Mode)) {
                while (!File.Exists(session.ReportPath) && !shell.WaitForExit(40)) {
                }

                if (!plan.KeepOpen) {
                    shell.WaitForExit();
                }
            }
        }

        private static void VerifyResult(Process child, LaunchPlan plan, Receipt result) {
            if (!plan.Capture && result.Report != "PwshPushpin.Direct/1") {
                throw new InvalidDataException("Unexpected direct task acknowledgement.");
            }

            if (!plan.KeepOpen && plan.Mode != "NewWindow" && child.ExitCode != result.Code) {
                throw new InvalidDataException("Process status differs from the task report.");
            }
        }

        private static Task<byte[]> Drain(Stream source) {
            return Task.Run(async delegate {
                using (var sink = new MemoryStream()) {
                    await source.CopyToAsync(sink).ConfigureAwait(false);
                    return sink.ToArray();
                }
            });
        }

        private static void ReadReport(string path, string taskId, Receipt result) {
            if (!File.Exists(path)) {
                throw new InvalidDataException("Missing task report.");
            }

            var data = ProtectedData.Unprotect(File.ReadAllBytes(path), Encoding.ASCII.GetBytes(taskId), DataProtectionScope.CurrentUser);

            using (var stream = new MemoryStream(data)) {
                using (var reader = new BinaryReader(stream, Encoding.UTF8)) {
                    int code = reader.ReadInt32();
                    string report = reader.ReadString();
                    if (stream.Position != stream.Length || String.IsNullOrWhiteSpace(report)) {
                        throw new InvalidDataException("Incomplete task report.");
                    }

                    result.Code = code;
                    result.Report = report;
                }
            }
        }
    }
}
