using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Principal;

namespace PwshPushpin.Registration {
    internal sealed class TaskRegistration {
        private const int Create = 2, Update = 4, InteractiveToken = 3, IncludeHidden = 1;
        private readonly Installation installation;
        private readonly dynamic folder;

        internal TaskRegistration(Installation location) {
            installation = location;
            dynamic scheduler = Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service", true));
            scheduler.Connect();
            folder = scheduler.GetFolder(@"\");
        }

        private static LoginTask Match(LoginTask desired, dynamic entry, bool migrate) {
            dynamic principal = entry.Definition.Principal;
            return desired.ReadOwned((string)entry.Xml, (int)principal.RunLevel, (int)principal.LogonType,
                (bool)entry.Enabled, migrate);
        }

        private LoginTask Find(LoginTask desired, bool migrate) {
            object entry;
            try {
                entry = folder.GetTask(desired.Name);
            } catch (COMException e) {
                if (e.ErrorCode != unchecked((int)0x80070002)) {
                    throw;
                }

                return null;
            } catch (FileNotFoundException) {
                return null;
            }

            var current = Match(desired, entry, migrate);
            if (current == null) {
                throw new InvalidOperationException("Another task owns " + desired.Name + ". It was left unchanged.");
            }

            return current;
        }

        private void Save(LoginTask task, bool replace) {
            string acl = "D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FA;;;" + task.Account + ")";
            folder.RegisterTask(task.Name, task.Definition(), replace ? Update : Create,
                task.Account, null, InteractiveToken, acl);
        }

        private void Remove(LoginTask task) {
            if (Find(task, false) != null) {
                folder.DeleteTask(task.Name, 0);
            }
        }

        internal void CheckAvailable(SecurityIdentifier account) {
            var desired = new LoginTask(installation, account, installation.ActionPath);
            Find(desired, true);
        }

        internal void ForUser(SecurityIdentifier account, string operation) {
            var desired = new LoginTask(installation, account, installation.ActionPath);
            var current = Find(desired, false);
            if (operation == "registration") {
                string status = current == null ? "Not registered." :
                    current.Enabled ? "Registered: " + current.Name : "Disabled: " + current.Name;
                Console.WriteLine(status);
                return;
            }

            if (operation == "unregister") {
                Remove(desired);
                Console.WriteLine("Logon registration removed.");
                return;
            }

            if (operation != "register") {
                throw new ArgumentException("Unknown registration operation.");
            }

            if (current == null || !current.Enabled) {
                Save(desired, current != null);
                var saved = Find(desired, false);
                if (saved == null || !saved.Enabled) {
                    throw new InvalidOperationException("The scheduler did not persist this registration.");
                }
            }

            Console.WriteLine("Registered: " + desired.Name);
        }

        private IEnumerable<LoginTask> Owned(bool migrate) {
            var tasks = new List<LoginTask>();
            foreach (dynamic entry in folder.GetTasks(IncludeHidden)) {
                string name = entry.Name;
                if (!name.StartsWith(installation.Prefix, StringComparison.Ordinal)) {
                    continue;
                }

                SecurityIdentifier account;
                try {
                    account = new SecurityIdentifier(name.Substring(installation.Prefix.Length));
                } catch (ArgumentException) {
                    continue;
                }

                if (!account.IsAccountSid()) {
                    continue;
                }

                var desired = new LoginTask(installation, account, installation.ActionPath);
                var existing = Match(desired, (object)entry, migrate);
                if (existing != null && existing.Name == name) {
                    tasks.Add(existing);
                }
            }

            return tasks;
        }

        internal void Commit(bool remove, SecurityIdentifier selected) {
            var undo = new Stack<Action>();
            try {
                foreach (var task in Owned(!remove)) {
                    if (remove) {
                        Remove(task);
                        undo.Push(delegate { Save(task, false); });
                    } else if (!installation.Matches(task.Path, false)) {
                        var updated = new LoginTask(installation, new SecurityIdentifier(task.Account),
                            installation.ActionPath, task.Enabled);
                        Save(updated, true);
                        undo.Push(delegate { Save(task, true); });
                    }
                }

                if (selected != null) {
                    ForUser(selected, "register");
                }
            } catch {
                while (undo.Count != 0) {
                    try {
                        undo.Pop()();
                    } catch (Exception ex) {
                        Console.Error.WriteLine("Could not restore a previous logon registration. " + ex.Message);
                    }
                }

                throw;
            }
        }
    }
}
