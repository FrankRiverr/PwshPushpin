using System;
using System.Diagnostics;
using System.IO;

namespace PwshPushpin.Runtime {
    internal static class StartupClient {
        internal static int Execute(string operation) {
            string file = Path.Combine(AppContext.BaseDirectory, "Pushpin.Startup.exe");
            var start = new ProcessStartInfo(file) {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };

            start.ArgumentList.Add(operation);
            using var helper = Process.Start(start) ?? throw new IOException("Could not start login registration.");
            var output = helper.StandardOutput.ReadToEndAsync();
            var error = helper.StandardError.ReadToEndAsync();
            helper.WaitForExit();
            Console.Out.Write(output.GetAwaiter().GetResult());
            Console.Error.Write(error.GetAwaiter().GetResult());
            return helper.ExitCode;
        }
    }
}
