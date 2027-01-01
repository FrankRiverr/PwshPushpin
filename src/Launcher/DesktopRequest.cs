using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Text;

namespace PwshPushpin.Runtime {
    internal sealed class DesktopRequest {
        internal byte Input { get; private set; }
        internal byte Output { get; private set; }
        internal byte Error { get; private set; }
        internal int Client { get; private set; }
#if DESKTOP_CONTROLLER
        internal int Parent { get; private set; }
        internal string ParentName { get; private set; }
        internal string Kind { get; private set; }

        internal ConsoleTarget ConsoleBinding() {
            if (PrivateConsole) {
                return new ConsoleTarget(0);
            }

            bool deviceOutput = Output == ConsoleTarget.Device || Error == ConsoleTarget.Device;
            if (Input != ConsoleTarget.Device && (Plan.Batch || !deviceOutput)) {
                return null;
            }

            return Plan.Batch
                ? new ConsoleTarget(0, Input, ConsoleTarget.Pipe, ConsoleTarget.Pipe)
                : new ConsoleTarget(Client, Input, Output, Error);
        }
#endif
        internal bool Native { get; private set; }
        internal LaunchPlan Plan { get; private set; }

        internal bool PrivateConsole {
            get {
                return Native && !Plan.Batch && (Plan.Mode == "Hidden" ||
                    (Input == 1 && Output == 1 && Error == 1));
            }
        }

        internal bool ForwardInput { get { return Input == ConsoleTarget.Pipe && !PrivateConsole; } }

        internal static bool Eligible(LaunchPlan plan) {
            return Restriction(plan.Package.Data, plan.Mode, plan.KeepOpen, plan.Objects) == null;
        }

        internal static string Restriction(TaskData data, string mode, bool keep, bool objectOutput) {
            if (data.Administrator) {
                return "Administrator tasks require ordinary startup.";
            }

            if (data.LoadProfile) {
                return "Profile loading requires ordinary startup.";
            }

            if (keep) {
                return "A retained shell requires ordinary startup.";
            }

            if (mode != "Auto" && mode != "Hidden") {
                return "Window mode " + mode + " requires ordinary startup.";
            }

            return objectOutput ? "Redirected Object output requires ordinary startup." : null;
        }

        private static bool LocalPackage(string path) {
            return !String.IsNullOrEmpty(path) && path.Length > 7 && path[1] == ':' && path[2] == '\\' &&
                path.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) &&
                path.IndexOf(':', 2) < 0 && Path.GetFullPath(path) == path &&
                new DriveInfo(path.Substring(0, 3)).DriveType == DriveType.Fixed;
        }

        private static byte StreamKind(int id) {
            var type = WindowsConsole.HandleKind(id);
            return type == "File" ? DesktopFrame.FileHandle : PrewarmWire.InputType(type);
        }

        internal static DesktopRequest Create(LaunchPlan plan, bool native) {
            if (!Eligible(plan) || (!native && (!plan.Batch || !LocalPackage(plan.Package.SourceFile)))) {
                return null;
            }

            var request = new DesktopRequest {
                Plan = plan, Native = native,
                Input = !native && plan.Input != null ? ConsoleTarget.Pipe : StreamKind(-10),
                Output = native ? StreamKind(-11) : ConsoleTarget.Pipe,
                Error = native ? StreamKind(-12) : ConsoleTarget.Pipe
            };

            if (request.Input < 1 || request.Input > ConsoleTarget.Pipe || request.Output == 0 || request.Error == 0 ||
                    (!native && plan.Input == null && request.Input == ConsoleTarget.Pipe)) {
                return null;
            }

            return request;
        }

        internal void Send(PipeStream pipe) {
#if DESKTOP_CONTROLLER
            byte[] path = Encoding.UTF8.GetBytes(Plan.Package.SourceFile);
#else
            byte[] path = Native ? new byte[0] : Encoding.UTF8.GetBytes(Plan.Package.SourceFile);
#endif
            DesktopFrame.Write(pipe, this, path);
        }

#if DESKTOP_CONTROLLER
        private void IdentifyParent(Process client) {
            Parent = PrewarmWire.Parent(client);
            ParentName = "Other";
            try {
                using (var parent = Process.GetProcessById(Parent)) {
                    if (parent.StartTime > client.StartTime) {
                        return;
                    }

                    switch (parent.ProcessName.ToLowerInvariant()) {
                        case "pwsh": ParentName = "pwsh"; break;
                        case "powershell": ParentName = "powershell"; break;
                        case "explorer": ParentName = "explorer"; break;
                    }
                }
            } catch (Exception) {
                // The creator may already be gone. Parentage is diagnostic only.
            }
        }

        internal static DesktopRequest Read(PipeStream pipe, WorkerProfile profile) {
            int pid = PrewarmWire.Peer(pipe, true);
            if (pid <= 0) {
                return null;
            }

            using (var client = Process.GetProcessById(pid)) {
                if (!DesktopIdentity.Current.Matches(pipe, client, true)) {
                    return null;
                }

                using var reader = new BinaryReader(pipe, Encoding.UTF8, true);
                var frame = new DesktopFrame(reader);
                if (!frame.Valid) {
                    return null;
                }

                string path = RequestPath(pipe, reader, client, profile, frame);
                if (!LocalPackage(path)) {
                    return null;
                }

                var package = profile.Reader.Read(path);
                if (client.HasExited || PrewarmWire.Peer(pipe, true) != pid ||
                        !profile.Reader.Supports(package) || !frame.Matches(package, profile.Group)) {
                    return null;
                }

                var request = new DesktopRequest {
                    Native = frame.Native,
                    Client = pid,
                    Input = frame.Input,
                    Output = frame.Output,
                    Error = frame.Error,
                    Kind = frame.Kind,
                    Plan = LaunchPlan.ForDispatch(package, frame.Mode, frame.Batch, frame.TextInput)
                };

                request.IdentifyParent(client);
                return request;
            }
        }

        private static string RequestPath(PipeStream pipe, BinaryReader reader, Process client,
                WorkerProfile profile, DesktopFrame frame) {
            string path = client.MainModule.FileName;
            if (frame.Native && !frame.Manager) {
                return path;
            }

            if (frame.Manager) {
                if (!DesktopIdentity.IsController(pipe, true, ControlProtocol.Digest, out int owner) || owner != client.Id) {
                    return null;
                }
            } else if (!String.Equals(path, profile.Caller, StringComparison.OrdinalIgnoreCase)) {
                return null;
            }

            return new UTF8Encoding(false, true).GetString(PrewarmWire.ReadBytes(reader, frame.PathLength));
        }
#endif
    }
}
