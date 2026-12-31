using System;
using System.Runtime.InteropServices;
using System.Text;

namespace PwshPushpin.Tests {
    // Some guest desktops report every native MSI child as a UI Automation pane.
    public sealed class SetupButton {
        private const int StyleIndex = -16;
        private const int ButtonType = 0x0f;
        private const uint GetCheck = 0x00f0;
        private const uint ClickButton = 0x00f5;
        private const uint AbortIfHung = 0x0002;

        private readonly IntPtr parent;
        private readonly IntPtr button;
        private readonly int process;
        private readonly bool checkbox;

        private SetupButton(IntPtr parent, IntPtr button, int process, bool checkbox) {
            this.parent = parent;
            this.button = button;
            this.process = process;
            this.checkbox = checkbox;
        }

        public static SetupButton Find(IntPtr window, IntPtr control, int processId, bool check) {
            var result = new SetupButton(window, control, processId, check);
            return result.Matches() ? result : null;
        }

        private bool Matches() {
            if (!IsChild(parent, button) || !IsWindowVisible(button) || !IsWindowEnabled(button)) {
                return false;
            }

            GetWindowThreadProcessId(parent, out int owner);
            GetWindowThreadProcessId(button, out int child);
            if (owner != process || child != process) {
                return false;
            }

            var name = new StringBuilder(64);
            if (GetClassNameW(button, name, name.Capacity) == 0 ||
                    !name.ToString().Equals("Button", StringComparison.OrdinalIgnoreCase)) {
                return false;
            }

            int style = GetWindowLongW(button, StyleIndex) & ButtonType;
            return checkbox ? style == 2 || style == 3 : style == 0 || style == 1;
        }

        public bool Checked() {
            if (!checkbox || !Matches() ||
                    SendMessageTimeoutW(button, GetCheck, IntPtr.Zero, IntPtr.Zero, AbortIfHung, 2000, out var state) == IntPtr.Zero ||
                    (state != UIntPtr.Zero && state != (UIntPtr)1)) {
                throw new InvalidOperationException("Cannot read the setup checkbox.");
            }

            return state == (UIntPtr)1;
        }

        public void Click() {
            if (!Matches() || !PostMessageW(button, ClickButton, IntPtr.Zero, IntPtr.Zero)) {
                throw new InvalidOperationException("The setup control is unavailable.");
            }
        }

        [DllImport("user32.dll")]
        private static extern bool IsChild(IntPtr parent, IntPtr child);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr window);

        [DllImport("user32.dll")]
        private static extern bool IsWindowEnabled(IntPtr window);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr window, out int process);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int GetClassNameW(IntPtr window, StringBuilder name, int size);

        [DllImport("user32.dll")]
        private static extern int GetWindowLongW(IntPtr window, int index);

        [DllImport("user32.dll")]
        private static extern IntPtr SendMessageTimeoutW(IntPtr window, uint message, IntPtr param, IntPtr data,
            uint flags, uint timeout, out UIntPtr result);

        [DllImport("user32.dll")]
        private static extern bool PostMessageW(IntPtr window, uint message, IntPtr param, IntPtr data);
    }
}
