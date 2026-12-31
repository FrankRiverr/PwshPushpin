#Requires -Version 7.3
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ExpectedComputer)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
Confirm-GuestEnvironment $ExpectedComputer $false
Confirm-CleanGuest (Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin')
$desktop = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
Assert-Guest ((& $desktop -NoLogo -NoProfile -NonInteractive -Command 'Get-ExecutionPolicy') -eq 'Restricted') 'Run this case only when Windows PowerShell blocks script files.'
$work = [IO.Directory]::CreateDirectory("$PSScriptRoot\..\lab\policy-$([guid]::NewGuid().ToString('N').Substring(0,8))").FullName
$repo = Split-Path -Parent $PSScriptRoot
$controller = "$repo\PwshPushpin\Private\Launcher\Pushpin.Controller.exe"
$originalPath = $env:PSModulePath
$previous = $env:PUSHPIN_TEST_MARKER
$process = $null

try {
    $env:PSModulePath = "$repo;$originalPath"
    Assert-Guest ((Get-Starter -Manager) -eq $controller) 'Module discovery failed.'
    $env:PUSHPIN_TEST_MARKER = "$work\unexpected.txt"
    $null = & $controller start 2>$null
    $status = $LASTEXITCODE
    $pools = @(& $controller status | ConvertFrom-Csv)
    $core = $pools | Where-Object Engine -eq 'pwsh'
    $blocked = $pools | Where-Object Engine -eq 'powershell'
    $process = [Diagnostics.Process]::GetProcessById([int]$core.Controller)
    Assert-Guest ($process.MainModule.FileName -eq $controller -and $status -eq 2 -and
        $core.State -eq 'Ready' -and $blocked.State -eq 'Failed') 'A blocked desktop engine should produce a partial startup with a healthy core pool.'

    $coreFile = New-Starter { $PID } -Engine pwsh -Prewarm -Snapshot Light -OutputMode Result -OutputFile "$work\core.exe"
    $reply = & $coreFile.FullName
    Assert-Guest ($LASTEXITCODE -eq 0 -and $reply.Complete -and $reply.ProcessId -eq $core.Worker) 'A blocked engine affected the healthy pool.'

    $file = New-Starter {
        [IO.File]::WriteAllText($env:PUSHPIN_TEST_MARKER, 'executed')
    } -Engine powershell -Prewarm -Snapshot Light -OutputMode Result -OutputFile "$work\managed.exe"
    $plain = Set-Starter $file.FullName -Prewarm:$false -OutputFile "$work\plain.exe"
    $cold = & $plain.FullName 2>$null
    $code = $LASTEXITCODE
    $managed = & $file.FullName 2>$null
    Assert-Guest ($code -ne 0 -and $LASTEXITCODE -eq $code -and !$cold.Complete -and !$managed.Complete -and
        !(Test-Path -LiteralPath $env:PUSHPIN_TEST_MARKER)) 'Inconsistent behavior under the desktop script restriction.'
    Assert-Guest ((& $desktop -NoLogo -NoProfile -NonInteractive -Command 'Get-ExecutionPolicy') -eq 'Restricted') 'The execution policy changed.'
    "PASS partial startup status $status, pwsh ready, blocked Windows PowerShell returned $code on both paths."
} finally {
    $env:PSModulePath = $originalPath
    $env:PUSHPIN_TEST_MARKER = $previous
    if ($process) {
        if (!$process.HasExited -and $process.MainModule.FileName -eq $controller) {
            $null = & $controller stop
            Assert-Guest ($process.WaitForExit(30000)) 'The partial controller did not drain.'
        }

        $process.Dispose()
    }
}
