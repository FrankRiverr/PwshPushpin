// Pushpin's foreground entry point. Compiled with the patched PSReadLine sources.
// The installed editor is read only through its public API.
using System;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Threading;
using PwshPushpin.ScriptReader.Internal;
using PwshPushpin.ScriptReader.PSReadLine;
using ParentEditor = Microsoft.PowerShell.PSConsoleReadLine;

namespace PwshPushpin.ScriptReader {
    public static class DraftInput {
        public static string Read(Runspace runspace, EngineIntrinsics engine, string invocation, bool inheritHistory)
            => Read(runspace, engine, invocation, inheritHistory, null);

        public static string Read(Runspace runspace, EngineIntrinsics engine, string invocation, bool inheritHistory,
                                  Action<string, string> onRun) {
            if (runspace == null || engine == null || runspace != Runspace.DefaultRunspace) {
                throw new InvalidOperationException("The active foreground PowerShell runspace is required.");
            }

            if (Console.IsInputRedirected || Console.IsOutputRedirected) {
                throw new NotSupportedException("A console is required.");
            }

            return PSConsoleReadLine.ReadScoped(runspace, engine, invocation, inheritHistory, onRun);
        }
    }

    internal partial class PSConsoleReadLine {
        private const string DraftPrompt = ">>> ";
        private static int s_reading;
        private Exception _draftReadError;
        private ParentEditor.HistoryItem[] _snapshot;
        private int _snapshotCount;

        // Upstream key actions are static and address _singleton. Only the local
        // namespace uses this pointer. Every invocation gets a new editor.
        internal static string ReadScoped(Runspace runspace, EngineIntrinsics engine, string invocation, bool inherit,
                                          Action<string, string> onRun) {
            if (Interlocked.CompareExchange(ref s_reading, 1, 0) != 0) {
                throw new InvalidOperationException("A Pushpin editor is already active.");
            }

            try {
                var editor = _singleton = new PSConsoleReadLine();
                editor._onRun = onRun;
                _viRegister = new ViRegister(editor);
                editor.ConfigureDraft(invocation, inherit);

                PlatformWindows.Attach(editor);
                return editor.CollectDraft(runspace, engine);
            } finally {
                try {
                    _singleton?.EndDraft();
                } finally {
                    _viRegister = null;
                    _singleton = null;
                    Volatile.Write(ref s_reading, 0);
                }
            }
        }

        private static string Normalize(string value) => value?.Replace("\r\n", "\n").Trim();

        private void ConfigureDraft(string invocation, bool inherit) {
            var parent = ParentEditor.GetOptions();
            _snapshot = inherit ? ParentEditor.GetHistoryItems() : Array.Empty<ParentEditor.HistoryItem>();
            _snapshotCount = _snapshot.Length;
            if (_snapshotCount > 0 && !string.IsNullOrWhiteSpace(invocation)) {
                var tail = _snapshot[_snapshotCount - 1];
                if (!tail.FromOtherSession && !tail.FromHistoryFile &&
                    string.Equals(Normalize(tail.CommandLine), Normalize(invocation), StringComparison.Ordinal)) {
                    --_snapshotCount;
                }
            }

            CopyDisplayAndEditingOptions(parent);
            var newline = MakeKeyHandler(InsertDraftNewline, nameof(AddLine));
            // Non-Windows callers keep the fork's Windows keyboard defaults.
            if (parent.EditMode == Microsoft.PowerShell.EditMode.Windows) {
                ImportWindowsBindings(newline);
            }

            _options.HistorySaveStyle = HistorySaveStyle.SaveNothing;
            _options.HistorySavePath = null;

            _options.ContinuationPrompt = "... ";
            _options.PromptText = new[] { "" };

            _options.ExtraPromptLineCount = 0;

            _dispatchTable[Keys.Enter] = newline;
            _dispatchTable[Keys.ShiftEnter] = MakeKeyHandler(InsertDraftContinuation, nameof(AddLine));
            _dispatchTable[Keys.F9] = MakeKeyHandler(ApplyDraft, "ApplyDraft", "Apply this draft");
            _dispatchTable[Keys.F10] = MakeKeyHandler(DiscardDraft, "DiscardDraft", "Discard this draft");
            if (_onRun != null) {
                foreach (var pair in TrialKeys) {
                    string mode = pair.Value;
                    _dispatchTable[pair.Key] = MakeKeyHandler((k, a) => RunDraft(mode), "Trial" + mode, mode);
                }
            }
        }

        private void InitializeDraftHistory() {
            _history = new HistoryQueue<HistoryItem>(_options.MaximumHistoryCount);
            _recentHistory = new HistoryQueue<string>(5);

            for (int i = 0; i < _snapshotCount; ++i) {
                AddToHistory(_snapshot[i].CommandLine);
            }

            _snapshot = null;
        }

        private void EndDraft() {
            PlatformWindows.Detach(this);
            bool closing = _closingWaitHandle?.WaitOne(0) == true;
            _closingWaitHandle?.Set();

            // During OS shutdown the console may already be blocked in ReadKey.
            // Never wait for that call while the process is closing.
            if (!closing || _draftReadError != null || _readKeyThread?.IsAlive != true) {
                if (_readKeyThread?.IsAlive == true) {
                    _readKeyThread.Join();
                }

                _closingWaitHandle?.Dispose();
                _readKeyWaitHandle?.Dispose();
                _keyReadWaitHandle?.Dispose();
            }

            _history?.Clear();
            _onRun = null;
            _recentHistory?.Clear();

            _snapshot = null;
            _engineIntrinsics = null;
            _runspace = null;
        }
    }
}
