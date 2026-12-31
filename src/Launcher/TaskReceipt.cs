using System;

namespace PwshPushpin.Runtime {
    public sealed class Receipt {
        public int Code { get; private set; }
        public string Report { get; private set; }
        public string Message { get; private set; }
        public string Mode { get; private set; }
        public byte[] Output { get; private set; }
        public byte[] Error { get; private set; }
        public bool Retained { get; internal set; }

        internal Receipt(string mode) {
            Mode = mode;
            Code = 1;
        }

        internal void Record(int code, string report, string message = null) {
            Code = code;
            Report = report;
            Message = message;
        }

        internal void Fail(Exception exception) {
            Record(1, null, exception.Message);
        }

        internal void MarkIncomplete(bool started) {
            if (Code == 0) {
                Code = 1;
            }

            if (Message == null) {
                Message = started ? "Missing task completion report." : "Task initialization failed. Inspect Errors.";
            }
        }

        internal void CaptureStreams(byte[] output, byte[] error) {
            Output = output;
            Error = error;
        }
    }
}
