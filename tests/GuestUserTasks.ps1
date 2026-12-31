#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedComputer,
    [Parameter(Mandatory)][string]$Controller,
    [Parameter(Mandatory)][string]$Directory
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
Confirm-GuestEnvironment $ExpectedComputer $false
if ((Get-Starter -Manager) -ne $Controller -or (Get-Module PwshPushpin).ExportedCommands.Count -ne 4) {
    throw 'Wrong module or public API.'
}

$env:LOGON_SAMPLE = 'saved'
$null = New-Starter {
    $env:LOGON_SAMPLE
    exit 37
} -Prewarm -OutputMode Result -Snapshot Light -OutputFile "$Directory\SavedTask.exe"

$env:TEST_MAINTENANCE = Join-Path (Split-Path -Parent $Controller) 'Pushpin.Maintenance'
foreach ($name in 'Busy', 'Finishing') {
    $env:TEST_RECORD = Join-Path $Directory $name
    $null = New-Starter {
        $path = $env:TEST_RECORD
        [IO.File]::AppendAllText("$path.log", "$PID,")
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while (![IO.File]::Exists($env:TEST_MAINTENANCE)) {
            if ($clock.Elapsed.TotalSeconds -gt 15 -or [IO.File]::Exists("$path.cancel")) {
                exit 41
            }

            [Threading.Thread]::Sleep(40)
        }

        [IO.File]::AppendAllText("$path.log", 'draining,')
        while (![IO.File]::Exists("$path.finish")) {
            if ($clock.Elapsed.TotalSeconds -gt 55) {
                exit 42
            }

            [Threading.Thread]::Sleep(40)
        }

        [Threading.Thread]::Sleep(350)
        [IO.File]::AppendAllText("$path.log", 'complete')
        exit 37
    } -Prewarm -Snapshot Light -OutputFile "$Directory\$name.exe"
}
