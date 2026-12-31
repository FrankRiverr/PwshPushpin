namespace PwshPushpin {
    internal static class TaskLimits {
        internal const int MinimumImageBytes = 512;
        internal const int DigestBytes = 32;
        internal const int MaxPolicyBytes = 64 * 1024;
        internal const int MaxPackageBytes = 64 * 1024 * 1024;
        internal const int MaxDecoratorBytes = 16 * 1024 * 1024;
        internal const int MaxDecoratedBytes = MaxPackageBytes + MaxDecoratorBytes;
    }
}
