#Requires -Version 7.3
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ExpectedComputer)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
. "$PSScriptRoot\..\installer\Common.ps1"
Confirm-GuestEnvironment $ExpectedComputer $false
$base = Get-PushpinUserDirectory
Confirm-CleanGuest $base
$pkg = Get-PushpinReleaseInfo "$PSScriptRoot\..\PwshPushpin"
$module = Join-Path $base $pkg.Version.ToString()
$controller = Join-Path $module 'Private\Launcher\Pushpin.Controller.exe'
$install = "$PSScriptRoot\..\installer\Install-CurrentUser.ps1"
$uninstall = "$PSScriptRoot\..\installer\Uninstall-CurrentUser.ps1"

$owned = $false
$placeholder = $null
try {
    $null = & $install -Prewarm
    $owned = $true
    Test-GuestRegistration $controller $true
    $registered = @(Get-GuestRegistrations)[0]
    $name = $registered.Name
    $registered.Enabled = $false
    $status = & $controller registration
    Assert-Guest (!$LASTEXITCODE -and $status -ceq "Disabled: $name") 'External disablement was not reported.'
    Set-GuestRegistration $controller $true
    'PASS a user-disabled registration can be enabled again explicitly.'
    Set-GuestRegistration $controller $false
    $digest = Get-PushpinModuleDigest $module

    $placeholder = New-GuestConflict $name

    foreach ($operation in 'register', 'unregister', 'registration') {
        $null = & $controller $operation 2>$null
        Assert-Guest ($LASTEXITCODE -eq 1) "Unexpected result for $operation on an unrelated task."
        Confirm-GuestConflict $placeholder
    }

    $rejected = $false
    try {
        & $uninstall
    } catch {
        $rejected = $_.Exception.Message -like '*Another task owns*'
    }

    Confirm-GuestConflict $placeholder
    Assert-Guest ($rejected -and (Get-PushpinModuleDigest $module) -ceq $digest) 'A conflicting registration caused a partial uninstall.'
} finally {
    if ($placeholder) {
        Confirm-GuestConflict $placeholder -Remove
    }

    if ($owned) {
        & $uninstall
    }
}

Confirm-CleanGuest $module
'PASS registration, inspection, removal and source uninstall leave an unrelated same-name task intact.'
