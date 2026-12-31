using System;
using System.Runtime.InteropServices;

public static class DesktopConsoleProbe {
    [DllImport("kernel32.dll")]
    private static extern uint GetConsoleCP();

    [DllImport("kernel32.dll")]
    private static extern uint GetConsoleOutputCP();

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetStdHandle(int kind);

    [DllImport("kernel32.dll")]
    private static extern bool GetConsoleMode(IntPtr input, out uint mode);

    public static string State() {
        uint input, output;
        if (!GetConsoleMode(GetStdHandle(-10), out input) || !GetConsoleMode(GetStdHandle(-11), out output)) {
            throw new InvalidOperationException("A local console is required for this observation.");
        }

        return String.Join("/", GetConsoleCP(), GetConsoleOutputCP(), input, output);
    }
}
