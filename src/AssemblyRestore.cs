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

            private static Assembly FindLoaded(string name, object context) {
                Assembly match = null;
                foreach (var assembly in AppDomain.CurrentDomain.GetAssemblies()) {
                    if (!IgnoreCase.Equals(assembly.GetName().Name, name) ||
                            !Object.ReferenceEquals(Context(assembly), context)) {
                        continue;
                    }

                    if (match != null) {
                        throw new InvalidDataException("Ambiguous loaded assembly: " + name);
                    }

                    match = assembly;
                }

                return match;
            }

            private static Assembly LoadFromFile(string path, string name, object context) {
                if (!File.Exists(path)) {
                    throw new FileNotFoundException("Missing managed assembly: " + name, path);
                }

                if (Object.ReferenceEquals(context, Default)) {
                    return Assembly.LoadFrom(path);
                }

                return (Assembly)Alc.GetMethod("LoadFromAssemblyPath").Invoke(context, new object[] { path });
            }

            private Assembly Bind(IDictionary file) {
                string name = Text(file["Name"]);
                string path = Text(file["File"]);
                if (!Path.IsPathRooted(path) || !IgnoreCase.Equals(Path.GetExtension(path), ".dll")) {
                    throw new InvalidDataException("Expected a local managed DLL for " + name);
                }

                foreach (object dependency in (IEnumerable)Raw(file["Dependencies"])) {
                    Load(Text(dependency));
                }

                object context = LoadContext(Text(file["Context"]), (bool)Raw(file["Collectible"]));
                var chosen = FindLoaded(name, context) ?? LoadFromFile(path, name, context);

                // The CLR can reuse an existing instance. Verify what it actually bound.
                if (!Object.ReferenceEquals(Context(chosen), context) || !IgnoreCase.Equals(FileOf(chosen), path) ||
                        !String.Equals(chosen.FullName, Text(file["Identity"]), StringComparison.Ordinal) ||
                        Id(chosen) != Text(file["Mvid"])) {
                    throw new InvalidDataException("Assembly binding conflict: " + name);
                }

                return chosen;
            }

            internal void Load(string key) {
                if (Bound.Contains(key)) {
                    return;
                }

                if (!files.Contains(key)) {
                    throw new InvalidDataException("Missing assembly record: " + key);
                }

                if (!active.Add(key)) {
                    // The CLR resolves circular references after both files have been loaded.
                    return;
                }

                try {
                    Bound.Add(key, Bind(Map(files[key])));
                } finally {
                    active.Remove(key);
                }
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
