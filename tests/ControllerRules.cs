using System;
using System.IO;
using System.Linq;
using PwshPushpin.Runtime;

namespace PwshPushpin.Tests {
    internal sealed class ControllerRules {
        private const DesktopAccess Admin = DesktopAccess.Interactive | DesktopAccess.Administrator | DesktopAccess.Elevated;
        private readonly DesktopScope standard = Standard();
        private readonly DesktopScope elevated = Elevated();
        private int checks;

        private static DesktopScope Standard(string user = "account", int session = 3, long logon = 17,
                TokenElevationKind type = TokenElevationKind.Limited) {
            return new DesktopScope(user, session, logon, 0x2000, type, DesktopAccess.Interactive, null);
        }

        private static DesktopScope Elevated(string rights = "enabled", TokenElevationKind type = TokenElevationKind.Full) {
            return new DesktopScope("account", 3, 19, 0x3000, type, Admin, rights);
        }

        private void Check(bool condition, string name) {
            if (!condition) {
                throw new InvalidOperationException("Failed " + name + ".");
            }

            ++checks;
        }

        private void Refuse<T>(Action action, string name) where T : Exception {
            try {
                action();
            } catch (T) {
                ++checks;
                return;
            }

            throw new InvalidOperationException("Expected refusal for " + name + ".");
        }

        private void Identities() {
            Check(standard.SameAs(Standard()), "equivalent standard sessions");
            Check(elevated.SameAs(Elevated()), "equivalent elevated sessions");
            Check(!standard.SameAs(elevated) && !elevated.SameAs(standard), "symmetric isolation");
            Check(!elevated.SameAs(Elevated("disabled")), "different elevated privilege states");
            Check(!standard.SameAs(Standard(type: TokenElevationKind.Default)), "different elevation types");
            Check(!standard.SameAs(null), "absent peer");
            Check(standard.ControlKey != elevated.ControlKey, "control isolation");
            Check(standard.Key("pwsh.exe") != standard.Key("powershell.exe"), "engine isolation");
            Check(standard.Key("PWSH.EXE") == standard.Key("pwsh.exe"), "case insensitive engine key");

            foreach (var peer in new[] { Standard("other"), Standard(session: 4), Standard(logon: 18) }) {
                Check(!standard.SameAs(peer) && standard.ControlKey != peer.ControlKey, "account, session or sign-in changed");
            }

            Check(elevated.CanPairWith(standard), "split-token status candidate");
            Check(!elevated.CanPairWith(Standard("other")), "other account");
            Check(!elevated.CanPairWith(Standard(session: 2)), "other interactive session");
            Check(!standard.CanPairWith(elevated), "no upward observation");
            Check(!elevated.CanPairWith(Standard(type: TokenElevationKind.Default)), "unpaired standard token");
            Check(!Elevated(type: TokenElevationKind.Default).CanPairWith(standard), "unpaired administrator token");
            Check(!Elevated(null).Available, "missing privileges");
            Check(!Elevated(type: TokenElevationKind.Limited).Available, "limited administrator token");
            Check(!Standard(type: TokenElevationKind.Full).Available, "full standard token");
            Check(!Standard(session: 0).Available, "session zero");
            foreach (var membership in new[] { DesktopAccess.None, DesktopAccess.Elevated,
                    DesktopAccess.Interactive | DesktopAccess.Elevated, DesktopAccess.Interactive | DesktopAccess.Administrator }) {
                var invalid = new DesktopScope("account", 1, 17, 0x3000, TokenElevationKind.Full, membership, "rights");
                Check(!invalid.Available, "incomplete administrator membership");
            }

            var unsupported = new DesktopScope("account", 0, 17, 0x1000, TokenElevationKind.Default, DesktopAccess.Interactive, null);
            Check(!unsupported.Available && !unsupported.SameAs(unsupported), "unsupported desktop");
            Refuse<InvalidOperationException>(() => unsupported.Key("pwsh.exe"), "unsupported endpoint");
        }

