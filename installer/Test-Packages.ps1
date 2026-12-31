#Requires -Version 7.3
# Administrative extraction only. Never use /i or /x on the build host.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Msi,
    [string]$Image,
    [ValidatePattern('^[A-F0-9]{64}$')][string]$ExpectedDigest,
    [switch]$DatabaseOnly,
    [switch]$PassThru
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Common.ps1"
# Keep the synthetic TEMP short enough for the launcher's Win32 session
# directory, even when re-testing an MSI nested in a long checkout.
$lab = [IO.Path]::GetFullPath("$PSScriptRoot\..\lab")
$root = if ($lab.Length -gt 136) {
    [IO.Directory]::CreateTempSubdirectory('pushpin-qa-').FullName
} else {
    [IO.Directory]::CreateDirectory("$lab\wincheck-$([guid]::NewGuid().ToString("N").Substring(0,8))").FullName
}

Write-Host "Checks in $root"
$pkg = Get-PushpinReleaseInfo "$PSScriptRoot\..\PwshPushpin"

function Get-CheckedPackage([string]$Path) {
    $path = (Get-Item -LiteralPath $Path).FullName
    $sha = (Get-FileHash -LiteralPath $path).Hash
    if ($sha -cne ([IO.File]::ReadAllText("$path.sha256").Trim() -split '\s+')[0]) {
        throw "Digest mismatch for $path"
    }

    $path
}

function Read-Table {
    param($Database, [string]$Query, [int]$Count)

    $view = $Database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $Database, @($Query))
    try {
        $null = $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
        while ($row = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)) {
            try {
                $values = foreach ($num in 1..$Count) {
                    $row.GetType().InvokeMember('StringData', 'GetProperty', $null, $row, @($num))
                }

                $values -join '|'
            } finally {
                $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($row)
            }
        }
    } finally {
        try {
            $null = $view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)
        } finally {
            $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($view)
        }
    }
}

function Test-InstallerProperties {
    param($Database, $Package, $Family, $ExpectedDigest)

    $tables = Read-Table $Database 'SELECT `Name` FROM `_Tables`' 1

    foreach ($table in 'Environment', 'Registry', 'RemoveFile', 'RemoveRegistry', 'ServiceInstall', 'ServiceControl', 'Shortcut') {
        if ($table -in $tables) {
            throw "Unexpected MSI table $table"
        }
    }

    $Properties = Read-Table $Database 'SELECT `Property`, `Value` FROM `Property`' 2

    foreach ($pair in 'ALLUSERS|1', "UpgradeCode|$Family", "ProductVersion|$($Package.Version)", "PUSHPIN_RELEASE|$($Package.Version)") {
        if ($pair -cnotin $Properties) {
            throw "Missing property $pair."
        }
    }

    if (($Properties -match '^PUSHPIN_PREWARM\|') -or !($Properties -match '^SecureCustomProperties\|.*\bPUSHPIN_PREWARM\b')) {
        throw 'Logon registration must be opt-in and passed to the elevated installer.'
    }

    $hashProperty = @($Properties -cmatch '^PUSHPIN_PAYLOAD_SHA256\|[A-F0-9]{64}$')
    if ($hashProperty.Count -ne 1) {
        throw 'Missing or invalid module digest.'
    }

    $digest = $hashProperty[0].Split('|')[1]
    if ($ExpectedDigest -and $digest -cne $ExpectedDigest) {
        throw 'MSI payload identity differs from the staged module.'
    }

    $digest
}

function Test-InstallerActions {
    param($Database)

    $checkboxes = Read-Table $Database 'SELECT `Property`, `Value` FROM `CheckBox`' 2
    $controls = Read-Table $Database 'SELECT `Dialog_`, `Control`, `Type`, `Property` FROM `Control`' 4
    if ('PUSHPIN_PREWARM|1' -cnotin $checkboxes -or
            'ConfirmPushpin|Prewarm|CheckBox|PUSHPIN_PREWARM' -cnotin $controls) {
        throw 'The prewarm checkbox is missing or incorrectly bound.'
    }

    $actions = @(Read-Table $Database 'SELECT `Action`, `Type`, `Source`, `Target` FROM `CustomAction`' 4)
    $expected = @(
        'CheckPushpinLogin|2|PushpinSetupTool|check-login "[UserSID]"'
        'DrainPushpin|3074|PushpinSetupTool|msi drain'
        'RegisterPushpin|3586|PushpinSetupTool|msi install "[UserSID]"'
        'MigratePushpin|3586|PushpinSetupTool|msi install'
        'RemovePushpin|3586|PushpinSetupTool|msi remove'
        'PrepareNativeImage|3650|PushpinSetupTool|msi install-image'
        'RemoveNativeImage|3650|PushpinSetupTool|msi remove-image'
    )
    if (Compare-Object $expected $actions -CaseSensitive) {
        throw "Unexpected installer actions. $($actions -join ', ')"
    }

    $lifecycle = Read-Table $Database 'SELECT `Action`, `Condition` FROM `InstallExecuteSequence`' 2
    foreach ($rule in @(
        'CheckPushpinLogin|NOT Installed AND PUSHPIN_PREWARM = "1"'
        'DrainPushpin|Installed AND (REMOVE = "ALL" OR REINSTALL)'
        'RegisterPushpin|NOT Installed AND PUSHPIN_PREWARM = "1"'
        'MigratePushpin|NOT Installed AND WIX_UPGRADE_DETECTED AND NOT (PUSHPIN_PREWARM = "1")'
        'RemovePushpin|REMOVE = "ALL" AND NOT UPGRADINGPRODUCTCODE'
        'PrepareNativeImage|NOT (REMOVE = "ALL") AND (NOT Installed OR REINSTALL)'
        'RemoveNativeImage|REMOVE = "ALL"'
    )) {
        if ($rule -cnotin $lifecycle) {
            throw "Invalid installer condition. Expected $rule."
        }
    }
}

