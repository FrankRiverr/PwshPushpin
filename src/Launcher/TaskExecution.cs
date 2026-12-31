using System;

namespace PwshPushpin.Runtime {
    internal interface IStarter {
        void Execute(LaunchPlan plan, Receipt result);
    }

    internal sealed class StandaloneStarter : IStarter {
        public void Execute(LaunchPlan plan, Receipt result) {
            using (var session = new SessionDirectory(runners: plan.Package.Runners)) {
                session.Prepare(plan);
                var info = plan.CreateStartInfo(session.Root);

                using (var child = WindowsConsole.Start(info, plan.Mode)) {
                    RuntimeHost.RunChild(child, plan, session, result);
                    RuntimeHost.Finish(child, plan, session, result);
                }
            }
        }
    }

#if !STANDARD_PUSHPIN
    internal abstract class StarterDecorator : IStarter {
        private readonly IStarter inner;

        protected StarterDecorator(IStarter inner) {
            if (inner == null) {
                throw new ArgumentNullException("inner");
            }

            this.inner = inner;
        }

        public virtual void Execute(LaunchPlan plan, Receipt result) {
            inner.Execute(plan, result);
        }
    }

    internal interface IPrewarmDispatcher {
        bool TryExecute(LaunchPlan plan, Receipt result);
    }

    internal sealed class PrewarmDecorator : StarterDecorator {
        private readonly IPrewarmDispatcher dispatcher;

        internal PrewarmDecorator(IStarter inner, IPrewarmDispatcher dispatcher) : base(inner) {
            if (dispatcher == null) {
                throw new ArgumentNullException("dispatcher");
            }

            this.dispatcher = dispatcher;
        }

        public override void Execute(LaunchPlan plan, Receipt result) {
            // Only a pre-commit refusal permits ordinary execution. Propagate delivery failures.
            if (!dispatcher.TryExecute(plan, result)) {
                base.Execute(plan, result);
            }
        }
    }
#endif
}
