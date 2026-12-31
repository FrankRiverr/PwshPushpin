using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using PwshPushpin.Runtime;

public static class SlotTerminalProbe {
    public static double SourceUs;
    public static int Entries;
    public static bool FreshPath;
    public static bool OldEntryRemoved;
    public static bool FreshPathsAgree;

    public static string Fresh(string stale) {
        long t = Stopwatch.GetTimestamp();
        var env = TerminalEnvironment.Load(true);
        SourceUs = Stopwatch.GetElapsedTime(t).TotalMicroseconds;
        Entries = env.Count;
        string path = env["Path"];
        FreshPath = !path.Contains(stale, StringComparison.OrdinalIgnoreCase);
        OldEntryRemoved = !env.ContainsKey("PUSHPIN_CLIENT_ONLY");
        FreshPathsAgree = path == TerminalEnvironment.Load(true)["Path"];
        return path;
    }

    public static CleanStartupProbe.Result Observe(string file, string args, string cwd, bool freshDirect, bool profile) {
        IntPtr block = IntPtr.Zero;
        try {
            if (freshDirect) {
                var values = TerminalEnvironment.Load(true);
                var ordered = new SortedDictionary<string, string>(values, StringComparer.OrdinalIgnoreCase);
                var builder = new StringBuilder();
                foreach (var pair in ordered) {
                    builder.Append(pair.Key).Append('=').Append(pair.Value).Append('\0');
                }

                block = Marshal.StringToHGlobalUni(builder.ToString());
            }

            return CleanStartupProbe.Interactive(file, args, cwd, profile, 10500, "Z", "Z",
                null, null, null, null, null, null, block, 0);
        } finally {
            if (block != IntPtr.Zero) {
                Marshal.ZeroFreeGlobalAllocUnicode(block);
            }
        }
    }

    public static CleanStartupProbe.Result CancelAndExit(string file, string args, string cwd) {
        return CleanStartupProbe.Interactive(file, args, cwd, false, 12000,
            "[Console]::WriteLine(('BREAK_'+'READY')); Start-Sleep -Seconds 12\r", "BREAK_READY",
            null, null, null, null, (pid, send) => {
                Thread.Sleep(110);
                send("\u0003");
                Thread.Sleep(360);
                send("[Console]::WriteLine(('BREAK_'+'DONE')); exit 39\r");
            }, null, IntPtr.Zero, 5500);
    }

    public static CleanStartupProbe.Result RunFixture(string file, string args, string cwd) {
        return CleanStartupProbe.Interactive(file, args, cwd, false, 12500,
            ".\\Check.ps1; exit 37\r", "SLOT_RECEIVED", null, null, null, null, null, null, IntPtr.Zero, 6500);
    }
}

public sealed class SlotTerminalBatch : IDisposable {
    private readonly CountdownEvent entered;
    private readonly ManualResetEventSlim release = new ManualResetEventSlim(false);
    private readonly ManualResetEventSlim begin = new ManualResetEventSlim(false);
    public readonly Task<CleanStartupProbe.Result>[] Sessions;
    public readonly int[] Clients;

    public SlotTerminalBatch(string controller, string[] directories) : this(controller, directories, false, 0) {
    }

    public SlotTerminalBatch(string controller, string[] directories, bool synthetic, int delay) {
        int count = directories.Length;
        entered = new CountdownEvent(count);
        Sessions = new Task<CleanStartupProbe.Result>[count];
        Clients = new int[count];

        for (int i = 0; i < count; i++) {
            int slot = i;
            Sessions[slot] = Task.Factory.StartNew(() => {
                begin.Wait();
                string args = synthetic ? "terminal --inherit --refill-ms " + delay : "terminal";
                return CleanStartupProbe.Interactive(controller, args, directories[slot], false, 10000,
                    synthetic ? "Z" : "whoam\t", synthetic ? "Z" : "i.exe", pid => Clients[slot] = pid, null, null, null,
                    (pid, input) => {
                        entered.Signal();
                        if (!release.Wait(25000)) {
                            throw new TimeoutException("The observation window expired.");
                        }

                        if (synthetic) {
                            input("\bexit 47\r");
                        }
                    }, null, IntPtr.Zero, synthetic ? 5500 : 0);
            }, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
        }

        begin.Set();
    }

    public bool Wait() {
        return entered.Wait(12200);
    }

    public void Close() {
        release.Set();
        if (!Task.WaitAll(Sessions, 20000)) {
            throw new TimeoutException("The terminal fixtures did not close.");
        }
    }

    public void Dispose() {
        Close();
        begin.Dispose();
        release.Dispose();
        entered.Dispose();
    }
}
