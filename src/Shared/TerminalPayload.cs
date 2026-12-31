#if DESKTOP_CONTROLLER || LOCAL_ENGINE
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace PwshPushpin {
    internal sealed class TerminalPayload {
        internal const int MaxLength = 1024 * 1024;
        private const int Version = 2;
        internal string DirectoryName, Engine, PresetId;
        internal bool LoadProfile;
        internal Dictionary<string, string> Values;
        private static readonly UTF8Encoding strict = new UTF8Encoding(false, true);

        internal byte[] Encode() {
            using (var data = new MemoryStream()) {
                using (var writer = new BinaryWriter(data, strict)) {
                    writer.Write(Version);
                    writer.Write(Engine);
                    writer.Write(DirectoryName);
                    writer.Write(LoadProfile);
                    writer.Write(PresetId ?? "");
                    writer.Write(Values.Count);
                    foreach (var entry in Values) {
                        writer.Write(entry.Key);
                        writer.Write(entry.Value);
                    }

                    writer.Flush();
                    return data.ToArray();
                }
            }
        }

        internal static TerminalPayload Read(byte[] data) {
            using (var stream = new MemoryStream(data, false)) {
                using (var reader = new BinaryReader(stream, strict)) {
                    if (data.Length > MaxLength || reader.ReadInt32() != Version) {
                        throw new InvalidDataException("Unsupported terminal frame.");
                    }

                    var payload = new TerminalPayload {
                        Engine = reader.ReadString(),
                        DirectoryName = reader.ReadString(),
                        LoadProfile = reader.ReadBoolean(),
                        PresetId = reader.ReadString(),
                        Values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
                    };

                    int count = reader.ReadInt32();
                    if (count < 1 || count > data.Length / 3 || payload.DirectoryName.IndexOf('\0') >= 0) {
                        throw new InvalidDataException("Invalid terminal environment.");
                    }

                    for (int i = 0; i < count; i++) {
                        string key = reader.ReadString(), value = reader.ReadString();
                        if (key.Length == 0 || key.IndexOf('=') >= 0 || key.IndexOf('\0') >= 0 || value.IndexOf('\0') >= 0) {
                            throw new InvalidDataException("Invalid terminal variable.");
                        }

                        payload.Values.Add(key, value);
                    }

                    if (stream.Position != stream.Length) {
                        throw new InvalidDataException("Unexpected terminal data.");
                    }

                    return payload;
                }
            }
        }
    }
}
#endif
