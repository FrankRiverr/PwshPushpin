using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

#if LOCAL_ENGINE
namespace PwshPushpin.LocalEngine {
#else
namespace PwshPushpin.Runtime {
#endif
    // Field order is part of the file format. Both plans carry the environment
    // because initializing PowerShell and its modules can change process state.
    internal static class TaskCodec {
        private const string Launch = "PwshPushpin.Launch/2";
        private const string Session = "PwshPushpin.Session/2";
        private static readonly Encoding Utf8 = new UTF8Encoding(false, true);

        internal static byte[] WriteLaunch(TaskData task) {
            return Encode(Launch, task);
        }

        internal static byte[] WriteSession(TaskData task) {
            return Encode(Session, task);
        }

        private static byte[] Encode(string format, TaskData task) {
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
                        WriteBindings(writer, task);
                    }

                    writer.Flush();
                    return buffer.ToArray();
                }
            }
        }

        internal static TaskData Decode(byte[] payload) {
            using (var reader = new BinaryReader(new MemoryStream(payload), Utf8)) {
                string format = reader.ReadString();
                if (format != Launch && format != Session) {
                    throw new InvalidDataException("Unsupported task data version. Regenerate the task with New-Starter.");
                }

                var task = new TaskData();
                if (format == Launch) {
                    task.Engine = reader.ReadString();
                }

                task.DirectoryName = reader.ReadString();
                if (format == Launch) {
                    task.LoadProfile = reader.ReadBoolean();
                    task.Administrator = reader.ReadBoolean();
                }

                task.RecordLastStatement = reader.ReadBoolean();
                if (format == Launch) {
                    task.Compact = reader.ReadBoolean();
                    task.OutputMode = ReadOutputMode(reader);
                    ReadMap(reader, task.Environment);
                    ReadMap(reader, task.Dependencies);
                    ReadList(reader, task.Diagnostics);
                } else {
                    ReadBindings(reader, task);
                }

                if (reader.BaseStream.Position != payload.Length) {
                    throw new InvalidDataException("Trailing task bytes.");
                }

                return task;
            }
        }

        private static void WriteBindings(BinaryWriter writer, TaskData task) {
            writer.Write(task.NativeMode ?? "");
            writer.Write(task.AutoLoad ?? "");
            writer.Write(task.Variables ?? "");

            WriteMap(writer, task.Environment);
            WriteMap(writer, task.Aliases);
            WriteList(writer, task.Modules);
        }

        private static void ReadBindings(BinaryReader reader, TaskData task) {
            task.NativeMode = reader.ReadString();
            task.AutoLoad = reader.ReadString();
            task.Variables = reader.ReadString();

            ReadMap(reader, task.Environment);
            ReadMap(reader, task.Aliases);
            ReadList(reader, task.Modules);
        }

        private static string ReadOutputMode(BinaryReader reader) {
            string mode = reader.ReadString();
            if (mode != "Command" && mode != "Object" && mode != "Result") {
                throw new InvalidDataException("Unknown output mode.");
            }

            return mode;
        }

        private static void WriteMap(BinaryWriter writer, Dictionary<string, string> map) {
            writer.Write(map.Count);

            foreach (var item in map) {
                writer.Write(item.Key);
                writer.Write(item.Value);
            }
        }

        private static void ReadMap(BinaryReader reader, Dictionary<string, string> map) {
            int count = ReadCount(reader);

            for (int i = 0; i < count; ++i) {
                map.Add(reader.ReadString(), reader.ReadString());
            }
        }

        private static void WriteList(BinaryWriter writer, List<string> list) {
            writer.Write(list.Count);

            foreach (string value in list) {
                writer.Write(value);
            }
        }

        private static void ReadList(BinaryReader reader, List<string> list) {
            int count = ReadCount(reader);

            for (int i = 0; i < count; ++i) {
                list.Add(reader.ReadString());
            }
        }

        private static int ReadCount(BinaryReader reader) {
            int count = reader.ReadInt32();
            if (count < 0 || count > 100000) {
                throw new InvalidDataException("Invalid collection length.");
            }

            return count;
        }
    }
}
