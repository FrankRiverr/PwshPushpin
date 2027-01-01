using System;

namespace PwshPushpin.Runtime {
    internal sealed class DemandStartup {
        private readonly ControllerPolicy policy;
        private readonly DemandConsent consent;

        internal DemandStartup(ControllerPolicy policy) {
            DesktopIdentity.Current.RequireInteractive();
            this.policy = policy;
            consent = policy.RequireConsentStore();
        }

        internal int Configure(ControllerOptions args) {
            var choice = args.Next() ?? "status";
            args.RequireEnd();
            switch (choice) {
                case "enable":
                    ServiceOptions.Parse(args, policy);
                    consent.Set(true, ControlProtocol.Digest);
                    break;
                case "disable":
                    consent.Set(false, ControlProtocol.Digest);
                    break;
                case "status":
                    break;
                default:
                    throw new ArgumentException("Use on-demand enable, disable or status.");
            }

            Console.WriteLine(consent.Enabled(ControlProtocol.Digest) ? "Enabled" : "Disabled");
            return 0;
        }

        internal int Serve(ControllerOptions args) {
            args.RequireEnd();
            if (!consent.Enabled(ControlProtocol.Digest)) {
                return 3;
            }

            policy.CheckFile(consent.FileName);
            return new ControlServer().Serve(ServiceOptions.Parse(args, policy));
        }
    }
}
