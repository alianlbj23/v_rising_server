# Sends Ctrl+Break to the console of another process so it can shut down gracefully.
# V Rising server reacts to it with "SaveOnExit()" and then exits by itself.
# Ctrl+Break is used instead of Ctrl+C because Ctrl+C can be switched off for a
# process (inherited from its launcher), in which case the server never sees it.
# Runs in its own hidden helper process because it has to give up its own console.
# Exit codes: 0 = sent, 2 = cannot attach to target console, 3 = cannot send event.
param(
    [Parameter(Mandatory = $true)]
    [ValidateRange(1, 2147483647)]
    [int]$ProcessId
)

$source = @'
using System;
using System.Runtime.InteropServices;
using System.Threading;

namespace VRisingTool
{
    public static class ConsoleSignal
    {
        private delegate bool CtrlHandler(uint ctrlType);
        // Kept in a static field so it is not garbage collected while registered.
        private static readonly CtrlHandler IgnoreHandler = delegate(uint ctrlType) { return true; };

        [DllImport("kernel32.dll", SetLastError = true)] private static extern bool FreeConsole();
        [DllImport("kernel32.dll", SetLastError = true)] private static extern bool AttachConsole(uint processId);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern bool SetConsoleCtrlHandler(CtrlHandler handler, bool add);
        [DllImport("kernel32.dll", SetLastError = true)] private static extern bool GenerateConsoleCtrlEvent(uint ctrlEvent, uint processGroupId);

        private const uint CtrlBreakEvent = 1;

        public static int SendBreak(uint processId)
        {
            FreeConsole();
            if (!AttachConsole(processId)) { return 2; }
            // This helper shares the console now; swallow the event so only the server reacts.
            SetConsoleCtrlHandler(IgnoreHandler, true);
            if (!GenerateConsoleCtrlEvent(CtrlBreakEvent, 0)) { return 3; }
            Thread.Sleep(1500);
            return 0;
        }
    }
}
'@

Add-Type -TypeDefinition $source
exit [VRisingTool.ConsoleSignal]::SendBreak([uint32]$ProcessId)
