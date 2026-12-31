using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Management.Automation;
using System.Reflection;

namespace PwshPushpin.Snapshot {
    // Built once against the Desktop reference assemblies. Core-only loader
    // APIs are used through reflection, without binding to a particular SDK.
    public static partial class AssemblyState {
        private static readonly Type Alc = typeof(object).Assembly.GetType("System.Runtime.Loader.AssemblyLoadContext");
        private static readonly object Default = Alc == null ? null : Alc.GetProperty("Default").GetValue(null, null);
        private static readonly MethodInfo ContextOf = Alc == null ? null : Alc.GetMethod("GetLoadContext");
        private const BindingFlags PublicStatics = BindingFlags.Public | BindingFlags.Static | BindingFlags.DeclaredOnly;
        private static readonly StringComparer IgnoreCase = StringComparer.OrdinalIgnoreCase;

        private static object Raw(object o) {
            var p = o as PSObject;
            return p == null ? o : p.BaseObject;
        }

        private static string Text(object o) {
            return (string)Raw(o);
        }

        private static IDictionary Map(object o) {
            return (IDictionary)Raw(o);
        }

        private static object Context(Assembly a) {
            return Alc == null ? null : ContextOf.Invoke(null, new object[] { a });
        }

        private static string NameOf(object context) {
            if (context == null || Object.ReferenceEquals(context, Default)) {
                return "";
            }

            return (string)Alc.GetProperty("Name").GetValue(context, null) ?? "";
        }

        private static bool Collectible(object context) {
            return context != null && (bool)Alc.GetProperty("IsCollectible").GetValue(context, null);
        }

        private static string Key(string context, string name) {
            return context.Length.ToString(System.Globalization.CultureInfo.InvariantCulture) + ":" + context + ":" + name;
        }

        private static bool Below(string file, string root) {
            return !String.IsNullOrEmpty(root) && file.StartsWith(root.TrimEnd('\\', '/') + "\\", StringComparison.OrdinalIgnoreCase);
        }

        private static string FileOf(Assembly a) {
            if (a.IsDynamic) {
                return "";
            }

            try {
                return a.Location ?? "";
            } catch (NotSupportedException) {
                return "";
            }
        }

        private static string Id(Assembly a) {
            return a.ManifestModule.ModuleVersionId.ToString("D");
        }

        private enum AssemblyKind {
            Dynamic, NoFile, Host, CustomLoader, File
        }

        private sealed class Entry {
            internal readonly Assembly Assembly;
            internal readonly string Name, File, Key, ContextName;
            internal readonly AssemblyKind Kind;
            internal readonly object Context;
            internal readonly bool DefaultContext;

            internal Entry(Assembly assembly, string psHome, string runtime) {
                Assembly = assembly;
                Name = assembly.GetName().Name;
                File = FileOf(assembly);
                Context = AssemblyState.Context(assembly);
                ContextName = NameOf(Context);
                DefaultContext = Object.ReferenceEquals(Context, Default);
                Key = AssemblyState.Key(ContextName, Name);
                Kind = Classify(psHome, runtime);
            }

            private AssemblyKind Classify(string psHome, string runtime) {
                if (Assembly.IsDynamic) {
                    return AssemblyKind.Dynamic;
                }

                if (File.Length == 0) {
                    return AssemblyKind.NoFile;
                }

                if (Assembly == typeof(AssemblyState).Assembly || Assembly.GlobalAssemblyCache ||
                        Name == "Pushpin.ScriptReader" || Below(File, psHome) || Below(File, runtime)) {
                    return AssemblyKind.Host;
                }

                if (!DefaultContext && (Context == null || Context.GetType() != Alc || ContextName.Length == 0)) {
                    return AssemblyKind.CustomLoader;
                }

                return AssemblyKind.File;
            }
        }

        private static List<Entry> Scan(string psHome) {
            var entries = new List<Entry>();
            string runtime = Path.GetDirectoryName(typeof(object).Assembly.Location);
            foreach (var assembly in AppDomain.CurrentDomain.GetAssemblies()) {
                if (!assembly.ReflectionOnly) {
                    entries.Add(new Entry(assembly, psHome, runtime));
                }
            }

            return entries;
        }

