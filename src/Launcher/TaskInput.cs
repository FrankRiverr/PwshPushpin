using System;
using System.IO;

namespace PwshPushpin.Runtime {
    // Read one bounded base image from the same open file used to inspect the footer.
    internal sealed class TaskInput {
        private readonly Stream source;
        internal readonly int Length;

#if !STANDARD_PUSHPIN
        private readonly TaskDecoration.Layout layout;
        internal TaskDecoration Decoration { get; private set; }
#endif

        internal TaskInput(Stream source) {
            long size = source.Length;
            if (size < TaskLimits.MinimumImageBytes || size > TaskLimits.MaxDecoratedBytes) {
                throw new InvalidDataException("Invalid Pushpin package length.");
            }

            this.source = source;
            Length = (int)size;
#if !STANDARD_PUSHPIN
            layout = TaskDecoration.Locate(source);
            if (layout != null) {
                Length = layout.Content;
            }
#if PUSHPIN_EXE
            if (layout == null) {
                throw new InvalidDataException("Missing prewarm layer.");
            }
#endif
#endif
            if (Length > TaskLimits.MaxPackageBytes) {
                throw new InvalidDataException("File exceeds the Pushpin package limit.");
            }
        }

        internal TaskContainer Read(byte[] bytes, bool editing) {
            if (bytes.Length != Length) {
                throw new ArgumentException("Unexpected base buffer length.");
            }

            source.Position = 0;
#if !STANDARD_PUSHPIN
            if (layout != null) {
                Decoration = TaskDecoration.Read(source, layout, bytes, editing);
                return TaskContainer.Read(bytes, editing);
            }
#endif
            ReadExactly(source, bytes, Length);
            return TaskContainer.Read(bytes, editing);
        }

        internal static void ReadExactly(Stream source, byte[] buffer, int length, int offset = 0) {
            int position = 0;
            while (position < length) {
                int count = source.Read(buffer, offset + position, length - position);
                if (count == 0) {
                    throw new EndOfStreamException("Truncated Pushpin package.");
                }

                position += count;
            }
        }
    }
}
