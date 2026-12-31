#Requires -Version 7.3
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ExpectedComputer)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
. "$PSScriptRoot\..\installer\Common.ps1"
Confirm-GuestEnvironment $ExpectedComputer $false

$repo = Split-Path -Parent $PSScriptRoot
$pkg = Get-PushpinReleaseInfo "$repo\PwshPushpin"
$base = Get-PushpinUserDirectory
$directory = Join-Path $base $pkg.Version.ToString()
$ctl = Join-Path $directory 'Private\Launcher\Pushpin.Controller.exe'
$install = "$repo\installer\Install-CurrentUser.ps1"
$remove = "$repo\installer\Uninstall-CurrentUser.ps1"
$settings = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PwshPushpin\prewarm.json'
Assert-Guest (![IO.File]::Exists($settings)) 'The guest has a personal prewarm configuration.'
Confirm-CleanGuest $base
$root = [IO.Directory]::CreateDirectory("$repo\lab\user-$([guid]::NewGuid().ToString('N').Substring(0,8))").FullName

function Invoke-UserInstaller {
    param([string]$Command, [string[]]$Options)

    & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File $Command @Options | Out-Host
    Assert-Guest (!$LASTEXITCODE) "Guest installation operation failed. $Command"
}

function Test-IncompleteSource {
    $fixture = Join-Path $root 'incomplete'
    $null = [IO.Directory]::CreateDirectory("$fixture\installer")
    $null = [IO.Directory]::CreateDirectory("$fixture\PwshPushpin\Private\Launcher")

    foreach ($name in 'Common.ps1', 'SourceTree.ps1', 'Install-CurrentUser.ps1', 'Get-ModulePayload.ps1', 'PackageFiles.txt') {
        Copy-Item -LiteralPath "$repo\installer\$name" -Destination "$fixture\installer\$name"
    }

    foreach ($name in 'PwshPushpin.psd1', 'PwshPushpin.psm1', 'Private\Launcher\Pushpin.Runtime.dll') {
        Copy-Item -LiteralPath "$repo\PwshPushpin\$name" -Destination "$fixture\PwshPushpin\$name"
    }

    $messages = & "$PSHOME\pwsh.exe" -NoProfile -NoLogo -NonInteractive -File "$fixture\installer\Install-CurrentUser.ps1" 2>&1
    Assert-Guest ($LASTEXITCODE -ne 0 -and ($messages -join ' ') -match 'GetAssemblyName|Pushpin.ScriptReader') 'Missing editor should fail source validation.'
    Confirm-CleanGuest $base
    'PASS incomplete source left no module directory or registration.'
}

function Test-GuestDrain {
    param(
        [string]$Controller,
        [string]$Uninstaller,
        [string]$Directory,
        [ValidateSet('Busy', 'Finishing')][string]$Case
    )

    $path = Join-Path $Directory $Case
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $pool = & $Controller status | ConvertFrom-Csv | Where-Object Engine -eq 'pwsh'
        if ($pool.State -eq 'Ready' -and $pool.ReadyCount -eq '1') {
            break
        }

        Start-Sleep -Milliseconds 150
    } while ($clock.Elapsed.TotalSeconds -lt 20)

    Assert-Guest ($pool.ReadyCount -eq '1' -and [int]$pool.Worker -gt 0) 'Expected a reserved worker.'
    if ($Case -eq 'Finishing') {
        [IO.File]::WriteAllText("$path.finish", '')
    }

    $info = [Diagnostics.ProcessStartInfo]::new("$path.exe")
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $info.RedirectStandardError = $info.RedirectStandardOutput = $true
    $child = [Diagnostics.Process]::Start($info)
    try {
        $child.StandardInput.Close()
        $output = $child.StandardOutput.ReadToEndAsync()
        $errors = $child.StandardError.ReadToEndAsync()
        $clock.Restart()
        while (![IO.File]::Exists("$path.log") -and !$child.HasExited -and $clock.Elapsed.TotalSeconds -lt 15) {
            Start-Sleep -Milliseconds 100
        }

        $running = & $Controller status | ConvertFrom-Csv | Where-Object Engine -eq 'pwsh'
        Assert-Guest ($running.Active -eq '1' -and $running.LastWorker -eq $pool.Worker -and
            [IO.File]::ReadAllText("$path.log") -ceq "$($pool.Worker),") 'The guest task did not start on the expected worker.'

        $messages = & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File $Uninstaller 2>&1
        $code = $LASTEXITCODE
        if ($Case -eq 'Busy') {
            Assert-Guest ($code -ne 0 -and ($messages -join ' ') -like '*Could not drain*' -and !$child.HasExited -and
                [IO.File]::ReadAllText("$path.log") -ceq "$($pool.Worker),draining,") 'Removal should stop when the task remains busy.'
            Test-GuestRegistration $Controller $true
            [IO.File]::WriteAllText("$path.finish", '')
        } else {
            Assert-Guest ($code -eq 0 -and ![IO.File]::Exists($Controller)) 'Removal failed after the task finished.'
        }

        Assert-Guest ($child.WaitForExit(10000) -and $child.ExitCode -eq 37 -and !$output.Result -and !$errors.Result -and
            [IO.File]::ReadAllText("$path.log") -ceq "$($pool.Worker),draining,complete") 'A running task was interrupted or replayed.'
        "PASS $Case task returned 37 once during source removal, uninstaller exit $code."
    } finally {
        if (!$child.HasExited) {
            [IO.File]::WriteAllText("$path.cancel", '')
            [IO.File]::WriteAllText("$path.finish", '')
            $null = $child.WaitForExit(10000)
        }

        $child.Dispose()
    }
}

