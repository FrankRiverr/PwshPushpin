using System.IO;

namespace PwshPushpin.Runtime {
    internal static class DesktopCompletion {
#if DESKTOP_CONTROLLER
        internal static void Write(BinaryWriter writer, Receipt result, bool drained) {
            writer.Write(PrewarmWire.Complete);
            writer.Write(result.Code);
            writer.Write(drained);
            WriteOptional(writer, result.Report);
            WriteOptional(writer, result.Message);
            writer.Flush();
        }

        private static void WriteOptional(BinaryWriter writer, string value) {
            writer.Write(value != null);
            if (value != null) {
                writer.Write(value);
            }
        }
#endif

        // The stream loop consumes the frame tag. Publish only a complete receipt.
        internal static bool Read(BinaryReader reader, Receipt result) {
            int code = reader.ReadInt32();
            bool drained = reader.ReadBoolean();
            string report = reader.ReadBoolean() ? reader.ReadString() : null;
            string message = reader.ReadBoolean() ? reader.ReadString() : null;

            result.Record(code, report, message);
            return drained;
        }
    }
}
