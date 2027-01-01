using System;
using System.Globalization;
using System.IO;

namespace PwshPushpin.Runtime {
    internal enum DesktopLevel {
        Unsupported, Standard, Elevated
    }

    internal enum TokenElevationKind {
        Default = 1, Full = 2, Limited = 3
    }

    [Flags]
    internal enum DesktopAccess {
        None = 0, Interactive = 1, Administrator = 2, Elevated = 4
    }

    internal sealed class DesktopScope {
        private const int MediumIntegrity = 0x2000, HighIntegrity = 0x3000;
        private const DesktopAccess ElevatedAccess = DesktopAccess.Interactive | DesktopAccess.Administrator | DesktopAccess.Elevated;

        internal readonly string User;
        internal readonly int Session;
        internal readonly long Logon;
        internal readonly int Integrity;
        internal readonly TokenElevationKind ElevationType;
        internal readonly DesktopLevel Level;
        private readonly string privileges;

        internal DesktopScope(string user, int session, long logon, int integrity, TokenElevationKind elevationType,
                DesktopAccess access, string privileges) {
            User = user;
            Session = session;
            Logon = logon;
            Integrity = integrity;
            ElevationType = elevationType;
            this.privileges = privileges;
            Level = Classify(access);
        }

        private DesktopLevel Classify(DesktopAccess access) {
            if (Session <= 0 || String.IsNullOrEmpty(User)) {
                return DesktopLevel.Unsupported;
            }

            if (access == DesktopAccess.Interactive && Integrity == MediumIntegrity &&
                    (ElevationType == TokenElevationKind.Default || ElevationType == TokenElevationKind.Limited)) {
                return DesktopLevel.Standard;
            }

            if (access == ElevatedAccess && Integrity == HighIntegrity && privileges != null &&
                    (ElevationType == TokenElevationKind.Default || ElevationType == TokenElevationKind.Full)) {
                return DesktopLevel.Elevated;
            }

            return DesktopLevel.Unsupported;
        }

        internal bool Available {
            get { return Level != DesktopLevel.Unsupported; }
        }

        internal bool SameAs(DesktopScope other) {
            return Available && other != null && Level == other.Level && User == other.User &&
                Session == other.Session && Logon == other.Logon && Integrity == other.Integrity &&
                ElevationType == other.ElevationType && privileges == other.privileges;
        }

        internal bool CanHaveLinkedStandard {
            get { return Level == DesktopLevel.Elevated && ElevationType == TokenElevationKind.Full; }
        }

        internal bool CanPairWith(DesktopScope other) {
            return CanHaveLinkedStandard && other != null && other.Level == DesktopLevel.Standard &&
                other.ElevationType == TokenElevationKind.Limited &&
                other.User == User && other.Session == Session;
        }

        internal string ControlKey {
            get { return Key("control"); }
        }

        internal string Key(string engine) {
            if (!Available) {
                throw new InvalidOperationException("An interactive standard or elevated desktop is required.");
            }

            return String.Format(CultureInfo.InvariantCulture, "Pushpin.Desktop.v{0}.{1}.{2}.{3:X16}.{4}.{5:X}.{6}.{7}",
                PrewarmWire.Version, User, Session, Logon, Level, Integrity, (int)ElevationType,
                Path.GetFileName(engine).ToLowerInvariant());
        }
    }
}
