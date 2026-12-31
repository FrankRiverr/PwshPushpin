// Runtime settings for the isolated Windows editor. Use only public metadata
// from the installed module. No host delegates or PSReadLine objects are bound.
using System;
using System.Collections.Generic;
using PwshPushpin.ScriptReader.PSReadLine;
using Parent = Microsoft.PowerShell;

namespace PwshPushpin.ScriptReader {
    internal partial class PSConsoleReadLine {
        private void CopyDisplayAndEditingOptions(Parent.PSConsoleReadLineOptions parent) {
            // Keep host callbacks, history files, prompt geometry, orphan handling
            // and the host editor's transient buffers outside this snapshot.
            var o = _options;
            o.MaximumHistoryCount = Math.Max(1, parent.MaximumHistoryCount);
            o.HistoryNoDuplicates = parent.HistoryNoDuplicates;
            o.HistorySearchCaseSensitive = parent.HistorySearchCaseSensitive;
            o.HistorySearchCursorMovesToEnd = parent.HistorySearchCursorMovesToEnd;

            o.MaximumKillRingCount = parent.MaximumKillRingCount;
            o.WordDelimiters = parent.WordDelimiters;

            o.CompletionQueryItems = parent.CompletionQueryItems;
            o.ShowToolTips = parent.ShowToolTips;
            o.AnsiEscapeTimeout = parent.AnsiEscapeTimeout;
            o.ScreenReaderModeEnabled = parent.ScreenReaderModeEnabled;

            o.BellStyle = (BellStyle)parent.BellStyle;
            o.DingDuration = parent.DingDuration;
            o.DingTone = parent.DingTone;

            o.ContinuationPromptColor = parent.ContinuationPromptColor;

            o.DefaultTokenColor = parent.DefaultTokenColor;
            o.CommentColor = parent.CommentColor;
            o.KeywordColor = parent.KeywordColor;
            o.StringColor = parent.StringColor;
            o.OperatorColor = parent.OperatorColor;
            o.VariableColor = parent.VariableColor;
            o.CommandColor = parent.CommandColor;
            o.ParameterColor = parent.ParameterColor;
            o.TypeColor = parent.TypeColor;
            o.NumberColor = parent.NumberColor;
            o.MemberColor = parent.MemberColor;

            o.EmphasisColor = parent.EmphasisColor;
            o.ErrorColor = parent.ErrorColor;
            o.SelectionColor = parent.SelectionColor;

            o.InlinePredictionColor = parent.InlinePredictionColor;
            o.ListPredictionColor = parent.ListPredictionColor;
            o.ListPredictionSelectedColor = parent.ListPredictionSelectedColor;
            o.ListPredictionTooltipColor = parent.ListPredictionTooltipColor;

            // PredictionSource.None is 1. An empty intersection is not 'None'.
            bool history = (parent.PredictionSource & Parent.PredictionSource.History) != 0;
            o.PredictionSource = history && !(_console is PlatformWindows.LegacyWin32Console)
                ? PredictionSource.History : PredictionSource.None;
            o.PredictionViewStyle = parent.PredictionViewStyle == Parent.PredictionViewStyle.ListView
                ? PredictionViewStyle.ListView : PredictionViewStyle.InlineView;
            _prediction.SetViewStyle(o.PredictionViewStyle);
        }

        private void ImportWindowsBindings(KeyHandler newline) {
            // Preserve unbound keys and case-sensitive chords from the effective host key map.
            var byKey = new Dictionary<string, PSKeyInfo>(StringComparer.Ordinal);
            var actions = new Dictionary<string, KeyHandler>(StringComparer.Ordinal);
            foreach (var entry in _dispatchTable) {
                byKey[entry.Key.KeyStr] = entry.Key;
                actions[entry.Value.BriefDescription] = entry.Value;
            }

            AddDraftActions(actions, newline);

            // The two newline keys and F9/F10 are installed after the import.
            _dispatchTable = new Dictionary<PSKeyInfo, KeyHandler> {
                [Keys.CtrlC] = actions[nameof(CopyOrCancelLine)]
            };

            _chordDispatchTable.Clear();

            foreach (var binding in Parent.PSConsoleReadLine.GetKeyHandlers()) {
                if (string.IsNullOrEmpty(binding.Function) ||
                    !actions.TryGetValue(binding.Function, out var action)) {
                    continue;
                }

                // A script can reuse a built-in name. Only accept consistent metadata.
                var description = PSReadLineResources.ResourceManager.GetString(binding.Function + "Description");
                if (binding.Description != (description ?? binding.Function)) {
                    continue;
                }

                if (TryDraftChord(binding.Key, byKey, out var first, out var second)) {
                    BindDraftAction(first, second, action);
                }
            }
        }