        private void Configuration() {
            var ordinary = new ControllerPolicy(standard);
            var admin = new ControllerPolicy(elevated);
            Check(ordinary.ConfigPath != admin.ConfigPath, "separate configuration files");
            Check(ordinary.WorkerRoot != admin.WorkerRoot, "separate worker roots");
            Check(ordinary.ResolveFresh(null) && !admin.ResolveFresh(null), "default environments");
            Check(ordinary.ResolveFresh(true) && !ordinary.ResolveFresh(false), "explicit standard environment");
            Check(!admin.ResolveFresh(false), "explicit administrator inheritance");
            Check(ordinary.IdleTimeout(0) == 0 && admin.IdleTimeout(0) == 600, "idle defaults");
            Check(ordinary.IdleTimeout(12) == 12 && admin.IdleTimeout(12) == 12, "explicit idle timeout");
            ordinary.CheckPreload(true, "editor.psd1");
            admin.CheckPreload(false, null);
            Refuse<ArgumentException>(() => admin.CheckPreload(true, null), "elevated editor");
            Refuse<ArgumentException>(() => admin.CheckPreload(false, "editor.psd1"), "elevated preset");
            Refuse<ArgumentException>(() => admin.ResolveFresh(true), "elevated fresh environment");
            Refuse<InvalidOperationException>(() => ordinary.RequireConsentStore(), "standard activation consent");

            var explicitPool = ServiceOptions.Parse(new ControllerOptions(new[] { "start", "powershell" }), ordinary);
            Check(explicitPool.Pools.Count == 1 && !explicitPool.Pools[0].Fresh, "inline options still inherit");
            var fresh = ServiceOptions.Parse(new ControllerOptions(new[] { "start", "powershell", "--fresh" }), ordinary);
            Check(fresh.Pools[0].Fresh && fresh.ServeArguments.EndsWith(" --fresh", StringComparison.Ordinal),
                "explicit fresh setting reaches server");
            var split = ServiceOptions.Parse(new ControllerOptions(new[] { "start", "powershell", "--slots", "3" }), admin);
            Check(split.Pools[0].Capacity == 3 && split.IdleSeconds == 600, "elevated inline pool");
            Refuse<ArgumentException>(() => ServiceOptions.Parse(
                new ControllerOptions(new[] { "validate", "powershell", "--fresh" }), admin), "elevated inline options");
        }

        private void Eligibility() {
            var task = new TaskData();
            Check(DesktopRequest.Restriction(task, "Auto", false, false) == null, "auto task");
            Check(DesktopRequest.Restriction(task, "Hidden", false, false) == null, "hidden task");
            Check(DesktopRequest.Restriction(task, "Current", false, false) != null, "interactive output");
            Check(DesktopRequest.Restriction(task, "NewConsole", true, false) != null, "retained shell");
            Check(DesktopRequest.Restriction(task, "Auto", false, true) != null, "redirected object stream");
            task.LoadProfile = true;
            Check(DesktopRequest.Restriction(task, "Auto", false, false) != null, "profile task");
            task.LoadProfile = false;
            task.Administrator = true;
            Check(DesktopRequest.Restriction(task, "Auto", false, false) != null, "administrator manifest");
        }

        private void Reports() {
            const string heading = "Engine,State,Scope\r\n";
            const string row = "pwsh,Ready,Standard";
            const string lower = heading + row;
            const string upper = heading + "powershell,Ready,Elevated";
            Check(PoolStatus.Combine(upper, null) == upper && PoolStatus.Combine(null, lower) == lower,
                "one available controller");
            Refuse<InvalidOperationException>(() => PoolStatus.Combine(lower, lower), "unexpected current scope");
            Refuse<InvalidOperationException>(() => PoolStatus.Combine(null, "Engine,State\r\npwsh,Ready"), "missing scope");
            Refuse<InvalidOperationException>(() => PoolStatus.Combine(null, "Scope,scope\r\nStandard,Standard"), "duplicate scope");
            Check(PoolStatus.Combine(upper, lower) == upper + Environment.NewLine + row, "one header for both scopes");
            Refuse<InvalidOperationException>(() => PoolStatus.Combine(upper, upper), "unexpected linked scope");
            Refuse<InvalidOperationException>(() => PoolStatus.Combine(null, lower + "\r\npowershell,Ready"), "short linked row");
            Refuse<InvalidOperationException>(() => PoolStatus.Combine(upper, "Engine,Scope\r\npwsh,Standard"), "header mismatch");
        }

