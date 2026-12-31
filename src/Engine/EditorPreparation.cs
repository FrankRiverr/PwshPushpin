using System;
using System.Reflection;
using System.Runtime.CompilerServices;

namespace PwshPushpin.LocalEngine {
    public sealed partial class Engine {
        private static int preparedMethods;

        public static void PrepareInput() {
            preparedMethods = MethodPreparation.Prepare(typeof(TerminalHandoff), typeof(TerminalContext), typeof(TerminalPayload),
                typeof(TerminalReceipt), typeof(ConsoleBinding), typeof(ConsoleTarget), typeof(StandbyAssignment),
                typeof(PresetEnvironment));
        }
    }

    // Compile code only. Console selection, user scripts and the first read belong to the live terminal.
    internal static class MethodPreparation {
        private const BindingFlags Methods = BindingFlags.Public | BindingFlags.NonPublic |
            BindingFlags.Instance | BindingFlags.Static | BindingFlags.DeclaredOnly;

        internal static int Prepare(params Type[] types) {
            int prepared = 0;
            foreach (var type in types) {
                if (type.IsInterface || type.ContainsGenericParameters || type.IsEnum) {
                    continue;
                }

                foreach (var method in type.GetMethods(Methods)) {
                    if (TryPrepare(method)) {
                        prepared++;
                    }
                }
            }

            return prepared;
        }

        private static bool TryPrepare(MethodInfo method) {
            if (method.IsAbstract || method.ContainsGenericParameters ||
                    (method.Attributes & MethodAttributes.PinvokeImpl) != 0 ||
                    (method.GetMethodImplementationFlags() & MethodImplAttributes.CodeTypeMask) != MethodImplAttributes.IL) {
                return false;
            }

            try {
                RuntimeHelpers.PrepareMethod(method.MethodHandle);
                return true;
            } catch (ArgumentException) {
                return false;
            } catch (NotSupportedException) {
                return false;
            }
        }
    }
}
