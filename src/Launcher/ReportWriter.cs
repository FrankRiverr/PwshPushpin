using System;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace PwshPushpin.Runtime {
    public static class ReportWriter {
        private static readonly XNamespace Ns = "http://schemas.microsoft.com/powershell/2004/04";
        private static string Encode(string value) {
            var output = new StringBuilder();
            foreach (char c in value) {
                if (c >= ' ' && c <= '~' && c != '_') {
                    output.Append(c);
                } else {
                    output.Append("_x").Append(((int)c).ToString("X4", CultureInfo.InvariantCulture)).Append('_');
                }
            }

            return output.ToString();
        }

        private static XElement Field(string name, object value) {
            if (value == null) {
                return new XElement(Ns + "Nil", new XAttribute("N", name));
            }

            if (value is int) {
                return new XElement(Ns + "I32", new XAttribute("N", name), value);
            }

            if (value is bool) {
                return new XElement(Ns + "B", new XAttribute("N", name), value);
            }

            var bytes = value as byte[];
            if (bytes != null) {
                return new XElement(Ns + "BA", new XAttribute("N", name), Convert.ToBase64String(bytes));
            }

            return new XElement(Ns + "S", new XAttribute("N", name), Encode((string)value));
        }

        private static string Single(XElement fields, string type, string name) {
            var values = fields.Elements().Where(x => (string)x.Attribute("N") == name).Take(2).ToArray();
            return values.Length == 1 && values[0].Name == Ns + type ? values[0].Value : null;
        }

        private static XDocument ReadDocument(string report) {
            var settings = new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null };
            XDocument document;
            using (var source = new StringReader(report.Replace("\r", "").Replace("\n", ""))) {
                using (var reader = XmlReader.Create(source, settings)) {
                    document = XDocument.Load(reader, LoadOptions.PreserveWhitespace);
                }
            }

            return document;
        }

        private static XDocument EmptyDocument() {
            var fields = new XElement(Ns + "MS", Field("Protocol", 1), Field("Complete", false), Field("Started", false));
            foreach (string key in new[] { "Output", "EnvironmentChanges", "Errors", "Engine", "ProcessId", "LastNativeExitCode" }) {
                fields.Add(Field(key, null));
            }

            var types = new XElement(Ns + "TN", new XAttribute("RefId", 0),
                new XElement(Ns + "T", "PwshPushpin.Result"),
                new XElement(Ns + "T", "System.Management.Automation.PSCustomObject"));
            var item = new XElement(Ns + "Obj", new XAttribute("RefId", 0), types, fields);
            return new XDocument(new XElement(Ns + "Objs", new XAttribute("Version", "1.1.0.1"), item));
        }

        private static XDocument Build(Receipt receipt, Package package, string path) {
            var document = String.IsNullOrWhiteSpace(receipt.Report) ? EmptyDocument() : ReadDocument(receipt.Report);
            var item = document.Root.Element(Ns + "Obj");
            var fields = item == null ? null : item.Element(Ns + "MS");
            if (fields == null || Single(fields, "I32", "Protocol") != "1") {
                throw new InvalidDataException("Invalid task report.");
            }

            bool started = Single(fields, "B", "Started") == "true";
            bool complete = started && Single(fields, "B", "Complete") == "true" && receipt.Message == null;
            if (!complete) {
                receipt.MarkIncomplete(started);
                fields.Elements().Where(f => (string)f.Attribute("N") == "Complete").Remove();
                fields.Add(Field("Complete", false));
            }

            fields.Add(Field("ExitCode", complete ? (object)receipt.Code : null), Field("LauncherExitCode", receipt.Code),
                Field("Succeeded", complete && receipt.Code == 0),
                Field("ReportError", receipt.Message),

                Field("TaskId", package == null ? null : package.TaskId),
                Field("PushpinPath", path),
                Field("DefaultWindowMode", package == null ? null : package.WindowMode),
                Field("RequestedWindowMode", receipt.Mode),
                Field("ActualWindowMode", started ? (receipt.Mode == "Auto" ? "Hidden" : receipt.Mode) : null),
                Field("WindowRetained", receipt.Retained && complete),

                Field("StandardStreamsCaptured", receipt.Output != null),
                Field("StandardOutputBytes", receipt.Output),
                Field("StandardErrorBytes", receipt.Error),
                Field("StandardOutput", receipt.Output == null ? null : Encoding.UTF8.GetString(receipt.Output)),
                Field("StandardError", receipt.Error == null ? null : Encoding.UTF8.GetString(receipt.Error)));

            return document;
        }

        private static void Serialize(XDocument document, Stream sink) {
            var settings = new XmlWriterSettings { Encoding = Encoding.ASCII, OmitXmlDeclaration = true, Indent = false };
            using (var writer = XmlWriter.Create(sink, settings)) {
                document.WriteTo(writer);
            }
        }

        public static string Compose(Receipt receipt, Package package, string path) {
            using (var sink = new MemoryStream()) {
                Serialize(Build(receipt, package, path), sink);
                return Encoding.ASCII.GetString(sink.GetBuffer(), 0, (int)sink.Length);
            }
        }

        internal static void WriteResult(Stream target, Receipt receipt, Package package, string path) {
            var document = Build(receipt, package, path);
            var header = Encoding.ASCII.GetBytes("#< CLIXML\r\n");
            target.Write(header, 0, header.Length);
            Serialize(document, target);
            target.WriteByte(13);
            target.WriteByte(10);
            target.Flush();
        }
    }
}
