using System;
using System.Diagnostics;
using System.IO;

namespace PwshPushpin.Runtime {
    internal static class Program {
        private static int Main(string[] args) {
            try {
                long entered = Stopwatch.GetTimestamp();
                var options = new ControllerOptions(args);
                return options.Command switch {
                    "run" => RunTask(options),
                    "terminal" => new TerminalClient(new TerminalOptions(options), entered).Run(),
                    "start" or "serve" or "validate" => Service(options.Command, ServiceOptions.Parse(options)),
                    _ => SimpleCommand(options)
                };
            } catch (Exception ex) {
                Console.Error.WriteLine("Pushpin controller: " + ex.GetBaseException().Message);
                return 1;
            }
        }

        private static int RunTask(ControllerOptions args) {
            string file = args.Next() ?? throw new ArgumentException("Specify the path to a saved task.");
            string path = Path.GetFullPath(file);
            var flags = args.Flags("--group", "--cold");
            bool cold = flags.ContainsKey("--cold");
            if (cold && flags.ContainsKey("--group")) {
                throw new ArgumentException("Use --cold or --group.");
            }

            string group = flags.TryGetValue("--group", out string id) ? PrewarmGroup.Normalize(id) : null;
            return TaskEntry.Execute(path, group, cold);
        }

        private static int Service(string command, ServiceOptions options) {
            if (command == "validate") {
                Console.WriteLine("Valid configuration. Engine pools: " + options.Pools.Count);
                return 0;
            }

            RequireDesktop();
            return command == "start" ? ControlClient.Start(options) : new ControlServer().Serve(options);
        }

        private static int SimpleCommand(ControllerOptions options) {
            options.RequireEnd();
            switch (options.Command) {
                case "help":
                    Help();
                    return 0;
                case "config-path":
                    Console.WriteLine(PoolConfiguration.DefaultPath);
                    return 0;
                case "register":
                case "unregister":
                case "registration":
                    return StartupClient.Execute(options.Command);
                case "status":
                case "stop":
                    RequireDesktop();
                    var operation = options.Command == "stop" ? ControlOperation.Stop : ControlOperation.Status;
                    return ControlClient.Execute(operation);
                default:
                    throw new ArgumentException("Unknown controller command. Use help.");
            }
        }

        private static void RequireDesktop() {
            if (!DesktopIdentity.Current.Available) {
                throw new InvalidOperationException("Use a standard non-elevated desktop session.");
            }
        }

        private static void Help() {
            Console.WriteLine("Pushpin.Controller start|serve [--config file.json]");
            Console.WriteLine("Pushpin.Controller start [both|pwsh|powershell] [idleSeconds] [absolutePwsh] [--slots N[,M]] [--fresh] [--group ID]");
            Console.WriteLine("Pushpin.Controller config-path | validate [--config file.json]");
            Console.WriteLine("Pushpin.Controller run file.exe [--group ID | --cold]");
            Console.WriteLine("Pushpin.Controller terminal [--group ID] [--config file.json] [--cold] [--inherit] [--profile | --preset file.psd1] [--pwsh path] [--metrics]");
            Console.WriteLine("Pushpin.Controller status | stop | register | unregister | registration");
        }
    }
}
