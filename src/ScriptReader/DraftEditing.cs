using System;
using System.Collections.Generic;
using System.Management.Automation;
using System.Management.Automation.Language;
using System.Management.Automation.Runspaces;

namespace PwshPushpin.ScriptReader {
    internal partial class PSConsoleReadLine {
        private bool _applyDraft;
        private bool _discardDraft;
        private bool _insertingContinuation;
        private Action<string, string> _onRun;
        private static readonly Dictionary<PSKeyInfo, string> TrialKeys = new Dictionary<PSKeyInfo, string> {
            [Keys.F5] = "Run",
            [Keys.F6] = "Debug",
            [Keys.F7] = "Preview",
            [PSKeyInfo.WithCtrl(ConsoleKey.F5)] = "Refresh",
            [PSKeyInfo.WithShift(ConsoleKey.F5)] = "InSession"
        };

        // A task may read the next keystroke itself. Stop the reader thread's
        // lookahead at the boundary, before the handler yields the console.
        private bool IsDraftAction(PSKeyInfo key) => key.Equals(Keys.F9) || key.Equals(Keys.F10) ||
            (_onRun != null && TrialKeys.ContainsKey(key));

        private void RunDraft(string mode) {
            string source = _buffer.ToString();
            if (string.IsNullOrWhiteSpace(source)) {
                Ding();
                return;
            }

            ParseInput();
            if (_parseErrors.Length > 0) {
                AcceptLineImpl(validate: false);
                return;
            }

            int cursor = _current;
            using var disabled = _prediction.DisableScoped();

            ClearStatusMessage(render: false);
            _current = _buffer.Length;
            Render(force: true);
            _prediction.ActiveView.Clear(cursorAtEol: true);
            _console.Write("\n");

            try {
                PlatformWindows.CallPossibleExternalApplication(() => {
                    _onRun(mode, source);
                    return true;
                });
            } finally {
                // The child may scroll, resize the window or use an alternate
                // screen. Keep the buffer and its edit stack, re-anchor below it.
                _current = cursor;
                if (_console.CursorLeft != 0) {
                    _console.Write("\n");
                }

                InvokePrompt(arg: _console.CursorTop);
                Render(force: true);
            }
        }

        private void InsertDraftNewline(ConsoleKeyInfo? key, object arg)
            => InsertDraftLine(continuation: false);

        private void InsertDraftContinuation(ConsoleKeyInfo? key, object arg)
            => InsertDraftLine(continuation: true);

        private void InsertDraftLine(bool continuation) {
            int start = _current, length = 0;
            if (_visualSelectionCommandCount > 0) {
                GetRegion(out start, out length);
            }

            // Insert the LF and its spaces as a single undoable edit.
            string text = "\n" + NextDraftIndent(start);
            _insertingContinuation = continuation;

            try {
                if (length != 0) {
                    Replace(start, length, text);
                } else {
                    Insert(text);
                }
            } finally {
                _insertingContinuation = false;
            }
        }

        // These annotations live only in the editor's undo history. The command,
        // token offsets, selections, completion input and clipboard keep ordinary LFs.
        // Index by LF number, so editing letters does not move any annotations.
        private string DraftBreaks => _undoEditIndex > 0 && _undoEditIndex <= _edits.Count
            ? _edits[_undoEditIndex - 1].DraftBreaks ?? ""
            : "";

        private string DraftPromptForLine(int line) {
            var marks = DraftBreaks;
            return line > 0 && line <= marks.Length && marks[line - 1] == '.'
                ? Options.ContinuationPrompt : DraftPrompt;
        }

