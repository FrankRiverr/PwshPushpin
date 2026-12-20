using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Management.Automation;
using System.Reflection;

namespace PwshPushpin.Snapshot {
    public static partial class AssemblyState {
        private sealed class Loader {
            private readonly IDictionary files;
            private readonly Dictionary<string, object> contexts = new Dictionary<string, object>(IgnoreCase);
            private readonly HashSet<string> active = new HashSet<string>(IgnoreCase);
            internal readonly Hashtable Bound = new Hashtable(IgnoreCase);

            internal Loader(IDictionary files) {
                this.files = files;
            }

            private object LoadContext(string name, bool collectible) {
                if (name.Length == 0) {
                    return Default;
                }

                if (Alc == null) {
                    throw new InvalidDataException("Named load context needs PowerShell Core.");
                }

                object instance;
                if (!contexts.TryGetValue(name, out instance)) {
                    foreach (object c in (IEnumerable)Alc.GetProperty("All").GetValue(null, null)) {
                        if (Object.ReferenceEquals(c, Default) || !IgnoreCase.Equals(NameOf(c), name)) {
                            continue;
                        }

                        if (instance != null || c.GetType() != Alc || NameOf(c) != name) {
                            throw new InvalidDataException("Incompatible load context: " + name);
                        }

                        instance = c;
                    }

                    if (instance == null) {
                        instance = Activator.CreateInstance(Alc, new object[] { name, collectible });
                    }

                    contexts.Add(name, instance);
                }

                if (Collectible(instance) != collectible) {
                    throw new InvalidDataException("Load context mismatch: " + name);
                }

                return instance;
            }

            internal void Load(string key) {
                if (Bound.Contains(key)) {
                    return;
                }

                if (!files.Contains(key)) {
                    throw new InvalidDataException("Missing assembly record: " + key);
                }

                if (!active.Add(key)) {
                    return; // CLR can resolve circular file references after both are present.
                }

                var file = Map(files[key]);
                string name = Text(file["Name"]), path = Text(file["File"]), contextName = Text(file["Context"]);
                if (!Path.IsPathRooted(path) || !IgnoreCase.Equals(Path.GetExtension(path), ".dll")) {
                    throw new InvalidDataException("Expected a local managed DLL for " + name);
                }

                foreach (object dep in (IEnumerable)Raw(file["Dependencies"])) {
                    Load(Text(dep));
                }

                object context = LoadContext(contextName, (bool)Raw(file["Collectible"]));
                Assembly chosen = null;
                foreach (var a in AppDomain.CurrentDomain.GetAssemblies()) {
                    if (!IgnoreCase.Equals(a.GetName().Name, name) || !Object.ReferenceEquals(Context(a), context)) {
                        continue;
                    }

                    if (chosen != null) {
                        throw new InvalidDataException("Ambiguous loaded assembly: " + name);
                    }

                    chosen = a;
                }

                if (chosen == null) {
                    if (!File.Exists(path)) {
                        throw new FileNotFoundException("Missing managed assembly: " + name, path);
                    }

                    if (contextName.Length == 0) {
                        chosen = Assembly.LoadFrom(path);
                    } else {
                        chosen = (Assembly)Alc.GetMethod("LoadFromAssemblyPath").Invoke(context, new object[] { path });
                    }
                }

                // Check the actual instance returned by the loader, which can reuse an existing binding.
                if (!Object.ReferenceEquals(Context(chosen), context) || !IgnoreCase.Equals(FileOf(chosen), path) ||
                    !String.Equals(chosen.FullName, Text(file["Identity"]), StringComparison.Ordinal) ||
                    Id(chosen) != Text(file["Mvid"])) {
                    throw new InvalidDataException("Assembly binding conflict: " + name);
                }

                Bound.Add(key, chosen);
                active.Remove(key);
            }
        }

        public static Hashtable LoadFiles(IDictionary files) {
            var loader = new Loader(files);
            if (files == null || files.Count == 0) {
                return loader.Bound;
            }

            var names = new List<string>();
            foreach (string key in files.Keys) {
                names.Add(key);
            }

            names.Sort(StringComparer.Ordinal);

            foreach (string key in names) {
                loader.Load(key);
            }

            return loader.Bound;
        }

        public static void BindFields(IDictionary files, IDictionary bound) {
            if (files == null) {
                return;
            }

            foreach (string key in files.Keys) {
                var a = (Assembly)Raw(bound[key]);
                var types = Map(Map(files[key])["Fields"]);

                foreach (string type in types.Keys) {
                    var t = a.GetType(type, true, false);
                    var values = Map(types[type]);

                    foreach (string name in values.Keys) {
                        var f = t.GetField(name, PublicStatics);
                        if (!Supported(f)) {
                            throw new InvalidDataException("Unsupported static dependency: " + type + "::" + name);
                        }

                        f.SetValue(null, Raw(values[name]));
                    }
                }
            }
        }
    }
}
