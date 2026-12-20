// Drive only our child ConPTY, never a physical keyboard or an existing window.
public sealed class TerminalPlan {
    private readonly object mutex = new object();
    private string latest = "";
    private readonly string[] waits, keys;
    private readonly int timeout;
    public string Failure;
    public int Sent;
    public TerminalPlan(string[] waits, string[] keys, int timeout) {
        this.waits = waits;
        this.keys = keys;
        this.timeout = timeout;
    }

    void Observe(string screen) {
        lock (mutex) {
            latest = screen;
            Monitor.PulseAll(mutex);
        }
    }

    void Drive(int pid, Action<string> send) {
        int from = 0;
        for (int i = 0; i < waits.Length; ++i) {
            var sw = Stopwatch.StartNew();
            if (waits[i].Length > 0) {
                lock (mutex) {
                    int at;

                    while ((at = latest.IndexOf(waits[i], Math.Min(from, latest.Length), StringComparison.Ordinal)) < 0) {
                        if (sw.ElapsedMilliseconds >= timeout) {
                            Failure = "step " + i + " waiting for " + waits[i];
                            return;
                        }

                        Monitor.Wait(mutex, 50);
                    }

                    from = at + waits[i].Length;
                }
            }

            Thread.Sleep(65);
            if (keys[i].Length > 0) {
                send(keys[i]);
                Sent++;
            }
        }

        Thread.Sleep(90);
    }

    public CleanStartupProbe.Result Start(string engine, string args, string cwd, bool posh) {
        return CleanStartupProbe.Interactive(engine, args, cwd, posh, timeout, null, null, null, null, null, null, Drive, Observe);
    }
}
