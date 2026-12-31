using System;
using PwshPushpin.ScriptReader.PSReadLine;

namespace PwshPushpin.ScriptReader {
    internal partial class PSConsoleReadLine {
        private sealed class DraftCompletionPages {
            private readonly Menu menu;
            private readonly bool showFooter;
            private readonly int capacity;
            private readonly int count;
            private int page;

            internal DraftCompletionPages(Menu menu, int available) {
                this.menu = menu;
                showFooter = menu.Rows > available && available > 1;
                menu.Rows = Math.Min(menu.Rows, showFooter ? available - 1 : available);
                capacity = menu.Rows * menu.Columns;
                count = 1 + (menu.MenuItems.Count - 1) / capacity;
            }

            internal void Draw() {
                string footer = showFooter ? $"[{page + 1}/{count}] PgUp/PgDn" : null;
                menu.DrawMenu(null, menuSelect: true, offset: page * capacity, footer: footer);
            }

            internal bool Navigate(PSKeyInfo key, bool tabPreviews) {
                bool tab = tabPreviews && key == Keys.Tab;
                bool paging = count > 1 && (key == Keys.PageDown || key == Keys.PageUp);
                if (!tab && !paging) {
                    return false;
                }

                if (count > 1) {
                    page = (page + (key == Keys.PageUp ? count - 1 : 1)) % count;
                    Draw();
                }

                return true;
            }
        }

        private void ClearDraftCompletions(Menu menu, bool sameSize) {
            if (sameSize) {
                menu.Clear();
                return;
            }

            // Resizing can move the prompt. Clear only below the last input row.
            int top = _console.CursorTop + 1 +
                (ConvertOffsetToPoint(_buffer.Length).Y - ConvertOffsetToPoint(_current).Y);
            int rows = Math.Min(menu.Rows + menu.ToolTipLines, _console.BufferHeight - top);
            if (rows > 0) {
                WriteBlankLines(top, rows);
            }
        }

        // A passive list is transient. Use the menu renderer's cursor preservation
        // without running MenuCompleteImpl, which would replace the user's text.
        private void ShowDraftCompletions(Menu menu) {
            if (_waitingToRender) {
                Render(force: true);
            } else {
                RecomputeInitialCoords(isTextBufferUnchanged: true);
            }

            _prediction.ActiveView.Clear(cursorAtEol: false);

            int width = _console.BufferWidth;
            int bufferHeight = _console.BufferHeight;
            int height = Math.Min(_console.WindowHeight, bufferHeight);

            bool SameSize() => width == _console.BufferWidth && bufferHeight == _console.BufferHeight &&
                height == Math.Min(_console.WindowHeight, bufferHeight);

            int inputRows = ConvertOffsetToPoint(_buffer.Length).Y - _initialY + 1 + _options.ExtraPromptLineCount;
            int available = height - inputRows;
            if (available < 1 || width < 4) {
                Ding();
                return;
            }

            bool tabPreviews = _dispatchTable.TryGetValue(Keys.Tab, out var binding) &&
                (binding.Action == Complete || binding.Action == PossibleCompletions);
            var pages = new DraftCompletionPages(menu, available);
            pages.Draw();

            try {
                while (true) {
                    var key = ReadKey();
                    if (key == Keys.Escape) {
                        return;
                    }

                    if (SameSize() && pages.Navigate(key, tabPreviews)) {
                        continue;
                    }

                    // Preserve input order when returning control to the editor.
                    PrependQueuedKeys(key);
                    return;
                }
            } finally {
                ClearDraftCompletions(menu, SameSize());
            }
        }
    }
}
