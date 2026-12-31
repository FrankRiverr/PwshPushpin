#Requires -Version 7.3
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ExpectedComputer)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
. "$PSScriptRoot\..\installer\Common.ps1"
Confirm-GuestEnvironment $ExpectedComputer $true

$pkg = Get-PushpinReleaseInfo "$PSScriptRoot\..\PwshPushpin"
$path = Join-Path $env:ProgramFiles "PowerShell\Modules\PwshPushpin\$($pkg.Version)\Private\Launcher\Pushpin.Controller.exe"
Assert-Guest ((Get-Starter -Manager) -eq $path) 'Unexpected manager on the administrative test account.'
$controllers = @(Get-Process -Name Pushpin.Controller)
Assert-Guest ($controllers.Count -eq 1 -and $controllers[0].MainModule.FileName -eq $path) 'Expected the signed-in test user to own one manager.'
$manager = $controllers[0]

function Get-TestStandbys {
    Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId=$($manager.Id)" -Property Name, ProcessId |
        Where-Object Name -in 'pwsh.exe','powershell.exe' | Sort-Object ProcessId | Select-Object -ExpandProperty ProcessId
}

try {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $before = @(Get-TestStandbys)
        if ($before.Count -eq 2) {
            break
        }

        Start-Sleep -Milliseconds 200
    } while ($clock.Elapsed.TotalSeconds -lt 15)

    Assert-Guest ($before.Count -eq 2) 'Wait for both signed-in pools to refill.'
    foreach ($operation in 'status','start','stop') {
        $message = & $path $operation 2>&1
        Assert-Guest ($LASTEXITCODE -eq 1 -and ($message -join ' ') -like '*standard non-elevated*') "Unexpected elevated $operation response."
    }

    $destination = Join-Path $PSScriptRoot "..\lab\elevated-$([guid]::NewGuid().ToString('N').Substring(0,8)).exe"
    $saved = New-Starter {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        try {
            $caller = [Security.Principal.WindowsPrincipal]::new($identity)
            $caller.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
            [Diagnostics.Process]::GetCurrentProcess().SessionId
        } finally {
            $identity.Dispose()
        }

        exit 37
    } -Prewarm -Engine pwsh -Snapshot Light -OutputMode Result -OutputFile $destination

    $result = & $saved.FullName
    Assert-Guest ($LASTEXITCODE -eq 37 -and $result.Complete -and $result.Output[0] -eq $true -and
        $result.Output[1] -eq [Diagnostics.Process]::GetCurrentProcess().SessionId -and
        $result.ProcessId -notin $before) 'An elevated caller did not retain its original session and token on cold fallback.'
    $after = @(Get-TestStandbys)
    Assert-Guest (!$manager.HasExited -and ($before -join ',') -ceq ($after -join ',')) 'An elevated call altered the standard desktop pool.'
    'PASS elevated control requests refused, ordinary fallback preserved existing elevation and both desktop workers.'
} finally {
    $manager.Dispose()
}
