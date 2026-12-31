$ErrorActionPreference = 'Stop'
$s = $global:__pushpinRuntime
$engineHost = [PwshPushpin.LocalEngine.Engine]::Open($s)
$engineHost.RestoreEnvironment($ExecutionContext.SessionState)
$stateData = $engineHost.Metadata
if ($stateData.Assemblies.Count) {
    $boundFiles = [PwshPushpin.Snapshot.AssemblyState]::LoadFiles($stateData.Assemblies)
}

$modules = $engineHost.Data.Modules
$aliasTable = $engineHost.Data.Aliases
$s.Applications = $stateData.Applications
$s.ImportedAliases = @{}
$items = $ExecutionContext.SessionState.InvokeProvider.Item
$autoLoad = $engineHost.Data.AutoLoad
$nativeMode = $engineHost.Data.NativeMode
$moduleHandles = @{}

foreach ($file in $modules) {
    $binding = $stateData.Imports[$file]
    $opts = @{}

    if ($binding.Prefix) {
        $opts.Prefix = $binding.Prefix
    }

    if ($binding -and $binding.ContainsKey('ExportFilters')) {
        # Filtering a single kind implicitly disables all the others.
        foreach ($kind in 'Function', 'Cmdlet', 'Alias', 'Variable') {
            if ($binding.ExportFilters.ContainsKey($kind)) {
                $opts[$kind] = [string[]]$binding.ExportFilters[$kind]
            } else {
                $opts[$kind] = '*'
            }
        }
    }

    $absent = foreach ($name in $s.Applications.psbase.Keys) {
        if (!$aliasTable.ContainsKey($name) -and !$items.Exists("Alias:$name", $false, $true)) {
            $name
        }
    }

    $loaded = @(Microsoft.PowerShell.Core\Import-Module -Name $file -Scope Global -PassThru -ErrorAction Stop @opts)
    if ($binding -and (!$loaded.Count -or $loaded[0].Name -ne $binding.Name -or
            [string]$loaded[0].Version -ne $binding.Version -or [string]$loaded[0].Guid -ne $binding.Guid)) {
        throw "Module identity changed for '$file'. Regenerate the task."
    }

    $moduleHandles[$file] = $loaded[0]

    # An activation hook may have withdrawn a module alias before capture.
    foreach ($name in $absent) {
        $export = $loaded[0].ExportedAliases[$name]
        # Import-Module can drop ReadOnly on the caller-visible copy.
        if (!$export -or $export.Options -ne 'None' -or !$items.Exists("Alias:$name", $false, $true)) {
            continue
        }

        $aliasInfo = $items.Get([string[]]@("Alias:$name"), $false, $true)[0]
        if ([object]::ReferenceEquals($aliasInfo.Module, $loaded[0]) -and
            $aliasInfo.Definition -ceq $export.Definition -and $aliasInfo.Options -eq 'None') {
            $s.ImportedAliases[$name] = @{ Alias = $aliasInfo; Target = $aliasInfo.Definition }
        }
    }
}

if ($stateData.SnapshotTier -eq 'Full') {
    foreach ($entry in $stateData.RemovedCommands) {
        if ($entry.Kind -notin 'Alias', 'Function') {
            throw 'Invalid command provider.'
        }

        $path = $entry.Kind + ':' + $entry.Name
        # AllScope aliases have a separate table entry in each enclosing scope.
        $remaining = @(Microsoft.PowerShell.Utility\Get-PSCallStack).Count + 1
        while ($items.Exists($path, $false, $true)) {
            $current = $items.Get([string[]]@($path), $false, $true)[0]
            if ($remaining-- -le 0 -or $current.Module -or $current.Definition -cne $entry.Definition) {
                throw "Cannot restore the absence of default command '$path'."
            }

            Microsoft.PowerShell.Management\Remove-Item -LiteralPath $path -Force -ErrorAction Stop
        }
    }
}

foreach ($entry in $aliasTable.GetEnumerator()) {
    if (!$entry.Value) {
        throw "Missing target for alias '$($entry.Key)'."
    }

    $existing = Microsoft.PowerShell.Utility\Get-Alias -Name $entry.Key -ErrorAction Ignore
    if ($existing -and $existing.Definition -ceq $entry.Value) {
        continue
    }

    Microsoft.PowerShell.Utility\Set-Alias -Name $entry.Key -Value $entry.Value -Scope Global -Force
}

if ($nativeMode -and $PSEdition -eq 'Core') {
    $global:PSNativeCommandArgumentPassing = $nativeMode
}

if ($modules.Count -or $aliasTable.Count) {
    $engineHost.RestoreEnvironment($ExecutionContext.SessionState)
}

$engineHost.CheckEnvironment()

if ($stateData.Drives.Count) {
    $currentDrives = @{}
    foreach ($driveInfo in $ExecutionContext.SessionState.Drive.GetAll()) {
        $currentDrives[$driveInfo.Name] = $driveInfo
    }

    foreach ($entry in $stateData.Drives.GetEnumerator()) {
        $existing = $currentDrives[$entry.Key]
        if ($existing -and ($existing.Provider.Name -ne 'FileSystem' -or $existing.Root -ne $entry.Value)) {
            throw "PSDrive conflict for $($entry.Key)."
        }

        if (!$existing) {
            $null = Microsoft.PowerShell.Management\New-PSDrive -Name $entry.Key -PSProvider FileSystem -Root $entry.Value -Scope Global -ErrorAction Stop
        }
    }
}

$engineHost.Bind($ExecutionContext.SessionState, $moduleHandles, $s.Shadow, $s.TextInput)

if ($stateData.Assemblies.Count) {
    [PwshPushpin.Snapshot.AssemblyState]::BindFields($stateData.Assemblies, $boundFiles)
}

if ($autoLoad) {
    $global:PSModuleAutoLoadingPreference = $autoLoad
}
