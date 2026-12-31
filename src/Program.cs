using System.Reflection;
using PwshPushpin.Runtime;

[assembly: AssemblyProduct("PwshPushpin")]
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]
[assembly: AssemblyInformationalVersion("PwshPushpin.Result/2")]

internal static class Program {
    // The embedded task is fixed. Main deliberately has no argument channel.
    private static int Main() {
        return TaskEntry.Execute(Assembly.GetEntryAssembly().Location, null);
    }
}
