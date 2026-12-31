#Requires -Version 7.3

function Get-GuestDigest {
    param([string]$Value)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Value)))
}

function Get-GuestTreeState {
    param([string]$Path)

    if (!(Test-Path -LiteralPath $Path)) {
        return 'Absent'
    }

    $root = Get-Item -LiteralPath $Path -Force
    Assert-Guest (!$root.LinkType) 'Unexpected link in a tracked directory.'
    if (!$root.PSIsContainer) {
        return (Get-FileHash -LiteralPath $root.FullName).Hash
    }

    $lines = [Collections.Generic.List[string]]::new()
    foreach ($entry in Get-ChildItem -LiteralPath $root.FullName -Force -Recurse | Sort-Object FullName) {
        $relative = [IO.Path]::GetRelativePath($root.FullName, $entry.FullName)
        if ($entry.LinkType) {
            $lines.Add("link $relative")
        } elseif ($entry.PSIsContainer) {
            $lines.Add("dir $relative")
        } else {
            $lines.Add("$relative $((Get-FileHash -LiteralPath $entry.FullName).Hash)")
        }
    }

    if (!$lines.Count) {
        return 'Empty'
    }

    "$($lines.Count) entries $(Get-GuestDigest ($lines -join [char]10))"
}

function Get-GuestRegistryState {
    param([string]$Path)

    if (!(Test-Path -LiteralPath $Path)) {
        return 'Absent'
    }

    $key = Get-Item -LiteralPath $Path
    $values = foreach ($name in $key.GetValueNames() | Sort-Object) {
        $value = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        "$name $($key.GetValueKind($name)) $($value -join [char]0)"
    }

    Get-GuestDigest ($values -join [char]10)
}

