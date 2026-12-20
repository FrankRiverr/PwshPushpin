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

        private sealed class Entry {
            internal Assembly Assembly;
            internal string Name, File, Key, Kind, ContextName;
            internal object Context;
            internal bool DefaultContext;
        }

        private static List<Entry> Scan(string psHome) {
            var entries = new List<Entry>();
            string runtime = Path.GetDirectoryName(typeof(object).Assembly.Location);

            foreach (var a in AppDomain.CurrentDomain.GetAssemblies()) {
                if (a.ReflectionOnly) {
                    continue;
                }

                var e = new Entry { Assembly = a, Name = a.GetName().Name, File = FileOf(a), Context = Context(a) };

                e.ContextName = NameOf(e.Context);
                e.DefaultContext = Object.ReferenceEquals(e.Context, Default);
                e.Key = Key(e.ContextName, e.Name);
                if (a.IsDynamic) {
                    e.Kind = "Dynamic";
                } else if (e.File.Length == 0) {
                    e.Kind = "NoFile";
                } else if (a == typeof(AssemblyState).Assembly || a.GlobalAssemblyCache ||
                           e.Name == "Pushpin.ScriptReader" ||
                           Below(e.File, psHome) || Below(e.File, runtime)) {
                    e.Kind = "Host";
                } else if (!e.DefaultContext && (e.Context == null || e.Context.GetType() != Alc ||
                           e.ContextName.Length == 0)) {
                    e.Kind = "CustomLoader";
                } else {
                    e.Kind = "File";
                }

                entries.Add(e);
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
                    { "Kind", e.Kind },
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

        // Resolve only references that were loaded at the capture point.
        // Do not resolve missing names by importing a module or running a task.
        private static Entry ResolveReference(Entry root, AssemblyName reference, List<Entry> entries) {
            Entry same = null, fallback = null;

            foreach (var e in entries) {
                if (e.Kind == "Host" || !IgnoreCase.Equals(e.Name, reference.Name)) {
                    continue;
                }

                if (Object.ReferenceEquals(e.Context, root.Context)) {
                    if (same != null) {
                        throw new InvalidDataException("Ambiguous dependency: " + reference.Name);
                    }

                    same = e;
                } else if (e.DefaultContext) {
                    fallback = e;
                }
            }

            return same ?? fallback;
        }

        public static Hashtable Capture(string psHome, string[] typeNames, string[] fieldReads, bool all) {
            var files = new Hashtable(IgnoreCase);
            var skipped = new SortedSet<string>(StringComparer.Ordinal);
            var reads = new HashSet<string>(fieldReads ?? new string[0], IgnoreCase);
            var result = new Hashtable { { "Files", files }, { "Skipped", new string[0] } };

            if (!all && (typeNames == null || typeNames.Length == 0)) {
                return result;
            }

            var entries = Scan(psHome);
            var pending = new Queue<Entry>();
            var seen = new HashSet<Entry>();
            var wanted = new HashSet<string>(typeNames ?? new string[0], IgnoreCase);
            foreach (var e in entries) {
                if (e.Kind == "Host") {
                    continue;
                }

                bool needed = false;
                foreach (var name in wanted) {
                    if (String.IsNullOrEmpty(name) || name.IndexOfAny(new char[] { '[', ']', '&', '*', ',' }) >= 0) {
                        continue;
                    }

                    var t = e.Assembly.GetType(name, false, true);
                    if (t != null && t.Assembly == e.Assembly) {
                        needed = true;
                        break;
                    }
                }

                // PowerShell can put a script-defined class under an ephemeral
                // CLR namespace. A caller still refers to its short name.
                if (!needed && wanted.Count > 0 && e.Kind == "Dynamic" && e.Name == "PowerShell Class Assembly") {
                    Type[] types;

                    try {
                        types = e.Assembly.GetTypes();
                    } catch (ReflectionTypeLoadException ex) {
                        types = ex.Types;
                    }

                    foreach (var t in types) {
                        if (t != null && wanted.Contains(t.Name)) {
                            needed = true;
                            break;
                        }
                    }
                }

                if (needed || (all && e.Kind == "File")) {
                    pending.Enqueue(e);
                } else if (all && e.Kind != "File") {
                    skipped.Add(e.Name + "/" + e.Kind);
                }
            }

            while (pending.Count != 0) {
                var e = pending.Dequeue();
                if (!seen.Add(e)) {
                    continue;
                }

                if (e.Kind != "File") {
                    throw new InvalidDataException("Unsupported assembly " + e.Name + " (" + e.Kind + ")");
                }

                foreach (var other in entries) {
                    if (other == e || other.DefaultContext != e.DefaultContext) {
                        continue;
                    }

                    if (!e.DefaultContext && !Object.ReferenceEquals(e.Context, other.Context) &&
                        IgnoreCase.Equals(e.ContextName, other.ContextName)) {
                        throw new InvalidDataException("Ambiguous load context: " + e.ContextName);
                    }

                    if (IgnoreCase.Equals(e.Key, other.Key)) {
                        throw new InvalidDataException("Ambiguous assembly: " + e.Name);
                    }
                }

                var refs = new SortedSet<string>(StringComparer.Ordinal);
                foreach (var reference in e.Assembly.GetReferencedAssemblies()) {
                    var dep = ResolveReference(e, reference, entries);
                    if (dep == null) {
                        continue;
                    }

                    refs.Add(dep.Key);
                    pending.Enqueue(dep);
                }

                files.Add(e.Key, new Hashtable {
                    { "Name", e.Name },
                    { "File", e.File },
                    { "Identity", e.Assembly.FullName },
                    { "Mvid", Id(e.Assembly) },
                    { "Context", e.ContextName },
                    { "Collectible", Collectible(e.Context) },
                    { "Dependencies", new List<string>(refs).ToArray() },
                    { "Fields", FieldValues(e, reads, skipped) }
                });
            }

            result["Skipped"] = new List<string>(skipped).ToArray();
            return result;
        }
    }
}
