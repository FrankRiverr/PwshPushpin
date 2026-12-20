using System;
using PwshPushpin.ScriptReader.PSReadLine;

namespace PwshPushpin.ScriptReader {
    internal partial class PSConsoleReadLine {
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

            bool showFooter = menu.Rows > available && available > 1;
            if (showFooter) {
                --available;
            }

            menu.Rows = Math.Min(menu.Rows, available);
            int capacity = menu.Rows * menu.Columns;
            int pages = 1 + (menu.MenuItems.Count - 1) / capacity;
            int page = 0;

            bool tabPreviews = _dispatchTable.TryGetValue(Keys.Tab, out var binding) &&
                (binding.Action == Complete || binding.Action == PossibleCompletions);

            void DrawPage() {
                string footer = showFooter ? $"[{page + 1}/{pages}] PgUp/PgDn" : null;
                menu.DrawMenu(null, menuSelect: true, offset: page * capacity, footer: footer);
            }

            DrawPage();

            try {
                while (true) {
                    var key = ReadKey();
                    if (key == Keys.Escape) {
                        return;
                    }

                    bool tab = tabPreviews && key == Keys.Tab;
                    bool paging = pages > 1 && (key == Keys.PageDown || key == Keys.PageUp);
                    if ((tab || paging) && SameSize()) {
                        if (pages == 1) {
                            continue;
                        }

                        page = (page + (key == Keys.PageUp ? pages - 1 : 1)) % pages;
                        DrawPage();
                        continue;
                    }

                    // Let the normal input loop handle the very same key, including
                    // Enter, F9 and F10, before anything already waiting behind it.
                    PrependQueuedKeys(key);
                    return;
                }
            } finally {
                if (SameSize()) {
                    menu.Clear();
                } else {
                    // A resize can move the prompt. Clear only below the last input row.
                    int top = _console.CursorTop + 1 +
                        (ConvertOffsetToPoint(_buffer.Length).Y - ConvertOffsetToPoint(_current).Y);
                    int rows = Math.Min(menu.Rows + menu.ToolTipLines, _console.BufferHeight - top);
                    if (rows > 0) {
                        WriteBlankLines(top, rows);
                    }
                }
            }
        }
    }
}
