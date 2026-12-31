#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedComputer,
    [Parameter(Mandatory)][ValidateSet('Prepare', 'Verify', 'AfterRemoval')][string]$Phase
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
. "$PSScriptRoot\..\installer\Common.ps1"
Confirm-GuestEnvironment $ExpectedComputer $false

$pkg = Get-PushpinReleaseInfo "$PSScriptRoot\..\PwshPushpin"
$base = Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin'
$module = Join-Path $base $pkg.Version.ToString()
$ctl = Join-Path $module 'Private\Launcher\Pushpin.Controller.exe'
$data = Join-Path (Split-Path -Parent $PSScriptRoot) 'lab\sign-in'
$owner = Join-Path $data 'owner.txt'
$settings = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PwshPushpin\prewarm.json'
Assert-Guest (![IO.File]::Exists($settings)) 'A personal manager configuration already exists.'

if ($Phase -eq 'Prepare') {
    Assert-Guest (!(Test-Path -LiteralPath $data) -and !(Get-Process -Name Pushpin.Controller -ErrorAction SilentlyContinue)) 'Start with an idle test desktop.'
    Assert-Guest ((Get-Starter -Manager) -eq $ctl) 'The machine installation was not discovered.'
    Test-GuestRegistration $ctl $false
    $null = New-Item -ItemType Directory -Path $data
    [IO.File]::WriteAllText($owner, $module)
    Set-GuestRegistration $ctl $true
    Assert-Guest (!(Get-Process -Name Pushpin.Controller -ErrorAction SilentlyContinue)) 'Register unexpectedly started a process.'
    'PASS non-elevated user opted in to the machine installation. Sign in again before verification.'
    return
}

Assert-Guest ((Get-Item -LiteralPath $data).LinkType -eq $null -and [IO.File]::ReadAllText($owner) -eq $module) 'Missing or unexpected preparation.'
if ($Phase -eq 'Verify') {
    Test-GuestRegistration $ctl $true
    $manager = Test-GuestLogon $ctl -AlreadySignedIn
    try {
        foreach ($engine in 'pwsh', 'powershell') {
            $slot = & $ctl status | ConvertFrom-Csv | Where-Object Engine -eq $engine
            $file = Join-Path $data "$engine.exe"
            $env:TEST_LOGIN_VALUE = $engine
            $null = New-Starter {
                "$env:TEST_LOGIN_VALUE/$($PSVersionTable.PSEdition)"
                exit 37
            } -Engine $engine -Prewarm -Snapshot Light -OutputMode Result -OutputFile $file
            $env:TEST_LOGIN_VALUE = 'caller'
            $result = & $file
            $expected = if ($engine -eq 'pwsh') { 'pwsh/Core' } else { 'powershell/Desktop' }
            Assert-Guest ($LASTEXITCODE -eq 37 -and $result.Complete -and $result.Output[0] -ceq $expected) "Unexpected $engine result."
            $after = & $ctl status | ConvertFrom-Csv | Where-Object Engine -eq $engine
            Assert-Guest ($result.ProcessId -eq $slot.Worker -and $after.Hits -eq '1' -and
                $after.Controller -eq $manager.Id) "$engine did not use the logon worker. $($after.Miss)"
        }
    } finally {
        $manager.Dispose()
    }

    'PASS real guest sign-in, machine task, both saved commands consumed the advertised workers.'
    return
}

Confirm-CleanGuest $module
foreach ($engine in 'pwsh', 'powershell') {
    $file = Join-Path $data "$engine.exe"
    $result = & $file
    $expected = if ($engine -eq 'pwsh') { 'pwsh/Core' } else { 'powershell/Desktop' }
    Assert-Guest ($LASTEXITCODE -eq 37 -and $result.Complete -and $result.Output[0] -ceq $expected) "Unexpected $engine fallback after removal."
}

'PASS both EXEs still work after removing an active machine installation and its user registration.'