        private string EditDraftBreaks(int offset, string changed, bool deleting) {
            string marks = DraftBreaks;
            bool soft = !deleting && _insertingContinuation;
            if ((!soft && marks.Length == 0) || changed.IndexOf('\n') < 0) {
                return marks;
            }

            int first = 0;
            for (int i = 0; i < offset; ++i) {
                if (_buffer[i] == '\n') {
                    ++first;
                }
            }

            // Omitted trailing marks are normal lines. Text pasted or recalled
            // from external history has no Shift+Enter annotations.
            if (!soft && first >= marks.Length) {
                return marks;
            }

            int count = 0;
            foreach (char ch in changed) {
                if (ch == '\n') {
                    ++count;
                }
            }

            if (deleting) {
                return marks.Remove(first, Math.Min(count, marks.Length - first)).TrimEnd('>');
            }

            return marks.PadRight(first, '>').Insert(first, new string(soft ? '.' : '>', count));
        }

        private const int DraftIndentWidth = 2;

        private string NextDraftIndent(int cursor) {
            int start = cursor;

            while (start > 0 && _buffer[start - 1] != '\n') {
                --start;
            }

            int end = start;

            while (end < cursor && (_buffer[end] == ' ' || _buffer[end] == '\t')) {
                ++end;
            }

            string indent = _buffer.ToString(start, end - start);

            int? change = DraftIndentChange(start, cursor);
            if (!change.HasValue) {
                return "";
            }

            int delta = change.Value;
            if (delta > 0) {
                return indent + new string(' ', DraftIndentWidth * delta);
            }

            int keep = indent.Length;

            for (int n = -DraftIndentWidth * delta; n > 0 && keep > 0 && indent[keep - 1] == ' '; --n) {
                --keep;
            }

            return indent.Substring(0, keep);
        }

        private int? DraftIndentChange(int start, int cursor) {
            // Reuse the editor's tokenization. Only structural braces before
            // the cursor on this line count, including the opening of a hashtable.
            MaybeParseInput();
            int delta = 0;
            for (int i = _tokens.Length - 1; i >= 0; --i) {
                var token = _tokens[i];
                if (token.Extent.EndOffset <= start) {
                    break;
                }

                if (token.Extent.StartOffset >= cursor) {
                    continue;
                }

                if (token.Extent.EndOffset > cursor || (token.TokenFlags & TokenFlags.TokenInError) != 0) {
                    // Never change the contents of a multiline string literal.
                    if (token.Kind == TokenKind.StringLiteral || token.Kind == TokenKind.StringExpandable ||
                        token.Kind == TokenKind.HereStringLiteral || token.Kind == TokenKind.HereStringExpandable) {
                        return null;
                    }

                    if (token.Extent.EndOffset > cursor) {
                        continue;
                    }
                }

                if (token.Kind == TokenKind.LCurly || token.Kind == TokenKind.AtCurly) {
                    ++delta;
                } else if (token.Kind == TokenKind.RCurly) {
                    --delta;
                }
            }

            return delta;
        }

        private void ApplyDraft(ConsoleKeyInfo? key, object arg) {
            if (string.IsNullOrWhiteSpace(_buffer.ToString())) {
                Ding();
                return;
            }

            // A syntax error stays editable, including an unfinished expression.
            _applyDraft = AcceptLineImpl(validate: false);
        }

        private void DiscardDraft(ConsoleKeyInfo? key, object arg) {
            if (_buffer.Length > 0) {
                Delete(0, _buffer.Length);
            }

            _discardDraft = AcceptLineImpl(validate: false);
        }

        private string CollectDraft(Runspace runspace, EngineIntrinsics engine) {
            Console.WriteLine(_onRun == null ? "Pushpin | F9 Apply   F10 Discard" :
                "Pushpin | F5 Run   F6 Debug   F7 Preview   F9 Apply   F10 Discard");
            if (_onRun != null) {
                Console.WriteLine("Real execution | Ctrl+F5 Refresh and run   Shift+F5 InSession (confirm)");
            }

            while (true) {
                Console.Write(DraftPrompt);
                string text = ReadLine(runspace, engine, lastRunStatus: null);
                if (_applyDraft) {
                    return text;
                }

                if (_discardDraft || text == null) {
                    Console.WriteLine("Draft discarded.");
                    return null;
                }

                // Ctrl+C canceled the whole input. Stay in the editor with an empty prompt.
                Console.WriteLine();
            }
        }
    }
}
