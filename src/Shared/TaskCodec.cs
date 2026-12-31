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
    internal static partial class TaskCodec {
        private const string Launch = "PwshPushpin.Launch/2";
        private const string Session = "PwshPushpin.Session/2";
        private const string CompressedSession = "PwshPushpin.Session/3";
        private static readonly Encoding Utf8 = new UTF8Encoding(false, true);

        internal static TaskData Decode(byte[] payload) {
            using (var reader = new BinaryReader(new MemoryStream(payload), Utf8)) {
                string format = reader.ReadString();
                if (format != Launch && format != Session && format != CompressedSession) {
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
#if PUSHPIN_EXE
                    throw new InvalidDataException("Expected a launch plan.");
#else
                    task.CompressedVariables = format == CompressedSession;
                    ReadBindings(reader, task);
#endif
                }

                if (reader.BaseStream.Position != payload.Length) {
                    throw new InvalidDataException("Trailing task bytes.");
                }

                return task;
            }
        }

#if !PUSHPIN_EXE
        private static void ReadBindings(BinaryReader reader, TaskData task) {
            task.NativeMode = reader.ReadString();
            task.AutoLoad = reader.ReadString();
            task.Variables = task.CompressedVariables ? TaskVariableBlock.Read(reader, Utf8) : reader.ReadString();

            ReadMap(reader, task.Environment);
            ReadMap(reader, task.Aliases);
            ReadList(reader, task.Modules);
        }
#endif

        private static string ReadOutputMode(BinaryReader reader) {
            string mode = reader.ReadString();
            if (mode != "Command" && mode != "Object" && mode != "Result") {
                throw new InvalidDataException("Unknown output mode.");
            }

            return mode;
        }

        private static void ReadMap(BinaryReader reader, Dictionary<string, string> map) {
            int count = ReadCount(reader);

            for (int i = 0; i < count; ++i) {
                map.Add(reader.ReadString(), reader.ReadString());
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