$installed = $false
$manager = $null
try {
    Test-IncompleteSource
    Invoke-UserInstaller $install @('-Prewarm', '-WhatIf')
    Confirm-CleanGuest $base
    Invoke-UserInstaller $install
    $installed = $true
    Test-GuestRegistration $ctl $false
    Set-GuestRegistration $ctl $true
    Set-GuestRegistration $ctl $false
    Invoke-UserInstaller $remove
    $installed = $false
    Confirm-CleanGuest $directory
    'PASS source default and idempotent per-user registration switches'

    Invoke-UserInstaller $install @('-Prewarm')
    $installed = $true
    Test-GuestRegistration $ctl $true
    Invoke-UserInstaller $remove @('-WhatIf')
    Test-GuestRegistration $ctl $true

    $manager = Test-GuestLogon $ctl
    $status = @(& $ctl status | ConvertFrom-Csv)
    $workerIds = @($status.Worker)
    $file = "$root\SavedTask.exe"
    $create = "$PSScriptRoot\GuestUserTasks.ps1"
    & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File $create $ExpectedComputer $ctl $root
    Assert-Guest (!$LASTEXITCODE) 'Automatic discovery or prewarm creation failed.'
    $reply = & $file
    Assert-Guest ($LASTEXITCODE -eq 37 -and $reply.Complete -and $reply.Output[0] -eq 'saved') 'Invalid scheduled-manager result.'
    $row = & $ctl status | ConvertFrom-Csv | Where-Object Engine -eq pwsh
    Assert-Guest ($reply.ProcessId -eq $workerIds[0] -and $row.Hits -eq '1') "The signed-in user missed the logon workers. $($row.Miss)"
    'PASS scheduler invocation, desktop identity, default group and one execution'

    $before = Get-PushpinModuleDigest $directory
    Test-GuestDrain $ctl $remove $root Busy
    Assert-Guest ($manager.WaitForExit(10000) -and (Get-PushpinModuleDigest $directory) -ceq $before) 'The busy installation changed.'
    $manager.Dispose()
    $manager = Test-GuestLogon $ctl
    Test-GuestDrain $ctl $remove $root Finishing
    $installed = $false
    Assert-Guest ($manager.WaitForExit(10000)) 'The removed installation retained its controller.'
    Confirm-CleanGuest $directory
    $again = & $file
    Assert-Guest ($LASTEXITCODE -eq 37 -and $again.Complete -and $again.Output[0] -eq 'saved' -and
        $again.ProcessId -notin $workerIds) 'A standalone fallback did not survive removal.'
    'PASS active manager removal, owned task cleanup and post-uninstall fallback'
} finally {
    if ($manager) {
        $manager.Dispose()
    }

    if ($installed) {
        Invoke-UserInstaller $remove
    }
}
