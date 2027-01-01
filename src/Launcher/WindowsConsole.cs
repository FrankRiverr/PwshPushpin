using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace PwshPushpin.Runtime {
    internal static class WindowsConsole {
        [StructLayout(LayoutKind.Sequential)]
        private struct Attributes {
            public int Size; public IntPtr Descriptor; public int Inherit;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CreateDirectoryW(string path, ref Attributes security);
        public static void CreateDirectory(string path, byte[] descriptor) {
            var block = GCHandle.Alloc(descriptor, GCHandleType.Pinned);

            try {
                var security = new Attributes { Size = Marshal.SizeOf(new Attributes()), Descriptor = block.AddrOfPinnedObject() };

                if (!CreateDirectoryW(path, ref security)) {
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                }
            } finally {
                block.Free();
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Startup {
            public int size;
            public IntPtr reserved, desktop, title;
            public int x, y, width, height, cols, rows, fill, flags;
            public short show, unused;
            public IntPtr reserved2, stdin, stdout, stderr;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Child {
            public IntPtr process, thread; public int pid, tid;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CreateProcessW(string file, StringBuilder arguments, IntPtr pa, IntPtr ta, bool inherit,
            int flags, IntPtr env, string directory, ref Startup startup, out Child child);

        [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr handle);
        [DllImport("kernel32.dll")] private static extern uint GetConsoleCP();
        [DllImport("kernel32.dll")] private static extern bool AttachConsole(uint pid);
        [DllImport("kernel32.dll")] private static extern IntPtr GetStdHandle(int kind);
        [DllImport("kernel32.dll")] private static extern uint GetFileType(IntPtr handle);
        [DllImport("kernel32.dll")] private static extern bool GetConsoleMode(IntPtr handle, out uint mode);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr CreateFileW(string file, uint access, uint share, ref Attributes security, uint create, uint attrs, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetStdHandle(int kind, IntPtr handle);

        // Only the short-lived EXE calls this. Its original output is already
        // open as a separate reply stream. The console child needs real TTY I/O.
        public static void ConnectDisplay() {
            if (GetConsoleCP() == 0) {
                throw new InvalidOperationException("Current requires an attached console.");
            }

            var security = new Attributes { Size = Marshal.SizeOf(new Attributes()), Inherit = 1 };

            IntPtr output = CreateFileW("CONOUT$", 0xC0000000U, 3, ref security, 3, 0, IntPtr.Zero);
            if (output == new IntPtr(-1) || !SetStdHandle(-11, output)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }
        }

        internal static bool IsPipe(int kind) {
            return GetFileType(GetStdHandle(kind)) == 3;
        }

        internal static string InputKind() {
            return HandleKind(-10);
        }

        internal static string HandleKind(int kind) {
            var input = GetStdHandle(kind);
            if (input == IntPtr.Zero || input == new IntPtr(-1)) {
                return "None";
            }

            uint mode;
            switch (GetFileType(input)) {
                case 1:
                    return "File";
                case 3:
                    return "Pipe";
                case 2:
                    return GetConsoleMode(input, out mode) ? "Console" : "Character";
                default:
                    return null;
            }
        }

        public static bool Redirected(int kind) {
            uint type = GetFileType(GetStdHandle(kind));
            return type == 1 || type == 3;
        }

        public static bool AttachParent() {
            return GetConsoleCP() != 0 || AttachConsole(UInt32.MaxValue);
        }

#if !STANDARD_PUSHPIN
        internal static void StartOnDemand(string controller) {
            const int NoWindow = 0x08000000;
            StartNative(controller, "serve-on-demand", NoWindow, IntPtr.Zero, Path.GetDirectoryName(controller)).Dispose();
        }
#endif

#if DESKTOP_CONTROLLER
        internal static Process StartController(string arguments) {
            const int NoWindow = 0x08000000;
            return StartNative(Environment.ProcessPath, "serve" + arguments, NoWindow, IntPtr.Zero, AppContext.BaseDirectory);
        }
#endif

        private static Process StartNative(string file, string arguments, int flags, IntPtr environment, string directory) {
            var command = new StringBuilder("\"" + file + "\" " + arguments);
            var startup = new Startup { size = Marshal.SizeOf(new Startup()) };
            Child child;

            // Do not inherit unrelated handles from the calling shell.
            if (!CreateProcessW(file, command, IntPtr.Zero, IntPtr.Zero, false, flags,
                    environment, directory, ref startup, out child)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }

            try {
                return Process.GetProcessById(child.pid);
            } finally {
                CloseHandle(child.thread);
                CloseHandle(child.process);
            }
        }

        public static Process Start(ProcessStartInfo info, string mode) {
            if (mode == "Current" && GetConsoleCP() == 0) {
                throw new InvalidOperationException("No interactive console is available.");
            }

            if (mode == "NewWindow") {
                string client = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "Microsoft", "WindowsApps", "wt.exe");
                if (!File.Exists(client)) {
                    throw new FileNotFoundException("Windows Terminal is unavailable. Use NewConsole.");
                }

                if ((info.FileName + info.Arguments + info.WorkingDirectory).Contains(";")) {
                    throw new InvalidDataException("Windows Terminal cannot safely accept this path. Use NewConsole.");
                }

                info.Arguments = "-w new new-tab --title Pushpin \"" + info.FileName + "\" " + info.Arguments;
                info.FileName = client;
            }

            if (mode != "NewConsole") {
                return Process.Start(info);
            }

            // CREATE_NEW_CONSOLE leaves the terminal host selection to Windows.
            const int NewConsole = 0x10, UnicodeEnvironment = 0x400;
            var sorted = new SortedDictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (string key in info.EnvironmentVariables.Keys) {
                sorted.Add(key, info.EnvironmentVariables[key]);
            }

            var block = new StringBuilder();
            foreach (var pair in sorted) {
                block.Append(pair.Key).Append('=').Append(pair.Value).Append('\0');
            }

            IntPtr env = Marshal.StringToHGlobalUni(block.ToString());
            try {
                return StartNative(info.FileName, info.Arguments, NewConsole | UnicodeEnvironment, env, info.WorkingDirectory);
            } finally {
                Marshal.FreeHGlobal(env);
            }
        }

        public static Process WaitForShell(string dir, Process child, string mode) {
            if (mode != "NewWindow") {
                return Process.GetProcessById(child.Id);
            }

            string file = Path.Combine(dir, "Shell.pid");
            var timer = Stopwatch.StartNew();

            while (timer.ElapsedMilliseconds < 30000) {
                if (child.HasExited && child.ExitCode != 0) {
                    throw new InvalidOperationException("Terminal startup failed.");
                }

                try {
                    int id;
                    if (File.Exists(file) && Int32.TryParse(File.ReadAllText(file), out id)) {
                        var shell = Process.GetProcessById(id);
                        using (var current = Process.GetCurrentProcess()) {
                            if (shell.SessionId != current.SessionId) {
                                shell.Dispose();
                                throw new InvalidOperationException("Unexpected terminal session.");
                            }
                        }

                        return shell;
                    }
                } catch (IOException) {
                } catch (ArgumentException) {
                    if (File.Exists(Path.Combine(dir, "Report.dat"))) {
                        return Process.GetProcessById(child.Id);
                    }
                }

                Thread.Sleep(50);
            }

            throw new TimeoutException("Windows Terminal did not acknowledge the task.");
        }
    }
}