        private void Readiness() {
            var policy = new ControllerPolicy(standard);
            var config = ServiceOptions.Parse(new ControllerOptions(new[] { "start", "powershell", "60" }), policy);
            string spec = config.Pools.Single().Identity;
            const string header = "Scope,Spec,IdleSeconds,State\r\n";
            string ready = header + $"Standard,{spec},60,Ready";
            PoolReadiness Read(string report) => PoolStatus.CheckActive(report, config);

            Check(Read(ready) == new PoolReadiness(false, false), "active pool");
            Check(Read(ready.Replace("Ready", "Starting")) == new PoolReadiness(true, false), "startup in progress");
            Check(Read(ready.Replace("Ready", "Failed")) == new PoolReadiness(false, true), "failed pool");
            Refuse<InvalidOperationException>(() => Read(ready.Replace("Standard", "Elevated")), "active scope mismatch");
            Refuse<InvalidOperationException>(() => Read(ready.Replace(",60,", ",61,")), "timeout mismatch");
            Refuse<InvalidOperationException>(() => Read(ready.Replace("Ready", "Unknown")), "unknown state");
            Refuse<InvalidOperationException>(() => Read(ready.Replace("Ready", "1")), "numeric state");
            Refuse<InvalidOperationException>(() => Read(ready.Replace("Spec", "Other")), "missing identifier");
            Refuse<InvalidOperationException>(() => Read(ready + $"\r\nStandard,{spec},60,Ready"), "duplicate pool");
            Refuse<InvalidOperationException>(() => Read(header.TrimEnd()), "missing status rows");
        }

        private void Catalog() {
            var user = new TemplateDefinition("sample", TemplateRole.User, 0, "current", "first", "prior");
            var shared = new TemplateDefinition("shared", TemplateRole.SharedLayer, 0, "current-shared", null, "prior-shared");
            var legacy = new TemplateDefinition("compat", TemplateRole.PublishedLayer, 0, "current-compat", null, "prior-compat");
            var bases = user.Versions(user.CurrentId).ToArray();
            var layers = shared.Versions(shared.CurrentId).Concat(legacy.Versions(legacy.CurrentId)).ToArray();
            Check(bases.Length == 3 && layers.Length == 4, "preserve release gaps");
            Check(bases[2].Current && !bases[1].Current && !bases[0].Current, "identify current generation");
            var expected = new[] {
                new[] { "prior-compat", "current-compat" },
                new[] { "prior-shared", "current-compat" },
                new[] { "current-shared" }
            };

            for (int i = 0; i < bases.Length; ++i) {
                foreach (var layer in layers) {
                    Check(bases[i].Accepts(layer) == expected[i].Contains(layer.Id), "layer compatibility " + layer.Id);
                }
            }

            var admin = new TemplateDefinition("admin", TemplateRole.Admin, 0, "admin", "first", "prior");
            Check(!admin.Versions(admin.CurrentId).Any(version => layers.Any(version.Accepts)), "administrator layers");
        }

        private static void Main() {
            var tests = new ControllerRules();
            tests.Identities();
            tests.Configuration();
            tests.Eligibility();
            tests.Reports();
            tests.Readiness();
            tests.Catalog();
            Console.WriteLine($"PASS {tests.checks} controller and launcher policy checks.");
        }
    }
}