function Test-InstallerDialogs {
    param($Database)

    $messages = Read-Table $Database 'SELECT `Action`, `Description` FROM `ActionText`' 2
    foreach ($action in 'PrepareNativeImage', 'RemoveNativeImage') {
        if (!($messages -match "^$action\|\S")) {
            throw "Missing progress text for $action."
        }
    }

    $dialogs = Read-Table $Database 'SELECT `Dialog` FROM `Dialog`' 1
    foreach ($id in 'ConfirmPushpin', 'ProgressDlg', 'ExitDialog', 'MaintenanceWelcomeDlg', 'MaintenanceTypeDlg') {
        if ($id -notin $dialogs) {
            throw "Missing installer dialog $id."
        }
    }

    $sequence = Read-Table $Database 'SELECT `Action`, `Condition`, `Sequence` FROM `InstallUISequence` ORDER BY `Sequence`' 3
    $confirm = @($sequence -match '^ConfirmPushpin\|NOT Installed AND UILevel = 5\|')
    $progress = @($sequence -match '^ProgressDlg\|')
    if ($confirm.Count -ne 1 -or $progress.Count -ne 1 -or
        [int]$confirm[0].Split('|')[2] -ge [int]$progress[0].Split('|')[2]) {
        throw 'Unexpected full-UI installation sequence.'
    }

    $buttons = Read-Table $Database 'SELECT `Dialog_`, `Control_`, `Event`, `Argument` FROM `ControlEvent`' 4
    if ('ConfirmPushpin|Install|EndDialog|Return' -notin $buttons -or 'ConfirmPushpin|Cancel|EndDialog|Exit' -notin $buttons) {
        throw 'Missing installation confirmation actions.'
    }
}

function Test-InstallerUpgrade {
    param($Database, $Package, $Family)

    $upgrades = Read-Table $Database 'SELECT * FROM `Upgrade`' 7
    if ("$Family||$($Package.Version)|1033|1||WIX_UPGRADE_DETECTED" -cnotin $upgrades -or
        "$Family|$($Package.Version)||1033|2||WIX_DOWNGRADE_DETECTED" -cnotin $upgrades) {
        throw 'Wrong major upgrade rules.'
    }

    $conditions = Read-Table $Database 'SELECT `Condition` FROM `LaunchCondition`' 1
    if ('NOT WIX_DOWNGRADE_DETECTED' -cnotin $conditions -or !($conditions -match 'NOT PUSHPIN_EXISTING')) {
        throw 'Missing installation guard.'
    }

    $seq = Read-Table $Database 'SELECT `Action` FROM `InstallExecuteSequence` ORDER BY `Sequence`' 1
    $order = -1

    foreach ($action in 'FindRelatedProducts', 'AppSearch', 'LaunchConditions', 'CheckPushpinLogin', 'InstallInitialize', 'RemoveExistingProducts', 'DrainPushpin', 'RemoveFiles', 'InstallFiles', 'RegisterPushpin', 'MigratePushpin', 'RemovePushpin', 'PrepareNativeImage', 'RemoveNativeImage', 'InstallFinalize') {
        $next = [array]::IndexOf($seq, $action)
        if ($next -le $order) {
            throw "Missing or out-of-order action $action."
        }

        $order = $next
    }
}

function Test-InstallerComponents {
    param($Database, $Package)

    $files = @(Read-Table $Database 'SELECT `File` FROM `File`' 1)
    $components = @(Read-Table $Database 'SELECT `Attributes`, `KeyPath` FROM `Component`' 2)
    if ($files.Count -ne $Package.Files.Count -or $components.Count -ne $files.Count) {
        throw 'Unexpected file/component count.'
    }

    foreach ($file in $files) {
        if ("256|$file" -cnotin $components) {
            throw "Missing x64 file key for $file."
        }
    }
}

