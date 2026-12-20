using System;
using System.IO;
using System.Text;
using System.Reflection;
using PwshPushpin.Runtime;

[assembly: AssemblyProduct("PwshPushpin")]
[assembly: System.Runtime.Versioning.SupportedOSPlatform("windows")]
[assembly: AssemblyInformationalVersion("PwshPushpin.Result/2")]

internal static class Program {
    // The embedded task is fixed. Main deliberately has no argument channel.
    private static int Main() {
        string path = Environment.ProcessPath;
        bool redirected = WindowsConsole.Redirected(-11);
        bool capture = false;
        Stream target = null;
        Package package = null;
        Receipt result;

        try {
            package = Package.ForLaunch(path);
            string mode = package.WindowMode;
            bool interactive = LaunchPlan.IsInteractive(mode);
            capture = redirected && package.Data.OutputMode == "Result";
            if (capture) {
                target = Console.OpenStandardOutput();
            }

            if (mode == "Current" || (mode == "Auto" && !redirected)) {
                WindowsConsole.AttachParent();
            }

            if (redirected && mode == "Current") {
                WindowsConsole.ConnectDisplay();
            }

            bool objects = redirected && !interactive && package.Data.OutputMode == "Object";
            result = RuntimeHost.Run(package, mode, package.KeepOpen, capture, null, false, objects);
        } catch (Exception ex) {
            result = new Receipt { Code = 1, Message = ex.Message, Mode = "Unknown" };
        }

        if (!capture) {
            if (result.Message != null) {
                Console.Error.WriteLine("Pushpin: " + result.Message);
            }

            return result.Code;
        }

        try {
            string xml = ReportWriter.Compose(result, package, path);
            byte[] bytes = Encoding.ASCII.GetBytes("#< CLIXML\r\n" + xml + "\r\n");

            target.Write(bytes, 0, bytes.Length);
            target.Flush();
            return result.Code;
        } catch (Exception ex) {
            Console.Error.WriteLine("Pushpin: " + ex.Message);
            return 1;
        }
    }
}
