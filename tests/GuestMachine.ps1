#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedComputer,
    [Parameter(Mandatory)][string]$Msi,
    [string]$PreviousMsi,
    [string]$MigrationMsi,
    [switch]$Coexist
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
. "$PSScriptRoot\..\installer\Common.ps1"
Confirm-GuestEnvironment $ExpectedComputer $true

function Read-Installer {
    param([string]$Path)

    $file = Get-Item -LiteralPath $Path
    $hash = (Get-FileHash -LiteralPath $file.FullName).Hash
    Assert-Guest ($file.Extension -eq '.msi' -and !$file.LinkType -and
        $hash -ceq ([IO.File]::ReadAllText("$($file.FullName).sha256").Trim() -split '\s+')[0]) 'Check the supplied MSI digest.'
    $msiApi = New-Object -ComObject WindowsInstaller.Installer
    $db = $msiApi.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $msiApi, @($file.FullName, [int]0))
    $view = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db,
        @('SELECT `Property`, `Value` FROM `Property`'))
    $properties = @{}
    try {
        $null = $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
        while ($row = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)) {
            $key = $row.GetType().InvokeMember('StringData', 'GetProperty', $null, $row, @(1))
            $properties[$key] = $row.GetType().InvokeMember('StringData', 'GetProperty', $null, $row, @(2))
        }
    } finally {
        $null = $view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)
    }

    Assert-Guest ($properties.UpgradeCode -eq '{BEA4F336-AA6F-43C2-B338-7162F68C364B}' -and
        $properties.ProductCode -match '^\{[A-Fa-f0-9-]{36}\}$' -and $properties.PUSHPIN_PAYLOAD_SHA256 -cmatch '^[A-F0-9]{64}$') 'Unexpected installer identity.'
    [pscustomobject]@{
        File = $file.FullName
        Code = $properties.ProductCode
        Version = $properties.PUSHPIN_RELEASE
        ProductVersion = [version]$properties.ProductVersion
        Digest = $properties.PUSHPIN_PAYLOAD_SHA256
    }
}

function Get-TreeFingerprint {
    param([string]$Path)

    $files = [IO.Directory]::GetFiles($Path, '*', [IO.SearchOption]::AllDirectories)
    [Array]::Sort($files, [StringComparer]::Ordinal)
    $list = [Text.StringBuilder]::new()

    foreach ($file in $files) {
        $handle = [IO.File]::OpenRead($file)
        try {
            $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($handle))
        } finally {
            $handle.Dispose()
        }

        $null = $list.AppendLine("$([IO.Path]::GetRelativePath($Path, $file)) $digest")
    }

    $hash = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($list.ToString()))
    "$($files.Length) files, SHA-256 $([Convert]::ToHexString($hash))"
}

function Assert-LoginPreflight {
    param([string]$Label)

    $file = Join-Path $logs "$Label.log"
    $log = [IO.File]::ReadAllText($file)
    Assert-Guest ($log -match 'CheckPushpinLogin' -and
        $log -notmatch ':\s+(InstallInitialize|RegisterPushpin|InstallFinalize)\b|Executing op: (Header|ProductInfo)\(') "Conflict reached the installer transaction in $Label."
    Assert-Guest ((Get-TreeFingerprint $PSHOME) -ceq $engineHash) "Engine files changed in $Label."
    "PASS $Label stopped before InstallInitialize with the PowerShell installation intact."
}

function Invoke-GuestMsi {
    param([string]$Action, $Package, [string]$Label, [string[]]$Properties, [int[]]$Accepted = @(0))

    $target = if ($Action -eq '/i') { $Package.File } else { $Package.Code }
    $log = Join-Path $logs "$Label.log"
    $arguments = @($Action, ('"' + $target + '"'), '/qn', '/norestart', '/L*v', ('"' + $log + '"')) + $Properties
    $process = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -WindowStyle Hidden -ArgumentList $arguments -PassThru -Wait
    Assert-Guest ($process.ExitCode -in $Accepted) "MSI $Label exited $($process.ExitCode). See $log."
    foreach ($name in 'pwsh.exe', 'pwsh.dll', 'System.Reflection.Metadata.dll', 'System.Management.Automation.dll') {
        Assert-Guest ([IO.File]::Exists("$PSHOME\$name")) "Engine file missing after $Label, $name."
    }

    "PASS $Label, MSI status $($process.ExitCode)"
}

function Test-GuestImage {
    param([bool]$Installed)

    $roots = @(Get-GuestNativeImageRoot)
    if ($Installed) {
        Assert-Guest ($roots.Count -eq 1 -and $roots[0] -eq $adapter) 'Expected only the installed setup adapter as the NGen root.'
    } else {
        Assert-Guest (!$roots.Count) 'An NGen root survived removal or rollback.'
    }
}