        // Inventory is an observation. Only the selected file graph is persisted.
        public static Hashtable Inspect(string psHome, bool native) {
            var managed = new List<Hashtable>();
            var images = new List<string>();
            var contexts = new List<object>();

            foreach (var e in Scan(psHome)) {
                var refs = new List<string>();
                if (!e.Assembly.IsDynamic) {
                    foreach (var dep in e.Assembly.GetReferencedAssemblies()) {
                        refs.Add(dep.FullName);
                    }
                }

                if (!contexts.Contains(e.Context)) {
                    contexts.Add(e.Context);
                }

                managed.Add(new Hashtable {
                    { "Name", e.Name },
                    { "Identity", e.Assembly.FullName },
                    { "File", e.File },
                    { "Kind", e.Kind.ToString() },
                    { "Context", e.DefaultContext ? (Alc == null ? "Framework" : "Default") : e.ContextName },
                    { "ContextId", contexts.IndexOf(e.Context) },
                    { "Collectible", Collectible(e.Context) },
                    { "Mvid", e.Assembly.IsDynamic ? "" : Id(e.Assembly) },
                    { "References", refs.ToArray() }
                });
            }

            if (native) {
                using (var p = Process.GetCurrentProcess()) {
                    foreach (ProcessModule m in p.Modules) {
                        images.Add(m.FileName);
                    }
                }
            }

            return new Hashtable { { "Managed", managed.ToArray() }, { "ProcessImages", images.ToArray() } };
        }

        // Limit static state to writable scalar fields on plain types. Do not
        // invoke property getters, static constructors or thread-specific data.
        private static bool Supported(FieldInfo f) {
            return f != null && f.IsPublic && f.IsStatic && !f.IsLiteral && !f.IsInitOnly &&
                f.DeclaringType.TypeInitializer == null && !f.DeclaringType.ContainsGenericParameters &&
                !f.IsDefined(typeof(ThreadStaticAttribute), false) && !f.IsDefined(typeof(ContextStaticAttribute), false) &&
                (f.FieldType == typeof(int) || f.FieldType == typeof(bool) || f.FieldType == typeof(string));
        }

        private static Hashtable FieldValues(Entry e, HashSet<string> reads, SortedSet<string> skipped) {
            var result = new Hashtable(StringComparer.Ordinal);
            Type[] types;

            try {
                types = e.Assembly.GetExportedTypes();
            } catch (ReflectionTypeLoadException ex) {
                throw new InvalidDataException("Cannot inspect exported types of " + e.Name, ex);
            }

            foreach (var t in types) {
                if (t.Assembly != e.Assembly || t.IsEnum || t.ContainsGenericParameters) {
                    continue;
                }

                var values = new Hashtable(StringComparer.Ordinal);
                foreach (var f in t.GetFields(PublicStatics)) {
                    if (f.IsLiteral) {
                        continue;
                    }

                    string label = t.FullName + "::" + f.Name;
                    if (!Supported(f)) {
                        if (reads.Contains(label) && !f.IsInitOnly) {
                            throw new InvalidDataException("Unsupported static dependency: " + label);
                        }

                        if (!f.IsInitOnly) {
                            skipped.Add(e.Name + "/" + label);
                        }

                        continue;
                    }

                    values.Add(f.Name, f.GetValue(null));
                }

                if (values.Count != 0) {
                    result.Add(t.FullName, values);
                }
            }

            return result;
        }

        private sealed class CaptureIndex {
            private readonly Dictionary<string, List<Entry>> byName = new Dictionary<string, List<Entry>>(IgnoreCase);
            private readonly Dictionary<string, object> contexts = new Dictionary<string, object>(IgnoreCase);
            private readonly HashSet<string> conflicts = new HashSet<string>(IgnoreCase);

            internal CaptureIndex(List<Entry> entries) {
                foreach (var entry in entries) {
                    List<Entry> group;
                    if (!byName.TryGetValue(entry.Name, out group)) {
                        group = new List<Entry>();
                        byName.Add(entry.Name, group);
                    }

                    group.Add(entry);
                    if (entry.DefaultContext) {
                        continue;
                    }

                    object known;
                    if (!contexts.TryGetValue(entry.ContextName, out known)) {
                        contexts.Add(entry.ContextName, entry.Context);
                    } else if (!Object.ReferenceEquals(known, entry.Context)) {
                        conflicts.Add(entry.ContextName);
                    }
                }
            }

            internal void RequireFile(Entry entry) {
                if (entry.Kind != AssemblyKind.File) {
                    throw new InvalidDataException("Unsupported assembly " + entry.Name + " (" + entry.Kind + ")");
                }

                if (!entry.DefaultContext && conflicts.Contains(entry.ContextName)) {
                    throw new InvalidDataException("Ambiguous load context: " + entry.ContextName);
                }

                foreach (var other in byName[entry.Name]) {
                    if (other != entry && other.DefaultContext == entry.DefaultContext && IgnoreCase.Equals(entry.Key, other.Key)) {
                        throw new InvalidDataException("Ambiguous assembly: " + entry.Name);
                    }
                }
            }

