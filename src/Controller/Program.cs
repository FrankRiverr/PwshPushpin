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
                    "status" => Status(options),
                    "on-demand" => new DemandStartup(ControllerPolicy.Current).Configure(options),
                    "serve-on-demand" => new DemandStartup(ControllerPolicy.Current).Serve(options),
                    "terminal" => new TerminalClient(new TerminalOptions(options, ControllerPolicy.Current), entered).Run(),
                    "start" or "serve" or "validate" => Service(options.Command, ServiceOptions.Parse(options, ControllerPolicy.Current)),
                    _ => SimpleCommand(options)
                };
            } catch (Exception ex) {
                Console.Error.WriteLine("Pushpin controller: " + ex.GetBaseException().Message);
                return 1;
            }
        }

        private static int Status(ControllerOptions options) {
            DesktopIdentity.Current.RequireInteractive();
            var flags = options.Flags("--scope");
            if (flags.TryGetValue("--scope", out var value) && value != "current") {
                throw new ArgumentException("Use status for visible pools or status --scope current for this desktop.");
            }

            return ControlClient.Status(includeLinked: value == null);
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

            DesktopIdentity.Current.RequireInteractive();
            options.Policy.CheckFile(Environment.ProcessPath);
            return command == "start" ? ControlClient.Start(options) : new ControlServer().Serve(options);
        }

        private static int SimpleCommand(ControllerOptions options) {
            options.RequireEnd();
            switch (options.Command) {
                case "help":
                    Help();
                    return 0;
                case "config-path":
                    Console.WriteLine(ControllerPolicy.Current.ConfigPath);
                    return 0;
                case "register":
                case "unregister":
                case "registration":
                    return StartupClient.Execute(options.Command);
                case "stop":
                    DesktopIdentity.Current.RequireInteractive();
                    return ControlClient.Stop();
                default:
                    throw new ArgumentException("Unknown controller command. Use help.");
            }
        }

        private static void Help() {
            Console.WriteLine("Pushpin.Controller start|serve [--config file.json]");
            Console.WriteLine("Pushpin.Controller start [both|pwsh|powershell] [idleSeconds] [absolutePwsh] [--slots N[,M]] [--fresh] [--group ID]");
            Console.WriteLine("Pushpin.Controller on-demand [enable | disable | status] (elevated MSI installation only)");
            Console.WriteLine("Pushpin.Controller config-path | validate [--config file.json]");
            Console.WriteLine("Pushpin.Controller run file.exe [--group ID | --cold]");
            Console.WriteLine("Pushpin.Controller terminal [--group ID] [--config file.json] [--cold] [--inherit] [--profile | --preset file.psd1] [--pwsh path] [--metrics]");
            Console.WriteLine("Pushpin.Controller status [--scope current] | stop | register | unregister | registration");
            Console.WriteLine("Start, stop and dispatch use the current desktop only. Elevated status includes the paired standard desktop.");
        }
    }
}