function Test-GuestFiles {
    Test-GuestImage $true
    Assert-Guest ((Get-PushpinModuleDigest $directory) -ceq $candidate.Digest) 'Installed module differs from the recorded payload.'
}

$engineHash = Get-TreeFingerprint $PSHOME
"PowerShell reference $engineHash"
$pkg = Get-PushpinReleaseInfo "$PSScriptRoot\..\PwshPushpin"
$base = Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin'
$directory = Join-Path $base $pkg.Version.ToString()
$controller = Join-Path $directory 'Private\Launcher\Pushpin.Controller.exe'
$adapter = Join-Path $directory 'Private\Launcher\Pushpin.Startup.exe'
Confirm-CleanGuest $base
Test-GuestImage $false
$candidate = Read-Installer $Msi
Assert-Guest ($candidate.Version -ceq $pkg.Version.ToString() -and $candidate.ProductVersion -eq $pkg.Version) 'The MSI release must match the checked sources.'
$logs = [IO.Directory]::CreateDirectory("$PSScriptRoot\..\lab\machine-$([guid]::NewGuid().ToString('N').Substring(0,8))").FullName
if ($PreviousMsi) {
    $previous = Read-Installer $PreviousMsi
    Assert-Guest ($previous.Version -eq '1.0.0') 'Use the original 1.0.0 package as the reference.'
}

if ($MigrationMsi) {
    $migration = Read-Installer $MigrationMsi
    $priorVersion = [version]($migration.Version -split '-')[0]
    Assert-Guest ($priorVersion -gt [version]'1.0.0' -and $priorVersion -le $pkg.Version -and
        $migration.ProductVersion -lt $candidate.ProductVersion) 'Expected an earlier MSI with prewarm support.'
    $priorPath = Join-Path $base $priorVersion.ToString()
    $priorController = Join-Path $priorPath 'Private\Launcher\Pushpin.Controller.exe'
}

if ($Coexist) {
    $userRoot = Get-PushpinUserDirectory
    $userDirectory = Join-Path $userRoot $pkg.Version.ToString()
    $userController = Join-Path $userDirectory 'Private\Launcher\Pushpin.Controller.exe'
    Assert-Guest (!(Test-Path -LiteralPath $userRoot)) 'A current-user module is already present.'
}

