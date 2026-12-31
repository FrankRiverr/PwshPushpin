#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedComputer,
    [Parameter(Mandatory)][ValidateSet('MachineBefore','MachineLive','MachineAfter','MachineBoot','MachineFinal','MachineRetry','UserBefore',
        'UserLive','UserAfter','UserSource','UserBoot','UserFinal','UserRetry')][string]$Phase,
    [Parameter(Mandatory)][string]$Msi
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
. "$PSScriptRoot\GuestInstallState.ps1"
. "$PSScriptRoot\..\installer\Common.ps1"
$machine = $Phase.StartsWith('Machine')
Confirm-GuestEnvironment $ExpectedComputer $machine
$repo = Split-Path -Parent $PSScriptRoot
$audit = [IO.Directory]::CreateDirectory("$repo\lab\uninstall").FullName
$release = Get-PushpinReleaseInfo "$repo\PwshPushpin"
$systemRoot = Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin'
$userRoot = Get-PushpinUserDirectory
$relativeLauncher = "$($release.Version)\Private\Launcher\Pushpin.Controller.exe"

function Test-SourceRemoval {
    param([string]$Case, [switch]$Prewarm)

    $install = "$repo\installer\Install-CurrentUser.ps1"
    $remove = "$repo\installer\Uninstall-CurrentUser.ps1"
    [string[]]$options = @()
    if ($Prewarm) {
        $options = @('-Prewarm')
    }

    $base = $Case + 'Before'
    $live = $Case + 'Live'
    $after = $Case + 'After'
    Save-InstallState -Name $base
    $controller = Join-Path $userRoot $relativeLauncher
    $installed = $false
    try {
        & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File $install @options | Out-Null
        Assert-Guest (!$LASTEXITCODE -and (Test-Path -LiteralPath $controller)) 'Per-user installation failed.'
        $installed = $true
        if ($Prewarm) {
            $manager = Test-GuestLogon $controller
            $manager.Dispose()
        }

        Save-InstallState -Name $live
        if ($Prewarm) {
            Test-InstalledFootprint $live
        }
    } finally {
        if ($installed) {
            & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File $remove
            Assert-Guest (!$LASTEXITCODE) 'Per-user removal failed.'
        }
    }

    Save-InstallState -Name $after -Baseline $base
}

switch ($Phase) {
    { $_ -in 'UserRetry','MachineRetry' } {
        Save-InstallState ($Phase + 'Before') -Machine:$machine
        $root = [IO.DirectoryInfo]::new($userRoot)
        if ($root.Exists) {
            $files = $root.GetFileSystemInfos()
            Assert-Guest (!$root.LinkTarget -and $files.Length -eq 1 -and !$files[0].LinkTarget -and
                $files[0].Name -ceq '.source-directories') 'A retry requires only the source ownership record.'

            & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$repo\installer\Install-CurrentUser.ps1" | Out-Null
            Assert-Guest (!$LASTEXITCODE) 'Source reinstall failed.'
            & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$repo\installer\Uninstall-CurrentUser.ps1"
            Assert-Guest (!$LASTEXITCODE) 'Source uninstall after reinstall failed.'
            'PASS existing source record handled by ordinary reinstall and uninstall.'
        }

        Confirm-CleanGuest $userRoot
        Save-InstallState ($Phase + 'After') -Machine:$machine
    }
    'MachineBefore' {
        Confirm-CleanGuest $systemRoot
        Save-InstallState $Phase -Machine
    }
    'MachineLive' {
        Save-InstallState $Phase -Machine
        Test-InstalledFootprint $Phase -Machine
    }
    { $_ -in 'MachineAfter','MachineBoot','MachineFinal' } {
        Save-InstallState $Phase MachineBefore -Machine
        $active = Get-Content -LiteralPath "$audit\MachineLive.json" -Raw | ConvertFrom-Json -AsHashtable
        $name = $active['MSI.CachedName']
        Assert-Guest ($name -match '^[A-Za-z0-9]+\.msi$') 'Invalid registered cache name.'
        Assert-Guest (!(Test-Path -LiteralPath "$env:windir\Installer\$name")) 'The exact registered MSI cache file survived uninstall.'
        'PASS the registered LocalPackage file is absent.'
        $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'MsiInstaller' } |
            Where-Object { $_.Message -match 'PwshPushpin' })
        "HISTORY Windows records retained for this product $($events.Count)."
    }
    'UserBefore' {
        Confirm-CleanGuest $userRoot
        Save-InstallState $Phase
    }
    'UserLive' {
        $controller = Join-Path $systemRoot $relativeLauncher
        Set-GuestRegistration $controller $true
        $manager = Test-GuestLogon $controller
        $manager.Dispose()
        Save-InstallState $Phase
        Test-InstalledFootprint $Phase
    }
    'UserAfter' {
        Save-InstallState $Phase UserBefore
    }
    'UserSource' {
        Assert-Guest (!(Test-Path -LiteralPath $userRoot)) 'An existing user module would be disturbed.'
        & "$PSScriptRoot\GuestSourceTree.ps1" -ExpectedComputer $ExpectedComputer
        Test-SourceRemoval 'Default'
        Test-SourceRemoval 'Prewarm' -Prewarm

        $modules = Split-Path -Parent $userRoot
        $profileDirectory = Split-Path -Parent $modules
        $fixture = @(@($userRoot, $modules, $profileDirectory) | Where-Object { !(Test-Path -LiteralPath $_) })
        try {
            $null = [IO.Directory]::CreateDirectory($profileDirectory)
            Test-SourceRemoval 'Profile'

            $null = [IO.Directory]::CreateDirectory($modules)
            Test-SourceRemoval 'Modules'

            $null = [IO.Directory]::CreateDirectory($userRoot)
            Test-SourceRemoval 'Existing'
        } finally {
            foreach ($path in $fixture) {
                $directory = [IO.DirectoryInfo]::new($path)
                if ($directory.Exists -and !$directory.LinkTarget -and !$directory.GetFileSystemInfos().Length) {
                    $directory.Delete($false)
                }
            }
        }

        Save-InstallState $Phase UserBefore
    }
    { $_ -in 'UserBoot','UserFinal' } {
        Save-InstallState $Phase UserBefore
    }
}
