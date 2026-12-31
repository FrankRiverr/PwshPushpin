using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Reflection;
using System.Management.Automation.Host;
using Microsoft.Win32.SafeHandles;

namespace PwshPushpin.LocalEngine {
    internal sealed class ConsoleBinding {
        private readonly PSHost host;
        private readonly Type control;

        private ConsoleBinding(Assembly assembly) {
            host = GetConsoleHost(assembly);
            control = assembly.GetType("Microsoft.PowerShell.ConsoleControl", true);
        }

        internal static ConsoleBinding Open() {
            foreach (var assembly in AppDomain.CurrentDomain.GetAssemblies()) {
                if (assembly.GetName().Name == "Microsoft.PowerShell.ConsoleHost") {
                    return new ConsoleBinding(assembly);
                }
            }

            throw new NotSupportedException("A PowerShell ConsoleHost is required.");
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool AttachConsole(int pid);

        [DllImport("kernel32.dll")]
        private static extern bool FreeConsole();

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetStdHandle(int kind, IntPtr handle);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetHandleInformation(IntPtr handle, int mask, int flags);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetConsoleMode(IntPtr handle, out uint mode);

        private static IntPtr OpenDevice(bool input, bool inherit) {
            var io = Engine.CreateFileW(input ? "CONIN$" : "CONOUT$", 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
            if (io == new IntPtr(-1) || (inherit && !SetHandleInformation(io, 1, 1))) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }

            return io;
        }

        private const BindingFlags StaticCache = BindingFlags.Static | BindingFlags.NonPublic;
        private const BindingFlags InstanceCache = BindingFlags.Instance | BindingFlags.NonPublic;

        private static void ClearConsoleCache(string name) {
            var field = typeof(Console).GetField(name, StaticCache);
            if (field == null || field.IsInitOnly) {
                throw new NotSupportedException("Unknown console cache layout.");
            }

            field.SetValue(null, null);
        }

        // Only the private, single-use worker is rebound. Let the runtime query the new handles.
        private static void RefreshStandardStreams(ConsoleTarget target) {
            bool legacy = typeof(Console).Assembly.GetName().Name == "mscorlib";
            string prefix = legacy ? "_" : "s_";
            foreach (string field in new[] { "in", "out", "error", "inputEncoding", "outputEncoding" }) {
                ClearConsoleCache(prefix + field);
            }

            if (legacy) {
                ClearConsoleCache("_consoleInputHandle");
                ClearConsoleCache("_consoleOutputHandle");
            }

            foreach (string stream in new[] { "In", "Out", "Err" }) {
                ClearConsoleCache(legacy ? "_std" + stream + "RedirectQueried" : "_isStd" + stream + "Redirected");
            }

            if (Console.IsInputRedirected == target.IsConsole(0) || Console.IsOutputRedirected == target.IsConsole(1) ||
                    Console.IsErrorRedirected == target.IsConsole(2)) {
                throw new IOException("Unable to reproduce standard handles.");
            }
        }

        private static Lazy<SafeFileHandle> HostDevice(Type control, string name) {
            var field = control.GetField(name, StaticCache);
            var cache = field == null ? null : field.GetValue(null) as Lazy<SafeFileHandle>;
            if (cache == null) {
                throw new NotSupportedException("Unsupported PowerShell console device cache.");
            }

            return cache;
        }

        private static void AttachHostDevices(Type control, int pid) {
            var keyboard = HostDevice(control, "_keyboardInputHandle");
            var screen = HostDevice(control, "_outputHandle");
            // Release the old devices before Windows can reuse their handle values.
            if (keyboard.IsValueCreated) {
                keyboard.Value.Dispose();
            }

            if (screen.IsValueCreated) {
                screen.Value.Dispose();
            }

            FreeConsole();
            if (pid <= 0 || !AttachConsole(pid)) {
                throw new Win32Exception(Marshal.GetLastWin32Error());
            }

            ReopenHostDevice(keyboard, true);
            ReopenHostDevice(screen, false);
        }

        private static void ReopenHostDevice(Lazy<SafeFileHandle> cache, bool input) {
            if (!cache.IsValueCreated) {
                return;
            }

            uint mode;
            var value = new SafeFileHandle(OpenDevice(input, false), true);
            var next = new Lazy<SafeFileHandle>(delegate { return value; });
            if (!GetConsoleMode(next.Value.DangerousGetHandle(), out mode)) {
                value.Dispose();
                throw new IOException("PowerShell console device is unavailable.");
            }

            var payload = cache.GetType().GetField("_value", InstanceCache) ??
                cache.GetType().GetField("m_boxed", InstanceCache);
            if (payload == null || payload.IsInitOnly) {
                value.Dispose();
                throw new NotSupportedException("Unsupported console device storage.");
            }

            payload.SetValue(cache, payload.GetValue(next));
            if (cache.Value != value) {
                throw new IOException("PowerShell console device was not refreshed.");
            }
        }

        private static PSHost GetConsoleHost(Assembly assembly) {
            var type = assembly.GetType("Microsoft.PowerShell.ConsoleHost", true);
            var property = type.GetProperty("SingletonInstance", StaticCache | BindingFlags.Public);
            var host = property == null ? null : property.GetValue(null, null) as PSHost;
            if (host == null) {
                throw new NotSupportedException("Cannot locate the PowerShell console host.");
            }

            return host;
        }

        private static void RestoreBreakHandler(PSHost host, Type control) {
            // AttachConsole clears the handler list. Reuse the delegate rooted by ConsoleHost.
            var field = host.GetType().GetField("breakHandlerGcHandle", InstanceCache);
            var add = control.GetMethod("AddBreakHandler", StaticCache | BindingFlags.Public);
            if (field == null || field.FieldType != typeof(GCHandle) || add == null) {
                throw new NotSupportedException("The console host cannot restore Ctrl+C.");
            }

            var handle = (GCHandle)field.GetValue(host);
            var handler = handle.IsAllocated ? handle.Target as Delegate : null;
            if (handler == null) {
                throw new NotSupportedException("The console interrupt handler is missing.");
            }

            add.Invoke(null, new object[] { handler });
        }

        private void RefreshConsoleHost(int pid, bool keyboard) {
            if (pid != 0) {
                AttachHostDevices(control, pid);
                RestoreBreakHandler(host, control);
            }

            if (keyboard) {
                var flag = host.UI.GetType().GetProperty("ReadFromStdin", InstanceCache | BindingFlags.Public);
                if (flag == null || flag.PropertyType != typeof(bool) || !flag.CanWrite) {
                    throw new NotSupportedException("Cannot refresh the PowerShell input mode.");
                }

                flag.SetValue(host.UI, false, null);
            }
        }

        internal void Attach(ConsoleTarget target) {
            const int standardInput = -10;
            RefreshConsoleHost(target.Client, target.IsConsole(0));
            for (int i = 0; i < ConsoleTarget.Streams; i++) {
                if (target.IsConsole(i) && !SetStdHandle(standardInput - i, OpenDevice(i == 0, true))) {
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                }
            }

            RefreshStandardStreams(target);
        }
    }
}
