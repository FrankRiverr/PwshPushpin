using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

public static class CleanStartupProbe {
    [StructLayout(LayoutKind.Sequential)]
    struct Coord {
        public short X, Y;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct StartupInfo {
        public int cb; public string reserved, desktop, title;
        public int x, y, xSize, ySize, xCount, yCount, fill, flags;
        public short show, reserved2; public IntPtr reservedPtr, input, output, error;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct StartupInfoEx {
        public StartupInfo info; public IntPtr attributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct ProcessInfo {
        public IntPtr process, thread; public int processId, threadId;
    }

    [DllImport("kernel32.dll", SetLastError = true)] static extern bool CreatePipe(out IntPtr read, out IntPtr write, IntPtr security, int size);
    [DllImport("kernel32.dll")] static extern int CreatePseudoConsole(Coord size, IntPtr input, IntPtr output, int flags, out IntPtr console);
    [DllImport("kernel32.dll")] static extern void ClosePseudoConsole(IntPtr console);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool UpdateProcThreadAttribute(IntPtr list, int flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returned);
    [DllImport("kernel32.dll")] static extern void DeleteProcThreadAttributeList(IntPtr list);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CreateProcessW(string app, StringBuilder command, IntPtr processAttributes, IntPtr threadAttributes, bool inherit, int flags, IntPtr environment, string cwd, ref StartupInfoEx startup, out ProcessInfo process);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool ReadFile(IntPtr handle, byte[] buffer, int count, out int read, IntPtr overlapped);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool WriteFile(IntPtr handle, byte[] buffer, int count, out int written, IntPtr overlapped);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll")] static extern bool TerminateProcess(IntPtr process, int code);
    [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr handle, out int code);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);

    static readonly Regex Ansi = new Regex(@"\x1b\][^\x07]*(?:\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]", RegexOptions.Compiled);
    static readonly Regex Profile = new Regex(@"User Profile loaded in (\d+) ms", RegexOptions.Compiled);
    public sealed class Result {
        public string Mode, Arguments, Output, Error;
        public long ProcessStartQpc;
        public double SetupMs, ProfileMessageReceivedMs = -1, FirstPromptReceivedMs = -1, FirstInputAckMs = -1, ProcessExitMs = -1;
        public int ProfileReportedMs = -1;
        public bool PromptObserved;
        public int? NaturalExit;
    }

    static void Check(bool success) {
        if (!success) {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }

    static void Close(ref IntPtr h) {
        if (h != IntPtr.Zero) {
            CloseHandle(h);
            h = IntPtr.Zero;
        }
    }

    public static Result Interactive(string exe, string arguments, string cwd, bool ompPrompt, int timeoutMs) {
        return Interactive(exe, arguments, cwd, ompPrompt, timeoutMs, false);
    }

    public static Result Interactive(string exe, string arguments, string cwd, bool ompPrompt, int timeoutMs, bool waitForInputAck) {
        return Interactive(exe, arguments, cwd, ompPrompt, timeoutMs,
            waitForInputAck ? " [Console]::WriteLine(('CLEAN_INPUT_'+'ACK'))\r" : null, "CLEAN_INPUT_ACK");
    }

    // The observer can also verify an editor key binding without accepting a command line.
    public static Result Interactive(string exe, string arguments, string cwd, bool ompPrompt, int timeoutMs, string input, string acknowledgement) {
        return Interactive(exe, arguments, cwd, ompPrompt, timeoutMs, input, acknowledgement, null, null);
    }

    public static Result Interactive(string exe, string arguments, string cwd, bool ompPrompt, int timeoutMs, string input, string acknowledgement,
                                     Action<int> onProcessCreated, Action<int> onPromptObserved) {
        return Interactive(exe, arguments, cwd, ompPrompt, timeoutMs, input, acknowledgement, onProcessCreated, onPromptObserved, null, null, null);
    }

    public static Result Interactive(string exe, string arguments, string cwd, bool ompPrompt, int timeoutMs, string input, string acknowledgement,
                                     Action<int> onProcessCreated, Action<int> onPromptObserved, Action<int> atFirstPrompt,
                                     Func<string, bool> inputAcknowledged, Action<int, Action<string>> afterInput) {
        return Interactive(exe, arguments, cwd, ompPrompt, timeoutMs, input, acknowledgement, onProcessCreated, onPromptObserved,
                           atFirstPrompt, inputAcknowledged, afterInput, null);
    }

    public static Result Interactive(string exe, string arguments, string cwd, bool ompPrompt, int timeoutMs, string input, string acknowledgement,
                                     Action<int> onProcessCreated, Action<int> onPromptObserved, Action<int> atFirstPrompt,
                                     Func<string, bool> inputAcknowledged, Action<int, Action<string>> afterInput, Action<string> observeScreen,
                                     IntPtr environment = default(IntPtr), int exitWaitMs = 0) {
        bool waitForInputAck = input != null;
        var result = new Result { Mode = "interactive-conpty", Arguments = arguments };

        IntPtr ir = IntPtr.Zero, iw = IntPtr.Zero, or = IntPtr.Zero, ow = IntPtr.Zero, hpc = IntPtr.Zero, attrs = IntPtr.Zero;
        ProcessInfo pi = default(ProcessInfo);
        Task reader = null;

        var received = new ManualResetEventSlim(false);
        var capture = new StringBuilder();
        var mutex = new object();

        var clock = new Stopwatch();
        var setup = Stopwatch.StartNew();

        try {
            Check(CreatePipe(out ir, out iw, IntPtr.Zero, 0));
            Check(CreatePipe(out or, out ow, IntPtr.Zero, 0));
            int hr = CreatePseudoConsole(new Coord { X = 160, Y = 40 }, ir, ow, 0, out hpc);
            if (hr != 0) {
                Marshal.ThrowExceptionForHR(hr);
            }

            IntPtr size = IntPtr.Zero;
            InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
            attrs = Marshal.AllocHGlobal(size);
            Check(InitializeProcThreadAttributeList(attrs, 1, 0, ref size));
            Check(UpdateProcThreadAttribute(attrs, 0, new IntPtr(0x00020016), hpc, new IntPtr(IntPtr.Size), IntPtr.Zero, IntPtr.Zero));

            var si = new StartupInfoEx { attributes = attrs };

            si.info.cb = Marshal.SizeOf<StartupInfoEx>();
            // Suppress duplication of the observer's redirected standard handles.
            // Null handles are replaced by the new ConPTY console connections.
            si.info.flags = 0x00000100; // STARTF_USESTDHANDLES

            // Start reader before process creation. It keeps draining during cleanup.
            var outputHandle = or;
            var inputHandle = iw;
            reader = Task.Run(() => {
                var bytes = new byte[4096];
                var chars = new char[4096];
                var decoder = Encoding.UTF8.GetDecoder();
                int ackStart = 0;

                try {
                    int count;

                    while (ReadFile(outputHandle, bytes, bytes.Length, out count, IntPtr.Zero) && count > 0) {
                        double now = clock.Elapsed.TotalMilliseconds;
                        int n = decoder.GetChars(bytes, 0, count, chars, 0);
                        var chunk = new string(chars, 0, n);
                        if (chunk.Contains("\x1b[6n")) {
                            var reply = Encoding.UTF8.GetBytes("\x1b[1;1R");
                            int written;
                            WriteFile(inputHandle, reply, reply.Length, out written, IntPtr.Zero);
                        }

                        lock (mutex) {
                            capture.Append(chunk);
                            var plain = Ansi.Replace(capture.ToString(), "");
                            observeScreen?.Invoke(plain);
                            var match = Profile.Match(plain);
                            if (match.Success && result.ProfileReportedMs < 0) {
                                result.ProfileReportedMs = int.Parse(match.Groups[1].Value);
                                result.ProfileMessageReceivedMs = now;
                            }

                            // ConPTY may represent the trailing blank as cursor movement.
                            bool prompt = ompPrompt ? plain.Contains("\u276f") : Regex.IsMatch(plain, @"(?:^|[\r\n])PS [\s\S]*?>");
                            if (prompt && !result.PromptObserved) {
                                result.PromptObserved = true;
                                result.FirstPromptReceivedMs = now;
                                atFirstPrompt?.Invoke(pi.processId);
                                if (!waitForInputAck) {
                                    received.Set();
                                } else {
                                    ackStart = plain.Length;
                                    var command = Encoding.UTF8.GetBytes(input);
                                    int written;
                                    Check(WriteFile(inputHandle, command, command.Length, out written, IntPtr.Zero));
                                }
                            }

                            if (waitForInputAck && result.PromptObserved && result.FirstInputAckMs < 0 &&
                                (inputAcknowledged == null ? plain.IndexOf(acknowledgement, Math.Min(ackStart, plain.Length), StringComparison.Ordinal) >= 0 : inputAcknowledged(plain))) {
                                result.FirstInputAckMs = now;
                                received.Set();
                            }
                        }
                    }
                } catch (Exception e) {
                    lock (mutex) {
                        result.Error = e.ToString();
                    }

                    received.Set();
                }
            });

            result.SetupMs = setup.Elapsed.TotalMilliseconds;
            result.ProcessStartQpc = Stopwatch.GetTimestamp();
            clock.Start();
            Check(CreateProcessW(exe, new StringBuilder("\"" + exe + "\" " + arguments), IntPtr.Zero, IntPtr.Zero, false, environment == IntPtr.Zero ? 0x00080000 : 0x00080400, environment, cwd, ref si, out pi));

            Close(ref ir);
            Close(ref ow);
            onProcessCreated?.Invoke(pi.processId);
            if (!received.Wait(timeoutMs)) {
                result.Error = "Timed out before first prompt";
            } else if (result.Error == null) {
                onPromptObserved?.Invoke(pi.processId);
                afterInput?.Invoke(pi.processId, text => {
                    var bytes = Encoding.UTF8.GetBytes(text);
                    Check(WriteFile(iw, bytes, bytes.Length, out int written, IntPtr.Zero));
                    if (written != bytes.Length) {
                        throw new InvalidOperationException("Incomplete terminal input.");
                    }
                });
            }
        } finally {
            if (exitWaitMs > 0 && pi.process != IntPtr.Zero && WaitForSingleObject(pi.process, (uint)exitWaitMs) == 0) {
                int code;
                if (GetExitCodeProcess(pi.process, out code)) {
                    result.NaturalExit = code;
                }
            }

            // Keep teardown local to this test pseudoconsole.
            if (pi.process != IntPtr.Zero) {
                if (!result.NaturalExit.HasValue) {
                    TerminateProcess(pi.process, 0);
                }

                WaitForSingleObject(pi.process, 5000);
            }

            if (hpc != IntPtr.Zero) {
                ClosePseudoConsole(hpc);
            }

            if (reader != null) {
                reader.Wait(5000);
            }

            lock (mutex) {
                result.Output = capture.ToString();
            }

            Close(ref ir);
            Close(ref iw);
            Close(ref or);
            Close(ref ow);
            Close(ref pi.thread);
            Close(ref pi.process);
            if (attrs != IntPtr.Zero) {
                DeleteProcThreadAttributeList(attrs);
                Marshal.FreeHGlobal(attrs);
            }

            received.Dispose();
        }

        return result;
    }

    public static Result Redirected(string exe, string arguments, string cwd, int timeoutMs) {
        var r = new Result { Mode = "redirected-noninteractive", Arguments = arguments };

        var info = new ProcessStartInfo(exe, arguments) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, WorkingDirectory = cwd, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8 };

        var clock = Stopwatch.StartNew();

        using (var p = Process.Start(info)) {
            var output = p.StandardOutput.ReadToEndAsync();
            var error = p.StandardError.ReadToEndAsync();
            if (!p.WaitForExit(timeoutMs)) {
                p.Kill(true);
                throw new Exception("Redirected child timed out");
            }

            r.Output = output.GetAwaiter().GetResult();
            r.Error = error.GetAwaiter().GetResult();
            r.ProcessExitMs = clock.Elapsed.TotalMilliseconds;
            var m = Profile.Match(r.Output);
            if (m.Success) {
                r.ProfileReportedMs = int.Parse(m.Groups[1].Value);
            }
        }

        return r;
    }
}
