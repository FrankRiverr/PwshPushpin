using System;
using System.IO;
using System.Runtime.InteropServices;

public static class WarmHandles {
    [DllImport("kernel32.dll")] private static extern IntPtr GetStdHandle(int id);
    [DllImport("kernel32.dll")] private static extern uint GetFileType(IntPtr handle);
    [DllImport("kernel32.dll")] private static extern bool GetConsoleMode(IntPtr handle, out uint mode);

    public static string Describe() {
        string report = "";
        foreach (int id in new[] { -10, -11, -12 }) {
            var h = GetStdHandle(id);
            uint mode;
            report += " " + id + "=" + (h == IntPtr.Zero ? "null" : h == new IntPtr(-1) ? "absent" :
                GetFileType(h).ToString() + (GetConsoleMode(h, out mode) ? "Console" : ""));
        }

        return report;
    }

    public static void Main() {
        Console.WriteLine(Describe());
    }
}