"Guest logs $logs"
$owned = $null
$userOwned = $false
try {
    Invoke-GuestMsi /i $candidate InvalidChoice @('PUSHPIN_PREWARM=invalid') @(1603)
    Assert-Guest (!(Test-Path -LiteralPath $directory) -and @(Get-GuestRegistrations).Count -eq 0) 'An invalid selection changed the guest.'

    if ($previous) {
        Invoke-GuestMsi /i $previous Original
        $owned = $previous
        Assert-Guest (Test-Path -LiteralPath "$base\1.0.0\PwshPushpin.psd1") 'Original package missing.'
    }

    Add-Type -Path "$PSScriptRoot\InstallerRollback.cs"
    [PwshPushpin.Tests.InstallerRollback]::Test($candidate.File, $adapter, $false)
    Test-GuestImage $false
    if ($previous) {
        Assert-Guest (Test-Path -LiteralPath "$base\1.0.0\PwshPushpin.psd1") 'Rollback did not restore the original module.'
    }

    'PASS rolled back install or upgrade without registering a native image.'
    Invoke-GuestMsi /i $candidate Default
    $owned = $candidate
    Test-GuestFiles
    Assert-Guest (!(Test-Path -LiteralPath "$base\1.0.0\PwshPushpin.psd1")) 'Old files survived the upgrade.'
    Test-GuestRegistration $controller $false
    if ($previous) {
        Invoke-GuestMsi /i $previous RejectDowngrade @() @(1603)
        Test-GuestFiles
        Test-GuestRegistration $controller $false
    }

    [PwshPushpin.Tests.InstallerRollback]::Test($candidate.File, $adapter, $true)
    Test-GuestFiles
    'PASS rolled back removal with the installed files and native image intact.'

    Set-GuestRegistration $controller $true
    Invoke-GuestMsi /fa $candidate RepairEnabled
    Test-GuestFiles
    Test-GuestRegistration $controller $true
    Set-GuestRegistration $controller $false
    Invoke-GuestMsi /fa $candidate RepairDisabled
    Test-GuestRegistration $controller $false
    Set-GuestRegistration $controller $true
    $registrationName = @(Get-GuestRegistrations)[0].Name
    Invoke-GuestMsi /x $candidate RemoveManual
    $owned = $null
    Test-GuestImage $false
    Confirm-CleanGuest $directory

    $conflict = New-GuestConflict $registrationName
    try {
        Invoke-GuestMsi /i $candidate ConflictingTask @('PUSHPIN_PREWARM=1') @(1603)
        Confirm-GuestConflict $conflict
        Assert-LoginPreflight ConflictingTask
        if ($previous) {
            Invoke-GuestMsi /i $previous RestoreOriginal
            $owned = $previous
            $original = Get-TreeFingerprint "$base\1.0.0"
            Invoke-GuestMsi /i $candidate ConflictingUpgrade @('PUSHPIN_PREWARM=1') @(1603)
            Assert-LoginPreflight ConflictingUpgrade
            Confirm-GuestConflict $conflict
            Assert-Guest ((Get-TreeFingerprint "$base\1.0.0") -ceq $original -and
                !(Test-Path -LiteralPath $directory)) 'Conflict changed a previous installation.'
            Invoke-GuestMsi /x $previous RemoveOriginal
            $owned = $null
        }
    } finally {
        if (Test-Path -LiteralPath "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($candidate.Code)") {
            $owned = $candidate
        }

        Confirm-GuestConflict $conflict -Remove
    }

    Assert-Guest (!$owned) 'Windows Installer retained a failed opt-in installation.'
    Confirm-CleanGuest $directory
    'PASS logon conflict preserves the unrelated task and any existing release.'

    Invoke-GuestMsi /i $candidate OptIn @('PUSHPIN_PREWARM=1')
    $owned = $candidate
    Test-GuestFiles
    Test-GuestRegistration $controller $true
    Set-GuestRegistration $controller $false
    Set-GuestRegistration $controller $true
    if ($Coexist) {
        $null = & "$PSScriptRoot\..\installer\Install-CurrentUser.ps1" -Prewarm
        $userOwned = $true
        Assert-Guest (@(Get-GuestRegistrations).Count -eq 2) 'Machine and source registrations collided.'
    }

    Invoke-GuestMsi /x $candidate RemoveOptIn
    $owned = $null
    Test-GuestImage $false
    if ($userOwned) {
        Test-GuestRegistration $userController $true
        & "$PSScriptRoot\..\installer\Uninstall-CurrentUser.ps1"
        $userOwned = $false
        'PASS MSI removal preserves the independent source registration'
    }

    Confirm-CleanGuest $directory
    if ($migration) {
        Invoke-GuestMsi /i $migration PrepareMigration @('PUSHPIN_PREWARM=1')
        $owned = $migration
        Test-GuestRegistration $priorController $true
        $name = @(Get-GuestRegistrations)[0].Name
        Invoke-GuestMsi /i $candidate Migrate
        $owned = $candidate
        Test-GuestFiles
        Test-GuestRegistration $controller $true
        if ($priorPath -ne $directory) {
            Assert-Guest (!(Test-Path -LiteralPath $priorPath)) 'The old version directory was left behind.'
        }

        Assert-Guest (@(Get-GuestRegistrations)[0].Name -ceq $name) 'Registration did not migrate to the new version.'
        Invoke-GuestMsi /x $candidate RemoveMigrated
        $owned = $null
        Confirm-CleanGuest $directory

        Invoke-GuestMsi /i $migration PrepareDisabledMigration @('PUSHPIN_PREWARM=1')
        $owned = $migration
        $task = @(Get-GuestRegistrations)[0]
        $task.Enabled = $false
        Invoke-GuestMsi /i $candidate MigrateDisabled
        $owned = $candidate
        Test-GuestFiles
        $current = @(Get-GuestRegistrations)
        $action = Join-Path (Split-Path -Parent $controller) 'Pushpin.Startup.exe'
        Assert-Guest ($current.Count -eq 1 -and !$current[0].Enabled -and $current[0].Name -ceq $name -and
            $current[0].Definition.Actions.Item(1).Path -eq $action) 'Upgrade re-enabled or orphaned a disabled registration.'
        Invoke-GuestMsi /x $candidate RemoveDisabled
        $owned = $null
        Confirm-CleanGuest $directory
    }
} finally {
    if ($userOwned) {
        & "$PSScriptRoot\..\installer\Uninstall-CurrentUser.ps1"
    }

    if ($owned) {
        Invoke-GuestMsi /x $owned Cleanup
    }
}

Test-GuestImage $false
Assert-Guest ((Get-TreeFingerprint $PSHOME) -ceq $engineHash) 'Engine files changed during installation tests.'
"PASS PowerShell unchanged $engineHash"
'PASS real guest installation, task ownership, repair and uninstall'
