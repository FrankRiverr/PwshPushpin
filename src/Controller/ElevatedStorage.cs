using System;
using System.IO;
using System.Security.AccessControl;
using System.Security.Principal;

namespace PwshPushpin.Runtime {
    internal static class ElevatedStorage {
        private const FileSystemRights Mutable = FileSystemRights.Write | FileSystemRights.Delete |
            FileSystemRights.DeleteSubdirectoriesAndFiles | FileSystemRights.ChangePermissions | FileSystemRights.TakeOwnership;
        private static readonly Lazy<IdentityReference> installer = new(() =>
            new NTAccount("NT SERVICE", "TrustedInstaller").Translate(typeof(SecurityIdentifier)));

        internal static void CheckFile(string path) {
            var file = new FileInfo(path);
            var root = new DirectoryInfo(MachineLayout.ProgramFiles);
            if (!file.FullName.StartsWith(root.FullName + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) {
                throw new UnauthorizedAccessException("Elevated prewarm requires a protected installation and configuration under Program Files.");
            }

            for (var folder = file.Directory; folder != null; folder = folder.Parent) {
                Check(folder, folder.GetAccessControl());
                if (folder.FullName.Equals(root.FullName, StringComparison.OrdinalIgnoreCase)) {
                    break;
                }
            }

            Check(file, file.GetAccessControl());
        }

        private static bool Trusted(IdentityReference account) {
            return account is SecurityIdentifier sid && (sid.IsWellKnown(WellKnownSidType.LocalSystemSid) ||
                sid.IsWellKnown(WellKnownSidType.BuiltinAdministratorsSid) || sid.Equals(installer.Value));
        }

        private static void Check(FileSystemInfo item, FileSystemSecurity access) {
            if ((item.Attributes & FileAttributes.ReparsePoint) != 0 || !Trusted(access.GetOwner(typeof(SecurityIdentifier)))) {
                throw new UnauthorizedAccessException("Unexpected owner or linked elevated path: " + item.FullName);
            }

            foreach (FileSystemAccessRule rule in access.GetAccessRules(true, true, typeof(SecurityIdentifier))) {
                if (rule.AccessControlType == AccessControlType.Allow && (rule.FileSystemRights & Mutable) != 0 &&
                        !rule.PropagationFlags.HasFlag(PropagationFlags.InheritOnly) && !Trusted(rule.IdentityReference)) {
                    throw new UnauthorizedAccessException("An elevated path can be modified by another account: " + item.FullName);
                }
            }
        }
    }
}
