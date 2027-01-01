using System;
using System.IO;
using System.Security.Principal;
using System.Text;

namespace PwshPushpin {
    // A marker contains only a product tag and a controller digest. Never read a command or path from it.
    internal sealed class DemandConsent {
        private const string Prefix = "Pushpin.OnDemand.";
        private const string Format = "PwshPushpin.OnDemand/1\n";
        private const int DigestLength = 64;
        private readonly string path;

        internal DemandConsent(string account) {
            var sid = new SecurityIdentifier(account);
            if (!sid.IsAccountSid()) {
                throw new InvalidOperationException("Use an interactive account for on-demand startup.");
            }

            path = Path.Combine(MachineLayout.Launchers, Prefix + sid.Value);
        }

        private static string Read(string file) {
            var info = new FileInfo(file);
            if (!info.Exists || (info.Attributes & FileAttributes.ReparsePoint) != 0 ||
                    info.Length != Format.Length + DigestLength) {
                return null;
            }

            string value = File.ReadAllText(file, Encoding.ASCII);
            if (!value.StartsWith(Format, StringComparison.Ordinal) || value.Length != Format.Length + DigestLength) {
                return null;
            }

            string digest = value.Substring(Format.Length);
            foreach (char c in digest) {
                if (!Uri.IsHexDigit(c)) {
                    return null;
                }
            }

            return digest;
        }

        internal bool Enabled(string digest) {
            return digest != null && Read(path) == digest;
        }

#if DESKTOP_CONTROLLER
        internal void Set(bool enable, string digest) {
            if (File.Exists(path)) {
                var value = Read(path);
                if (value == null || value != digest) {
                    throw new IOException("Unexpected on-demand marker. Review the installation before changing it.");
                }

                if (!enable) {
                    File.Delete(path);
                }

                return;
            }

            if (enable) {
                using var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                file.Write(Encoding.ASCII.GetBytes(Format + digest));
            }
        }

        internal string FileName => path;
#endif

#if SETUP
        internal static void RemoveOwned(string folder) {
            if (!String.Equals(folder, MachineLayout.Launchers, StringComparison.OrdinalIgnoreCase) || !Directory.Exists(folder)) {
                return;
            }

            foreach (var file in Directory.EnumerateFiles(folder, Prefix + "*")) {
                string name = Path.GetFileName(file);
                if (!name.StartsWith(Prefix, StringComparison.Ordinal)) {
                    continue;
                }

                try {
                    var marker = new DemandConsent(name.Substring(Prefix.Length));
                    if (marker.path == file && Read(file) != null) {
                        File.Delete(file);
                    }
                } catch (ArgumentException) {
                    // Unrecognized names belong to the user.
                } catch (InvalidOperationException) {
                    // Only account SIDs identify opt-ins.
                }
            }
        }
#endif
    }
}