            // Only resolve references already loaded at capture time.
            internal Entry Resolve(Entry root, AssemblyName reference) {
                List<Entry> matches;
                if (!byName.TryGetValue(reference.Name, out matches)) {
                    return null;
                }

                Entry same = null, fallback = null;
                foreach (var entry in matches) {
                    if (entry.Kind == AssemblyKind.Host) {
                        continue;
                    }

                    if (Object.ReferenceEquals(entry.Context, root.Context)) {
                        if (same != null) {
                            throw new InvalidDataException("Ambiguous dependency: " + reference.Name);
                        }

                        same = entry;
                    } else if (entry.DefaultContext) {
                        fallback = entry;
                    }
                }

                return same ?? fallback;
            }
        }

        private sealed class CaptureSession {
            private static readonly char[] ComplexType = { '[', ']', '&', '*', ',' };
            private readonly HashSet<string> reads;
            private readonly HashSet<string> wanted;
            private readonly SortedSet<string> skipped = new SortedSet<string>(StringComparer.Ordinal);
            private readonly Queue<Entry> pending = new Queue<Entry>();
            private readonly HashSet<Entry> queued = new HashSet<Entry>();
            private readonly Hashtable files = new Hashtable(IgnoreCase);

            internal CaptureSession(string[] typeNames, string[] fieldReads) {
                reads = new HashSet<string>(fieldReads ?? new string[0], IgnoreCase);
                wanted = new HashSet<string>(typeNames ?? new string[0], IgnoreCase);
            }

            internal Hashtable Capture(string psHome, bool all) {
                if (all || wanted.Count != 0) {
                    var entries = Scan(psHome);
                    SelectRoots(entries, all);
                    if (pending.Count > 0) {
                        Traverse(new CaptureIndex(entries));
                    }
                }

                return new Hashtable {
                    { "Files", files },
                    { "Skipped", new List<string>(skipped).ToArray() }
                };
            }

            private void Enqueue(Entry entry) {
                if (queued.Add(entry)) {
                    pending.Enqueue(entry);
                }
            }

            private void SelectRoots(List<Entry> entries, bool all) {
                foreach (var entry in entries) {
                    if (entry.Kind == AssemblyKind.Host) {
                        continue;
                    }

                    if ((all && entry.Kind == AssemblyKind.File) || Matches(entry)) {
                        Enqueue(entry);
                    } else if (all) {
                        skipped.Add(entry.Name + "/" + entry.Kind);
                    }
                }
            }

            private bool Matches(Entry entry) {
                foreach (var name in wanted) {
                    if (String.IsNullOrEmpty(name) || name.IndexOfAny(ComplexType) >= 0) {
                        continue;
                    }

                    var type = entry.Assembly.GetType(name, false, true);
                    if (type != null && type.Assembly == entry.Assembly) {
                        return true;
                    }
                }

                return wanted.Count != 0 && entry.Kind == AssemblyKind.Dynamic &&
                    entry.Name == "PowerShell Class Assembly" && MatchesShortName(entry.Assembly);
            }

            // A script-defined class may have an ephemeral CLR namespace.
            private bool MatchesShortName(Assembly assembly) {
                Type[] types;
                try {
                    types = assembly.GetTypes();
                } catch (ReflectionTypeLoadException ex) {
                    types = ex.Types;
                }

                foreach (var type in types) {
                    if (type != null && wanted.Contains(type.Name)) {
                        return true;
                    }
                }

                return false;
            }

            private void Traverse(CaptureIndex index) {
                while (pending.Count != 0) {
                    var entry = pending.Dequeue();
                    index.RequireFile(entry);
                    var dependencies = new SortedSet<string>(StringComparer.Ordinal);
                    foreach (var reference in entry.Assembly.GetReferencedAssemblies()) {
                        var dependency = index.Resolve(entry, reference);
                        if (dependency == null) {
                            continue;
                        }

                        dependencies.Add(dependency.Key);
                        Enqueue(dependency);
                    }

                    files.Add(entry.Key, Record(entry, dependencies));
                }
            }

            private Hashtable Record(Entry entry, SortedSet<string> dependencies) {
                return new Hashtable {
                    { "Name", entry.Name },
                    { "File", entry.File },
                    { "Identity", entry.Assembly.FullName },
                    { "Mvid", Id(entry.Assembly) },
                    { "Context", entry.ContextName },
                    { "Collectible", Collectible(entry.Context) },
                    { "Dependencies", new List<string>(dependencies).ToArray() },
                    { "Fields", FieldValues(entry, reads, skipped) }
                };
            }
        }

        public static Hashtable Capture(string psHome, string[] typeNames, string[] fieldReads, bool all) {
            return new CaptureSession(typeNames, fieldReads).Capture(psHome, all);
        }
    }
}
