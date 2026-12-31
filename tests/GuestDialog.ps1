#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedComputer,
    [Parameter(Mandatory)][string]$Msi
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
Confirm-GuestEnvironment $ExpectedComputer $false
Confirm-CleanGuest (Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin')

$package = Get-Item -LiteralPath $Msi
& "$PSScriptRoot\..\installer\Test-Packages.ps1" -Msi $package.FullName -DatabaseOnly
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -Path "$PSScriptRoot\SetupButton.cs"

function Find-SetupWindow {
    $matches = $root.FindAll([Windows.Automation.TreeScope]::Children, [Windows.Automation.Condition]::TrueCondition)
    foreach ($item in $matches) {
        $view = $item.Current
        if ($view.ProcessId -ne $process.Id) {
            if ($view.Name -notlike '*PwshPushpin*') {
                continue
            }

            $owner = Get-Process -Id $view.ProcessId -ErrorAction SilentlyContinue
            if (!$owner -or $owner.ProcessName -ne 'msiexec' -or $owner.SessionId -ne $process.SessionId -or
                    $owner.StartTime -lt $process.StartTime.AddSeconds(-1)) {
                continue
            }
        }

        $item
    }
}

function Find-SetupControl {
    param(
        $Window,
        [ValidateSet('Start the prewarm manager at logon for the current user', 'Cancel', 'Finish')][string]$Caption
    )

    $filter = [Windows.Automation.Condition]::TrueCondition
    foreach ($item in $Window.FindAll([Windows.Automation.TreeScope]::Descendants, $filter)) {
        $display = $item.Current
        if ($display.ProcessId -ne $Window.Current.ProcessId -or [string]::IsNullOrEmpty($display.Name) -or
                $display.Name.Replace('&', '').Trim() -ne $Caption) {
            continue
        }

        $button = [PwshPushpin.Tests.SetupButton]::Find(
            $Window.Current.NativeWindowHandle, $display.NativeWindowHandle, $display.ProcessId, $Caption -like 'Start *')
        if ($button) {
            return $button
        }
    }
}

function Show-SetupDiagnostics {
    if ($process.HasExited) {
        "Setup returned $($process.ExitCode)."
    } else {
        foreach ($panel in Find-SetupWindow) {
            "Setup window $($panel.Current.Name), ID $($panel.Current.ProcessId), expected $($process.Id)."
            foreach ($control in $panel.FindAll([Windows.Automation.TreeScope]::Descendants, [Windows.Automation.Condition]::TrueCondition)) {
                "$($control.Current.ControlType.ProgrammaticName) $($control.Current.ClassName) $($control.Current.NativeWindowHandle) $($control.Current.Name)"
            }
        }
    }

    if (Test-Path -LiteralPath $log) {
        Select-String -LiteralPath $log -Pattern 'ConfirmPushpin|UserExit|Dialog created|Return value 3|MainEngineThread is returning' |
            Select-Object -Last 12 -ExpandProperty Line
    }
}

$root = [Windows.Automation.AutomationElement]::RootElement
$log = Join-Path $PSScriptRoot "..\lab\dialog-$([guid]::NewGuid().ToString('N')).log"
$start = [Diagnostics.ProcessStartInfo]::new("$env:SystemRoot\System32\msiexec.exe")
$start.UseShellExecute = $false
foreach ($arg in '/i', $package.FullName, '/norestart', '/L*v', $log) {
    $start.ArgumentList.Add($arg)
}

$process = [Diagnostics.Process]::Start($start)
try {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $box = $null
    do {
        Start-Sleep -Milliseconds 250
        foreach ($window in Find-SetupWindow) {
            $box = Find-SetupControl $window 'Start the prewarm manager at logon for the current user'
            if ($box) {
                break
            }
        }
    } while (!$box -and !$process.HasExited -and $timer.Elapsed.TotalSeconds -lt 25)

    Assert-Guest ($null -ne $box) 'Could not find the installer checkbox on this desktop.'
    $cancel = Find-SetupControl $window 'Cancel'
    Assert-Guest ($null -ne $cancel) 'Could not find the Cancel button.'
    Assert-Guest (!$box.Checked()) 'Registration must default to off.'
    foreach ($expected in $true, $false, $true) {
        $box.Click()
        $timer.Restart()
        while ($box.Checked() -ne $expected -and $timer.Elapsed.TotalSeconds -lt 3) {
            Start-Sleep -Milliseconds 60
        }

        Assert-Guest ($box.Checked() -eq $expected) "The GUI did not switch to $expected."
    }

    $cancel.Click()
    $timer.Restart()
    while (!$process.WaitForExit(300) -and $timer.Elapsed.TotalSeconds -lt 20) {
        foreach ($exitWindow in Find-SetupWindow) {
            $finish = Find-SetupControl $exitWindow 'Finish'
            if ($finish) {
                $finish.Click()
                break
            }
        }
    }

    Assert-Guest ($process.HasExited -and $process.ExitCode -eq 1602) 'Cancel did not return MSI status 1602.'
    Assert-Guest ([bool](Select-String -LiteralPath $log -Pattern 'PROPERTY CHANGE.*PUSHPIN_PREWARM.*1' -Quiet)) 'The checkbox did not set the registration property.'
} catch {
    Show-SetupDiagnostics
    throw
} finally {
    if (!$process.HasExited) {
        $null = $process.CloseMainWindow()
    }

    $process.Dispose()
}

Confirm-CleanGuest (Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin')
'PASS setup checkbox default and toggling, cancellation while selected, no installed files or logon task.'
