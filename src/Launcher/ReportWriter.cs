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

            string type = value is int ? "I32" : value is bool ? "B" : value is byte[]? "BA" : "S";
            string text = type == "S" ? Encode((string)value) : type == "B" ? ((bool)value ? "true" : "false") :
                type == "BA" ? Convert.ToBase64String((byte[])value) : Convert.ToString(value, CultureInfo.InvariantCulture);
            return new XElement(Ns + type, new XAttribute("N", name), text);
        }

        private static string Single(XElement fields, string type, string name) {
            var values = fields.Elements().Where(x => (string)x.Attribute("N") == name).ToArray();
            return values.Length == 1 && values[0].Name == Ns + type ? values[0].Value : null;
        }

        public static string Compose(Receipt receipt, Package package, string path) {
            XDocument doc = null;
            XElement fields = null;
            bool started = false, complete = false;
            if (!String.IsNullOrWhiteSpace(receipt.Report)) {
                using (var source = new StringReader(receipt.Report.Replace("\r", "").Replace("\n", ""))) {
                    using (var reader = XmlReader.Create(source, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null })) {
                        doc = XDocument.Load(reader, LoadOptions.PreserveWhitespace);
                    }
                }

                var item = doc.Root.Element(Ns + "Obj");
                fields = item == null ? null : item.Element(Ns + "MS");
                if (fields == null || Single(fields, "I32", "Protocol") != "1") {
                    throw new InvalidDataException("Invalid task report.");
                }

                started = Single(fields, "B", "Started") == "true";
                complete = started && Single(fields, "B", "Complete") == "true" && receipt.Message == null;
            }

            if (fields == null) {
                fields = new XElement(Ns + "MS", Field("Protocol", 1), Field("Complete", false), Field("Started", false));

                foreach (string key in new[] { "Output", "EnvironmentChanges", "Errors", "Engine", "ProcessId", "LastNativeExitCode" }) {
                    fields.Add(Field(key, null));
                }

                doc = new XDocument(new XElement(Ns + "Objs", new XAttribute("Version", "1.1.0.1"),
                    new XElement(Ns + "Obj", new XAttribute("RefId", 0), new XElement(Ns + "TN", new XAttribute("RefId", 0),
                        new XElement(Ns + "T", "PwshPushpin.Result"), new XElement(Ns + "T", "System.Management.Automation.PSCustomObject")), fields)));
            }

            if (!complete) {
                if (receipt.Code == 0) {
                    receipt.Code = 1;
                }

                if (receipt.Message == null) {
                    receipt.Message = started ? "Missing task completion report." : "Task initialization failed. Inspect Errors.";
                }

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

            using (var sink = new MemoryStream()) {
                using (var writer = XmlWriter.Create(sink, new XmlWriterSettings { Encoding = Encoding.ASCII, OmitXmlDeclaration = true, Indent = false })) {
                    doc.WriteTo(writer);
                }

                return Encoding.ASCII.GetString(sink.ToArray());
            }
        }
    }
}
