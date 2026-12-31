using System;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;

namespace PwshPushpin.Runtime {
    public static class RuntimeHost {
        internal const int DrainTimeoutMs = 3000;
        internal const string DrainTimeoutMessage = "The task left its output streams open.";

        public static Receipt Run(Package p, string mode, bool retain, bool capture, byte[] input, bool text) {
            return Run(LaunchPlan.ForInvocation(p, mode, retain, capture, input, text), p.Group);
        }

        public static Receipt RunManaged(Package p, string mode, bool retain, bool capture, byte[] input, bool text, string group) {
            string target = String.IsNullOrEmpty(group) ? null : PrewarmGroup.Normalize(group);
            return Run(LaunchPlan.ForInvocation(p, mode, retain, capture, input, text), target);
        }

        internal static Receipt Run(LaunchPlan plan, string group) {
            var result = new Receipt(plan.Mode);

            try {
                plan.VerifyDependencies();
                IStarter starter = new StandaloneStarter();
#if !STANDARD_PUSHPIN
                if (group != null) {
                    starter = new PrewarmDecorator(starter, new PrewarmClient(group));
                }
#endif
                starter.Execute(plan, result);
            } catch (Exception ex) {
                result.Fail(ex);
            }

            return result;
        }

        internal static void Finish(Process child, LaunchPlan plan, SessionDirectory session, Receipt result) {
            ReadReport(session.ReportPath, plan.Package.TaskId, result);
            VerifyResult(child, plan, result);
            result.Retained = plan.KeepOpen;
        }

        internal static void RunChild(Process child, LaunchPlan plan, SessionDirectory session, Receipt result) {
            // Drain both pipes before writing input. The child can fill either pipe while reading.
            var output = plan.Batch ? Drain(child.StandardOutput.BaseStream) : null;
            var error = plan.Batch ? Drain(child.StandardError.BaseStream) : null;
            if (plan.Input != null) {
                using (var target = child.StandardInput.BaseStream) {
                    try {
                        target.Write(plan.Input, 0, plan.Input.Length);
                    } catch (IOException) {
                        // The task may close its input early.
                    }
                }
            }

            WaitForCompletion(child, plan, session);
            if (!plan.Batch) {
                return;
            }

            if (!Task.WaitAll(new Task[] { output, error }, DrainTimeoutMs)) {
                throw new IOException(DrainTimeoutMessage);
            }

            result.CaptureStreams(output.GetAwaiter().GetResult(), error.GetAwaiter().GetResult());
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

                    result.Record(code, report);
                }
            }
        }
    }
}
