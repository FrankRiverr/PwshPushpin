#Requires -Version 7.3
# Administrative extraction only. Never use /i or /x on the build host.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Msi,
    [string]$Image,
    [ValidatePattern('^[A-F0-9]{64}$')][string]$ExpectedDigest,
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

function Read-Table([string]$Query, [int]$Count) {
    $view = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, @($Query))
    try {
        $null = $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)

        while ($row = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)) {
            $vals = foreach ($num in 1..$Count) {
                $row.GetType().InvokeMember('StringData', 'GetProperty', $null, $row, @($num))
            }

            $vals -join '|'
        }
    } finally {
        $null = $view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)
    }
}

function Test-Database([string]$Path) {
    $ins = New-Object -ComObject WindowsInstaller.Installer
    $db = $ins.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $ins, @($Path, [int]0))
    $tables = Read-Table 'SELECT `Name` FROM `_Tables`' 1

    foreach ($table in 'CustomAction', 'Environment', 'Registry', 'RemoveFile', 'RemoveRegistry', 'ServiceInstall', 'ServiceControl', 'Shortcut') {
        if ($table -in $tables) {
            throw "Unexpected MSI table $table"
        }
    }

    $properties = Read-Table 'SELECT `Property`, `Value` FROM `Property`' 2
    $family = '{BEA4F336-AA6F-43C2-B338-7162F68C364B}'

    $version = $pkg.Version.ToString()
    foreach ($pair in 'ALLUSERS|1', "UpgradeCode|$family", "ProductName|PwshPushpin $version (x64)",
        "ProductVersion|$version", "PUSHPIN_RELEASE|$version") {
        if ($pair -cnotin $properties) {
            throw "Missing property $pair."
        }
    }

    $hashProperty = @($properties -cmatch '^PUSHPIN_PAYLOAD_SHA256\|[A-F0-9]{64}$')
    if ($hashProperty.Count -ne 1) {
        throw 'Missing or invalid module digest.'
    }

    $digest = $hashProperty[0].Split('|')[1]
    if ($ExpectedDigest -and $digest -cne $ExpectedDigest) {
        throw 'MSI payload identity differs from the staged module.'
    }

    $dialogs = Read-Table 'SELECT `Dialog` FROM `Dialog`' 1
    foreach ($id in 'ConfirmPushpin', 'ProgressDlg', 'ExitDialog', 'MaintenanceWelcomeDlg', 'MaintenanceTypeDlg') {
        if ($id -notin $dialogs) {
            throw "Missing installer dialog $id."
        }
    }

    $sequence = Read-Table 'SELECT `Action`, `Condition`, `Sequence` FROM `InstallUISequence` ORDER BY `Sequence`' 3
    $confirm = @($sequence -match '^ConfirmPushpin\|NOT Installed AND UILevel = 5\|')
    $progress = @($sequence -match '^ProgressDlg\|')
    if ($confirm.Count -ne 1 -or $progress.Count -ne 1 -or
        [int]$confirm[0].Split('|')[2] -ge [int]$progress[0].Split('|')[2]) {
        throw 'Unexpected full-UI installation sequence.'
    }

    $buttons = Read-Table 'SELECT `Dialog_`, `Control_`, `Event`, `Argument` FROM `ControlEvent`' 4
    if ('ConfirmPushpin|Install|EndDialog|Return' -notin $buttons -or 'ConfirmPushpin|Cancel|EndDialog|Exit' -notin $buttons) {
        throw 'Missing installation confirmation actions.'
    }

    $upgrades = Read-Table 'SELECT * FROM `Upgrade`' 7
    if ("$family||$version|1033|1||WIX_UPGRADE_DETECTED" -cnotin $upgrades -or
        "$family|$version||1033|2||WIX_DOWNGRADE_DETECTED" -cnotin $upgrades) {
        throw 'Wrong major upgrade rules.'
    }

    $conditions = Read-Table 'SELECT `Condition` FROM `LaunchCondition`' 1
    if ('NOT WIX_DOWNGRADE_DETECTED' -cnotin $conditions -or !($conditions -match 'NOT PUSHPIN_EXISTING')) {
        throw 'Missing installation guard.'
    }

    $seq = Read-Table 'SELECT `Action` FROM `InstallExecuteSequence` ORDER BY `Sequence`' 1
    $order = -1

    foreach ($action in 'FindRelatedProducts', 'AppSearch', 'LaunchConditions', 'InstallInitialize', 'RemoveExistingProducts', 'InstallFiles', 'InstallFinalize') {
        $next = [array]::IndexOf($seq, $action)
        if ($next -le $order) {
            throw "Missing or out-of-order action $action."
        }

        $order = $next
    }

    $files = @(Read-Table 'SELECT `File` FROM `File`' 1)
    $components = @(Read-Table 'SELECT `Attributes`, `KeyPath` FROM `Component`' 2)
    if ($files.Count -ne $pkg.Files.Count -or $components.Count -ne $files.Count) {
        throw 'Unexpected file/component count.'
    }

    foreach ($file in $files) {
        if ("256|$file" -cnotin $components) {
            throw "Missing x64 file key for $file."
        }
    }

    Write-Host 'PASS MSI dialogs, standard actions, x64 components, versions and upgrade rules.'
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

    $reader = [Reflection.AssemblyName]::GetAssemblyName("$ModuleDir\Private\ScriptReader\Pushpin.ScriptReader.dll")
    if ($reader.Version.ToString(3) -cne $pkg.Version.ToString()) {
        throw 'The packaged editor version differs from the module version.'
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
$moduleDigest = Test-Database $msiPath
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
