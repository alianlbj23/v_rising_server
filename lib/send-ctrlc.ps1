# Sends Ctrl+C to the console of another process so it can shut down gracefully.
# Runs in its own hidden helper process because it has to give up its own console.
# Exit codes: 0 = sent, 2 = cannot attach to target console, 3 = cannot send event.
param(
    [Parameter(Mandatory = $true)]
    [ValidateRange(1, 2147483647)]
    [int]$ProcessId
)

$signature = @'
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool FreeConsole();
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool AttachConsole(uint processId);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool SetConsoleCtrlHandler(IntPtr handler, bool add);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool GenerateConsoleCtrlEvent(uint ctrlEvent, uint processGroupId);
'@

$kernel = Add-Type -MemberDefinition $signature -Name 'ConsoleCtrl' -Namespace 'VRisingTool' -PassThru

[void]$kernel::FreeConsole()
if (-not $kernel::AttachConsole([uint32]$ProcessId)) { exit 2 }
# Ignore Ctrl+C in this helper so only the target reacts to it.
[void]$kernel::SetConsoleCtrlHandler([IntPtr]::Zero, $true)
if (-not $kernel::GenerateConsoleCtrlEvent(0, 0)) { exit 3 }
Start-Sleep -Milliseconds 1500
exit 0