function Test-Database {
    param([string]$Path, $Package, $ExpectedDigest)

    $family = '{BEA4F336-AA6F-43C2-B338-7162F68C364B}'
    $installer = New-Object -ComObject WindowsInstaller.Installer
    $database = $null
    try {
        $database = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @($Path, [int]0))
        $digest = Test-InstallerProperties $database $Package $family $ExpectedDigest
        Test-InstallerActions $database
        Test-InstallerDialogs $database
        Test-InstallerUpgrade $database $Package $family
        Test-InstallerComponents $database $Package
    } finally {
        if ($null -ne $database) {
            $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($database)
        }

        $null = [Runtime.InteropServices.Marshal]::ReleaseComObject($installer)
    }

    Write-Host 'PASS MSI dialogs, logon registration, native image actions, x64 components, versions and upgrade rules.'
    $digest
}

function Test-Layout([string]$SearchRoot, [string]$ModuleDir) {
    if ((Get-PushpinModuleDigest $ModuleDir) -cne $moduleDigest) {
        throw 'Extracted file set differs from the MSI payload digest.'
    }

    $actual = Get-PushpinReleaseInfo $ModuleDir
    if ($actual.Version -ne $pkg.Version) {
        throw 'Extracted module version differs from the expected release.'
    }

    Write-Host "PASS MSI file digests ($($pkg.Files.Count) files)."

    foreach ($entry in 'New-Starter', 'Get-Starter', 'Set-Starter', 'Invoke-Starter') {
        $work = [IO.Directory]::CreateDirectory("$root\Msi-$entry").FullName

        foreach ($name in 'temp', 'user', 'local', 'roaming') {
            $null = [IO.Directory]::CreateDirectory("$work\$name")
        }

        $info = [Diagnostics.ProcessStartInfo]::new("$PSHOME\pwsh.exe")
        $info.WorkingDirectory = $work
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $info.RedirectStandardError = $true

        foreach ($arg in '-NoLogo', '-NoProfile', '-NonInteractive', '-File', "$PSScriptRoot\Test-ModuleLayout.ps1", $work,
            "$ModuleDir\PwshPushpin.psd1", $SearchRoot, $entry) {
            $info.ArgumentList.Add($arg)
        }

        $envMap = $info.Environment
        $envMap.Clear()

        foreach ($key in 'SystemRoot', 'SystemDrive', 'WINDIR', 'ComSpec', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432', 'USERNAME', 'USERDOMAIN', 'PATHEXT', 'PROCESSOR_ARCHITECTURE', 'ProgramData') {
            $value = [Environment]::GetEnvironmentVariable($key)
            if ($value) {
                $envMap[$key] = $value
            }
        }

        $envMap['Path'] = "$PSHOME;$env:SystemRoot\System32;$env:SystemRoot"
        $envMap['TEMP'] = $envMap['TMP'] = "$work\temp"
        $envMap['USERPROFILE'] = "$work\user"
        $envMap['LOCALAPPDATA'] = "$work\local"
        $envMap['APPDATA'] = "$work\roaming"
        $envMap['PSModulePath'] = "$SearchRoot;$PSHOME\Modules"
        $envMap['PSModuleAnalysisCachePath'] = "$work\module.cache"
        $envMap['POWERSHELL_TELEMETRY_OPTOUT'] = '1'
        $p = [Diagnostics.Process]::Start($info)
        try {
            $stdout = $p.StandardOutput.ReadToEndAsync()
            $stderr = $p.StandardError.ReadToEndAsync()
            if (!$p.WaitForExit(60000)) {
                $p.Kill($true)
                throw 'Package test timed out.'
            }

            Write-Host ($stdout.GetAwaiter().GetResult().Trim())
            $message = $stderr.GetAwaiter().GetResult()
            if ($p.ExitCode -or $message) {
                throw "MSI $entry failed. $message"
            }
        } finally {
            $p.Dispose()
        }
    }
}

$msiPath = Get-CheckedPackage $Msi
$moduleDigest = Test-Database $msiPath $pkg $ExpectedDigest
if ($DatabaseOnly) {
    return
}

if (!$Image) {
    $Image = "$root\image"
    $cmd = @('/a', ('"' + $msiPath + '"'), '/qn', '/norestart', ('TARGETDIR="' + $Image + '"'), '/L*v', ('"' + $root + '\extract.log"'))
    $p = Start-Process -FilePath "$env:WINDIR\System32\msiexec.exe" -WindowStyle Hidden -ArgumentList $cmd -Wait -PassThru
    if ($p.ExitCode) {
        throw "Administrative image failed with $($p.ExitCode). See $root\extract.log."
    }
} else {
    $Image = (Get-Item -LiteralPath $Image).FullName
}

$modules = "$Image\PFiles64\PowerShell\Modules"
$directory = "$modules\PwshPushpin\$($pkg.Version)"
Test-Layout $modules $directory
Write-Host 'PASS package checks. No system installation or registration was performed.'
if ($PassThru) {
    [pscustomobject]@{ Directory = $directory; Digest = $moduleDigest }
}