        private void BindDraftAction(PSKeyInfo first, PSKeyInfo second, KeyHandler action) {
            if (first == Keys.Enter || first == Keys.ShiftEnter || first == Keys.CtrlC ||
                IsDraftAction(first)) {
                return;
            }

            if (second == null) {
                _dispatchTable[first] = action;
                return;
            }

            if (!_chordDispatchTable.TryGetValue(first, out var rest)) {
                _dispatchTable[first] = MakeKeyHandler(Chord, "ChordFirstKey");
                rest = _chordDispatchTable[first] = new Dictionary<PSKeyInfo, KeyHandler>();
            }

            rest[second] = action;
        }

        private static bool TryDraftChord(string key, Dictionary<string, PSKeyInfo> byKey,
                out PSKeyInfo first, out PSKeyInfo second) {
            second = null;
            if (!byKey.TryGetValue(key, out first)) {
                // The native parser also handles literal commas and '+',
                // which would be ambiguous with a plain string split.
                try {
                    var chord = ConsoleKeyChordConverter.Convert(key);
                    first = PSKeyInfo.FromConsoleKeyInfo(chord[0]);
                    if (chord.Length == 2) {
                        second = PSKeyInfo.FromConsoleKeyInfo(chord[1]);
                    }
                } catch (ArgumentException) {
                    return false;
                }
            }

            return true;
        }

        private void AddDraftActions(Dictionary<string, KeyHandler> actions, KeyHandler newline) {
            // Accept only the editor's own built-ins, never callbacks from the host.
            void Add(Action<ConsoleKeyInfo?, object> action) {
                string name = action.Method.Name;
                actions[name] = MakeKeyHandler(action, name);
            }

            Add(BackwardDeleteLine);
            Add(CancelLine);
            Add(CapitalizeWord);
            Add(DeleteCharOrExit);
            Add(DowncaseWord);
            Add(ForwardDeleteLine);
            Add(SelfInsert);
            Add(UpcaseWord);

            Add(Complete);
            Add(PossibleCompletions);

            Add(BeginningOfHistory);
            Add(EndOfHistory);

            Add(BackwardKillInput);
            Add(BackwardKillLine);
            Add(ExchangePointAndMark);
            Add(KillLine);
            Add(KillRegion);

            Add(SelectForwardWord);
            Add(SelectShellBackwardWord);
            Add(SelectShellForwardWord);
            Add(SelectShellNextWord);

            Add(SetMark);
            Add(ShellBackwardKillWord);
            Add(ShellKillWord);
            Add(UnixWordRubout);

            Add(Yank);
            Add(YankNthArg);
            Add(YankPop);

            Add(ForwardWord);
            Add(NextLine);
            Add(PreviousLine);
            Add(ShellBackwardWord);
            Add(ShellForwardWord);
            Add(ShellNextWord);

            Add(AcceptNextSuggestionWord);
            Add(AcceptSuggestion);
            Add(NextSuggestion);
            Add(PreviousSuggestion);

            Add(Abort);
            Add(InvokePrompt);
            Add(ScrollDisplayToCursor);
            Add(ScrollDisplayTop);

            // Even a rebound host submit command only inserts an LF in a draft.
            actions[nameof(AcceptLine)] = actions[nameof(ValidateAndAcceptLine)] =
                actions[nameof(AcceptAndGetNext)] = actions[nameof(AddLine)] = newline;
        }
    }
}