function Add-GuestShellState {
    param([Collections.IDictionary]$State, [bool]$Machine)

    $moduleHome = Join-Path $env:ProgramFiles 'PowerShell\Modules'
    $State['Machine.Modules'] = Get-GuestTreeState $moduleHome
    $State['Machine.Module'] = Get-GuestTreeState "$moduleHome\PwshPushpin"
    $State['Machine.ProgramData'] = Get-GuestTreeState "$env:ProgramData\PwshPushpin"
    $State['Machine.CommonStart'] = Get-GuestTreeState "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\PwshPushpin"
    $State['Machine.Environment'] = Get-GuestRegistryState 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
    $State['Machine.Run'] = Get-GuestRegistryState 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
    $State['Machine.RunOnce'] = Get-GuestRegistryState 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce'
    $State['User.Environment'] = Get-GuestRegistryState 'HKCU:\Environment'
    $State['User.Run'] = Get-GuestRegistryState 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
    $State['User.RunOnce'] = Get-GuestRegistryState 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce'
    $State['User.Local'] = Get-GuestTreeState "$env:LOCALAPPDATA\PwshPushpin"
    $State['User.Roaming'] = Get-GuestTreeState "$env:APPDATA\PwshPushpin"
    $State['User.Start'] = Get-GuestTreeState "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\PwshPushpin"
    $State['User.PowerShell'] = Get-GuestTreeState (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'PowerShell')
    $State['User.WindowsPowerShell'] = Get-GuestTreeState (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WindowsPowerShell')
    $State['User.Module'] = Get-GuestTreeState (Get-PushpinUserDirectory)
    $State['User.Modules'] = Get-GuestTreeState (Split-Path -Parent (Get-PushpinUserDirectory))

    foreach ($label in 'Environment','Run') {
        $path = if ($label -eq 'Environment') { 'HKCU:\Environment' } else { 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' }
        if (Test-Path -LiteralPath $path) {
            $key = Get-Item -LiteralPath $path
            $State["User.$label.Names"] = ($key.GetValueNames() | Sort-Object) -join ','
            foreach ($item in $key.GetValueNames()) {
                $value = $key.GetValue($item, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                $State["User.$label.Item.$item"] = Get-GuestDigest "$($key.GetValueKind($item)) $($value -join [char]0)"
            }
        }
    }

    foreach ($scope in 'User','Machine') {
        foreach ($name in 'Path','PSModulePath') {
            $State["$scope.$name"] = Get-GuestDigest ([Environment]::GetEnvironmentVariable($name, $scope))
        }
    }

    foreach ($folder in 'User', 'Machine') {
        if ($folder -eq 'Machine' -and !$Machine) {
            continue
        }

        $temp = if ($folder -eq 'User') { [IO.Path]::GetTempPath() } else { "$env:windir\Temp" }
        $State["$folder.Reservations"] = Get-GuestTreeState (Join-Path $temp 'PwshPushpin.Reservations')
        $matching = @(Get-ChildItem -LiteralPath $temp -Force | Where-Object { $_.Name -match '^PwshPushpin(?:[-.]|$)|^Pushpin\.' })
        $State["$folder.TempEntries"] = $matching.Count
        $State["$folder.TempNames"] = Get-GuestDigest (($matching.Name | Sort-Object) -join [char]10)
    }

    $tasks = @(Get-GuestRegistrations)
    $State['Scheduler.Count'] = $tasks.Count
    $State['Scheduler.Definitions'] = Get-GuestDigest (($tasks.Xml | Sort-Object) -join [char]10)
    $State['Processes.Managers'] = @(Get-Process -Name Pushpin.Controller -ErrorAction SilentlyContinue).Count
    $State['Processes.Startup'] = @(Get-Process -Name Pushpin.Startup -ErrorAction SilentlyContinue).Count
    $processes = @(Get-CimInstance Win32_Process -Filter "Name='pwsh.exe' OR Name='powershell.exe'" -Property CommandLine,ProcessId |
        Where-Object { $_.CommandLine -match 'PwshPushpin-[a-f0-9]{32}[\\/]' })
    $State['Processes.Workers'] = $processes.Count
    $State['Shell.Discoverable'] = @(Get-Module -Name PwshPushpin -ListAvailable).Count

    if (!$Machine) {
        return
    }

    $State['Machine.PowerShellHome'] = Get-GuestTreeState $PSHOME
    $State['Machine.Services'] = @(Get-CimInstance Win32_Service -Property Name,PathName |
        Where-Object { $_.Name -match 'PwshPushpin|^Pushpin\.' -or $_.PathName -match 'PwshPushpin|Pushpin\.Controller' }).Count
    $State['Scheduler.Files'] = @(Get-ChildItem -LiteralPath "$env:SystemRoot\System32\Tasks" -Force -Filter 'PwshPushpin.Login.*').Count
    $cache = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache'
    $State['Scheduler.Tree'] = @(Get-ChildItem -LiteralPath "$cache\Tree" | Where-Object PSChildName -like 'PwshPushpin.Login.*').Count
    $State['Scheduler.Index'] = @(Get-ChildItem -LiteralPath "$cache\Tasks" | Where-Object {
        [string]$_.GetValue('Path') -like '\PwshPushpin.Login.*'
    }).Count

    $pending = (Get-Item -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager').GetValue('PendingFileRenameOperations')
    $State['Machine.PendingFiles'] = @($pending | Where-Object { $_ -match 'PwshPushpin|Pushpin\.(Controller|Startup)' }).Count
}

function ConvertTo-InstallerKey {
    param([string]$Code)

    $hex = ([guid]$Code).ToString('N').ToUpperInvariant()
    $order = 7..0 + 11..8 + 15..12
    for ($i = 16; $i -lt 32; $i += 2) {
        $order += ($i + 1), $i
    }

    -join $hex.ToCharArray()[$order]
}

function Get-InstallerField {
    param([object]$Database, [string]$Query)

    $view = $Database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $Database, @($Query))
    try {
        $null = $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
        while ($item = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)) {
            $item.GetType().InvokeMember('StringData', 'GetProperty', $null, $item, @(1))
        }
    } finally {
        $null = $view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)
    }
}

function Add-GuestInstallerState {
    param([Collections.IDictionary]$State, [string]$Msi)

    $api = New-Object -ComObject WindowsInstaller.Installer
    $db = $api.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $api, @($Msi, [int]0))
    $id = Get-InstallerField $db 'SELECT `Value` FROM `Property` WHERE `Property` = ''ProductCode'''
    $upgrade = Get-InstallerField $db 'SELECT `Value` FROM `Property` WHERE `Property` = ''UpgradeCode'''
    $components = @(Get-InstallerField $db 'SELECT `ComponentId` FROM `Component`')
    Assert-Guest ($components.Count -eq @(Get-PushpinFileList).Count) 'Missing component identifiers.'
    $key = ConvertTo-InstallerKey $id
    $upgradeKey = ConvertTo-InstallerKey $upgrade
    $machine = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion'
    $data = "$machine\Installer\UserData\S-1-5-18"
    $classes = 'HKLM:\SOFTWARE\Classes\Installer'
    $State['MSI.ProductState'] = [int]$api.GetType().InvokeMember('ProductState', 'GetProperty', $null, $api, @($id))
    $State['MSI.Uninstall'] = Test-Path -LiteralPath "$machine\Uninstall\$id"
    $State['MSI.Uninstall32'] = Test-Path -LiteralPath "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$id"
    $State['MSI.UserUninstall'] = Test-Path -LiteralPath "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\$id"
    $State['MSI.Product'] = Test-Path -LiteralPath "$classes\Products\$key"
    $State['MSI.Features'] = Test-Path -LiteralPath "$classes\Features\$key"
    $State['MSI.Upgrade'] = Test-Path -LiteralPath "$classes\UpgradeCodes\$upgradeKey"
    $State['MSI.UserData'] = Test-Path -LiteralPath "$data\Products\$key"
    $State['MSI.UpgradeIndex'] = Test-Path -LiteralPath "$machine\Installer\UpgradeCodes\$upgradeKey"
    $State['MSI.ComponentKeys'] = @($components | Where-Object {
        Test-Path -LiteralPath "$data\Components\$(ConvertTo-InstallerKey $_)"
    }).Count
    $State['MSI.ComponentOwners'] = @($components | Where-Object {
        $path = "$data\Components\$(ConvertTo-InstallerKey $_)"
        (Test-Path -LiteralPath $path) -and $key -in (Get-Item -LiteralPath $path).GetValueNames()
    }).Count
    $State['MSI.CacheDirectory'] = Get-GuestTreeState "$env:windir\Installer\$id"
    $State['MSI.PackageCache'] = Get-GuestTreeState "$env:ProgramData\Package Cache\$id"
    $cache = @(Get-ChildItem -LiteralPath "$env:windir\Installer" -Force -File -Filter '*.msi' |
        Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Length)" })
    $State['MSI.CacheCount'] = $cache.Count
    $State['MSI.CacheInventory'] = Get-GuestDigest ($cache -join [char]10)
    if ($State['MSI.UserData']) {
        $file = (Get-Item -LiteralPath "$data\Products\$key\InstallProperties").GetValue('LocalPackage')
        Assert-Guest ($file -and (Test-Path -LiteralPath $file -PathType Leaf)) 'No installed MSI cache evidence.'
        $State['MSI.CachedName'] = [IO.Path]::GetFileName($file)
    }
}

