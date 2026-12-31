using System.Collections.Generic;
using System.IO;

namespace PwshPushpin.Runtime {
    internal static partial class TaskCodec {
        internal static byte[] WriteLaunch(TaskData task) {
            return Encode(Launch, task);
        }

        internal static byte[] WriteSession(TaskData task) {
            return Encode(Session, task);
        }

        internal static byte[] EncodeSession(TaskData task) {
            using (var block = CompressedVariables.TryPack(task.Variables, Utf8)) {
                return block == null ? WriteSession(task) : Encode(CompressedSession, task, block);
            }
        }

        private static byte[] Encode(string format, TaskData task, CompressedVariables block = null) {
            using (var buffer = new MemoryStream()) {
                using (var writer = new BinaryWriter(buffer, Utf8)) {
                    writer.Write(format);
                    if (format == Launch) {
                        writer.Write(task.Engine);
                    }

                    writer.Write(task.DirectoryName);
                    if (format == Launch) {
                        writer.Write(task.LoadProfile);
                        writer.Write(task.Administrator);
                    }

                    writer.Write(task.RecordLastStatement);
                    if (format == Launch) {
                        writer.Write(task.Compact);
                        writer.Write(task.OutputMode);
                        WriteMap(writer, task.Environment);
                        WriteMap(writer, task.Dependencies);
                        WriteList(writer, task.Diagnostics);
                    } else {
                        WriteBindings(writer, task, block);
                    }

                    writer.Flush();
                    if (block != null) {
                        block.ValidateSize(buffer.Length);
                    }

                    return buffer.ToArray();
                }
            }
        }

        private static void WriteBindings(BinaryWriter writer, TaskData task, CompressedVariables block) {
            writer.Write(task.NativeMode ?? "");
            writer.Write(task.AutoLoad ?? "");
            if (block == null) {
                writer.Write(task.Variables ?? "");
            } else {
                block.Write(writer);
            }

            WriteMap(writer, task.Environment);
            WriteMap(writer, task.Aliases);
            WriteList(writer, task.Modules);
        }

        private static void WriteMap(BinaryWriter writer, Dictionary<string, string> map) {
            writer.Write(map.Count);

            foreach (var item in map) {
                writer.Write(item.Key);
                writer.Write(item.Value);
            }
        }

        private static void WriteList(BinaryWriter writer, List<string> list) {
            writer.Write(list.Count);

            foreach (string value in list) {
                writer.Write(value);
            }
        }
    }
}
