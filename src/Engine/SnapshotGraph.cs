using System;
using System.Collections;
using System.Collections.Specialized;
using System.IO;
using System.Management.Automation;
using System.Text.RegularExpressions;

namespace PwshPushpin.LocalEngine {
    public sealed partial class Engine {
        private sealed class SnapshotGraph {
            private readonly object[] pool;

            internal SnapshotGraph(IList nodes) {
                // Allocate before filling so aliases and cycles refer to the same instances.
                if (nodes == null) {
                    return;
                }

                pool = new object[nodes.Count];

                for (int i = 0; i < pool.Length; i++) {
                    pool[i] = Allocate(Map(nodes[i]));
                }

                for (int i = 0; i < pool.Length; i++) {
                    Fill(Map(nodes[i]), pool[i]);
                }
            }

            private static object Allocate(IDictionary node) {
                string kind = Text(node["Kind"]);
                switch (kind) {
                    case "Object":
                        return new PSObject();

                    case "Hashtable":
                        return new Hashtable(StringComparer.OrdinalIgnoreCase);

                    case "OrderedDictionary":
                        return new OrderedDictionary(StringComparer.OrdinalIgnoreCase);

                    case "Array":
                        string type = Text(node["Type"]);
                        if (!Regex.IsMatch(type, @"\ASystem\.(?:Object|String|Boolean|S?Byte|Char|U?Int(?:16|32|64)|Decimal|Double|Single|DateTime|TimeSpan|Guid|Version|Collections.Hashtable)(?:\[\])*\z")) {
                            throw new InvalidDataException("Invalid snapshot array type.");
                        }

                        return Array.CreateInstance(Type.GetType(type, true), Items(node["Items"]).Count);
                    default:
                        throw new InvalidDataException("Unsupported snapshot type " + kind + ".");
                }
            }

            private void Fill(IDictionary node, object target) {
                var array = target as Array;
                var itemList = Items(node["Items"]);

                for (int i = 0; i < itemList.Count; i++) {
                    if (array != null) {
                        array.SetValue(Value(itemList[i]), i);
                        continue;
                    }

                    var entry = Map(itemList[i]);
                    var key = Text(entry["Key"]);
                    var value = Value(entry["Value"]);
                    var ps = target as PSObject;
                    if (ps != null) {
                        ps.Properties.Add(new PSNoteProperty(key, value));
                    } else {
                        ((IDictionary)target).Add(key, value);
                    }
                }
            }

            internal object Value(object data) {
                object raw = Base(data);
                var node = raw as IDictionary;
                if (node == null) {
                    return raw;
                }

                object index = Base(node["Id"]);
                if (Text(node["Kind"]) != "Ref" || !(index is int) || pool == null ||
                    (int)index < 0 || (int)index >= pool.Length) {
                    throw new InvalidDataException("Invalid snapshot reference.");
                }

                return pool[(int)index];
            }
        }
    }
}