function Save-InstallState {
    param([string]$Name, [string]$Baseline, [switch]$Machine)

    $state = [ordered]@{}
    Add-GuestShellState $state $Machine.IsPresent
    if ($Machine) {
        Add-GuestInstallerState $state $Msi
        $state['NativeImage.Roots'] = @(Get-GuestNativeImageRoot) -join '|'
    }

    $state | ConvertTo-Json | Set-Content -LiteralPath "$audit\$Name.json" -Encoding utf8
    "CAPTURE $Name $($state.Count) checks, scheduler $($state['Scheduler.Count']), managers $($state['Processes.Managers']), workers $($state['Processes.Workers']), module $($state['Shell.Discoverable']), reservations $($state['User.Reservations'])."
    if (!$Baseline) {
        return
    }

    $before = Get-Content -LiteralPath "$audit\$Baseline.json" -Raw | ConvertFrom-Json -AsHashtable
    $keys = @(@($state.Keys) + @($before.Keys) | Sort-Object -Unique)
    $different = @(foreach ($key in $keys) {
        if ($state[$key] -cne $before[$key]) {
            "DIFF $Name $key [$($before[$key])] -> [$($state[$key])]"
        }
    })

    if ($different.Count) {
        $different
    } else {
        "PASS $Name equals $Baseline on $($keys.Count) tracked items."
    }
}

function Test-InstalledFootprint {
    param([string]$Name, [switch]$Machine)

    $active = Get-Content -LiteralPath "$audit\$Name.json" -Raw | ConvertFrom-Json -AsHashtable
    Assert-Guest ($active['Scheduler.Count'] -ge 1 -and $active['Processes.Managers'] -eq 1 -and
        $active['Shell.Discoverable'] -ge 1 -and $active['Processes.Workers'] -ge 1) 'The live controls were missing.'
    if ($Machine) {
        $adapter = Join-Path $systemRoot "$($release.Version)\Private\Launcher\Pushpin.Startup.exe"
        Assert-Guest ($active['NativeImage.Roots'] -eq $adapter) 'Missing or unexpected x64 native image registration.'
        Assert-Guest ($active['MSI.ProductState'] -eq 5 -and $active['MSI.Uninstall'] -and $active['MSI.Product'] -and
            $active['MSI.UserData'] -and $active['MSI.CachedName'] -and
            $active['MSI.ComponentOwners'] -eq @(Get-PushpinFileList).Count -and
            $active['Scheduler.Files'] -gt 0 -and $active['Scheduler.Tree'] -gt 0 -and
            $active['Scheduler.Index'] -gt 0) 'The machine controls were missing.'
    }

    "PASS positive control $Name."
}
