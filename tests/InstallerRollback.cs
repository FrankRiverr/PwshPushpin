using Microsoft.Win32.SafeHandles;
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;

namespace PwshPushpin.Tests {
    public static class InstallerRollback {
        private const int NoUI = 2;
        private const int Rollback = 0;

        [DllImport("msi.dll", CharSet = CharSet.Unicode)]
        private static extern int MsiBeginTransaction(string name, int flags, out uint transaction,
            out SafeWaitHandle ownerChanged);

        [DllImport("msi.dll", CharSet = CharSet.Unicode)]
        private static extern int MsiInstallProduct(string path, string properties);

        [DllImport("msi.dll")]
        private static extern int MsiEndTransaction(int state);

        [DllImport("msi.dll")]
        private static extern int MsiSetInternalUI(int level, IntPtr window);

        [DllImport("msi.dll")]
        private static extern int MsiCloseHandle(uint handle);

        private static void Check(int status) {
            if (status != 0) {
                throw new Win32Exception(status);
            }
        }

        public static void Test(string package, string installedFile, bool remove) {
            if (File.Exists(installedFile) != remove) {
                throw new InvalidOperationException("Unexpected initial installation state.");
            }

            int previous = MsiSetInternalUI(NoUI, IntPtr.Zero);
            try {
                Check(MsiBeginTransaction("PwshPushpin rollback test", 0, out uint transaction, out var changed));
                using (changed) {
                    try {
                        var options = remove ? "REMOVE=ALL REBOOT=ReallySuppress" : "REBOOT=ReallySuppress";
                        Check(MsiInstallProduct(package, options));
                        if (File.Exists(installedFile) == remove) {
                            throw new InvalidOperationException("The transaction never reached the file changes.");
                        }
                    } finally {
                        int status = MsiEndTransaction(Rollback);
                        MsiCloseHandle(transaction);
                        Check(status);
                    }
                }
            } finally {
                MsiSetInternalUI(previous, IntPtr.Zero);
            }

            if (File.Exists(installedFile) != remove) {
                throw new InvalidOperationException("Rollback did not restore the installation state.");
            }
        }
    }
}
