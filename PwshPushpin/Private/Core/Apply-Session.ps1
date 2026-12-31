# Explicit opt-in only. This runs with the caller's privileges and keeps effects.
param($Package, $CallerAction)

$ErrorActionPreference = 'Stop'

$task = $Package.Data
$state = [Management.Automation.PSSerializer]::Deserialize($task.Variables)
if ($state.SnapshotTier -eq 'Full') {
    throw 'Full snapshots require an isolated process. Omit -InSession.'
}

if ($task.Engine -ne [Environment]::ProcessPath -or $task.LoadProfile -or $task.Administrator -or
    $state.Version -ne 5 -or !$state.SnapshotTier -or $Package.KeepOpen -or $Package.WindowMode -notin 'Current', 'Auto') {
    throw 'InSession requires this pwsh, a current-format Auto/Current task, no profile, elevation or KeepOpen.'
}

if ($task.Modules.Count -or $task.Functions.Count -or $state.Assemblies.Count) {
    throw 'InSession cannot replace module, function or DLL state. Use isolated execution or initialize them inside the task.'
}

foreach ($alias in $task.Aliases.GetEnumerator()) {
    $command = Microsoft.PowerShell.Utility\Get-Alias -Name $alias.Key -ErrorAction Ignore
    if (!$command -or $command.Definition -cne $alias.Value) {
        throw "InSession alias conflict: $($alias.Key)."
    }
}

if (![IO.Directory]::Exists($task.DirectoryName)) {
    throw 'The recorded working directory is unavailable.'
}

foreach ($file in $task.Dependencies.GetEnumerator()) {
    if ((Microsoft.PowerShell.Utility\Get-FileHash -LiteralPath $file.Key -Algorithm SHA256).Hash -cne $file.Value) {
        throw "Changed dependency '$($file.Key)'. Regenerate the task."
    }
}

foreach ($drive in $state.Drives.GetEnumerator()) {
    $now = $ExecutionContext.SessionState.Drive.Get($drive.Key)
    if ($now.Root -ne $drive.Value -or $now.Provider.Name -ne 'FileSystem') {
        throw "InSession drive conflict: $($drive.Key)."
    }
}

$tokens = $errors = $null
$tree = [Management.Automation.Language.Parser]::ParseInput($task.Script, [ref]$tokens, [ref]$errors)
if ($errors -or $tree.Find({
            param($n) $n -is [Management.Automation.Language.ExitStatementAst]
        }, $true)) {
    throw 'InSession requires valid PowerShell without exit. Use an isolated Pushpin for exit codes.'
}

# Rehydrate simple values without assigning to another module's scope.
$pool = [object[]]::new($state.Nodes.Count)

function Resolve-PushpinValue($Data) {
    if ($Data -isnot [Collections.IDictionary]) {
        return , $Data
    }

    if ($Data.Kind -ne 'Ref' -or $Data.Id -isnot [int] -or $Data.Id -lt 0 -or $Data.Id -ge $pool.Length) {
        throw 'Invalid saved reference.'
    }

    return , $pool[$Data.Id]
}

for ($i = 0; $i -lt $pool.Length; $i++) {
    $node = $state.Nodes[$i]
    switch ($node.Kind) {
        'Array' {
            if ($node.Type -notmatch '^System\.(?:Object|String|Boolean|S?Byte|Char|U?Int(?:16|32|64)|Decimal|Double|Single|DateTime|TimeSpan|Guid|Version|Collections.Hashtable)(?:\[\])*$') {
                throw 'Unsupported array type.'
            }

            $pool[$i] = [array]::CreateInstance([type]::GetType($node.Type, $true), [int]$node.Items.Count)
        }

        'Object' {
            $pool[$i] = [pscustomobject]@{}
        }

        'Hashtable' {
            $pool[$i] = @{}
        }

        'OrderedDictionary' {
            $pool[$i] = [ordered]@{}
        }

        default {
            throw 'Unsupported saved value.'
        }
    }
}

for ($i = 0; $i -lt $pool.Length; $i++) {
    $node = $state.Nodes[$i]
    $obj = $pool[$i]
    $j = 0
    foreach ($entry in $node.Items) {
        if ($node.Kind -eq 'Array') {
            $obj[$j++] = Resolve-PushpinValue $entry
            continue
        }

        $value = Resolve-PushpinValue $entry.Value
        if ($node.Kind -eq 'Object') {
            $obj.PSObject.Properties.Add([Management.Automation.PSNoteProperty]::new($entry.Key, $value))
        } else {
            $obj.Add($entry.Key, $value)
        }
    }
}

$locals = @{}

$globals = @{}

foreach ($record in $state.Records) {
    $name = $record.Name
    if ($record.Module -or $record.Scope -eq 'local' -or $name -notmatch '^[\p{L}_]\w*$' -or $name -match '^__pushpin') {
        throw 'InSession cannot represent this variable scope.'
    }

    $saved = Resolve-PushpinValue $record.Data
    if ($record.Scope -eq 'global' -and !$record.Supplemental) {
        $old = $ExecutionContext.SessionState.PSVariable.Get("global:$name")
        if ($old -and ($old.ModuleName -or $old.Options -ne 'None' -or $old.Attributes.Count)) {
            throw "InSession cannot replace '$name'."
        }

        $globals[$name] = $saved
    } else {
        $locals[$name] = $saved
    }
}

# Use a normal source file and the host's usual PowerShell script policy.
$path = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'PwshPushpin-' + [guid]::NewGuid().ToString('N') + '.ps1')
$handle = [IO.File]::Open($path, 'CreateNew', 'Write', 'None')
try {
    try {
        $writer = [IO.StreamWriter]::new($handle, [Text.UTF8Encoding]::new($true))
        try {
            $writer.Write($task.Script)
        } finally {
            $writer.Dispose()
        }
    } finally {
        $handle.Dispose()
    }

    $previousLocation = $ExecutionContext.SessionState.Path.CurrentLocation.Path
    $before = @{}
    try {
        Microsoft.PowerShell.Management\Set-Location -LiteralPath $task.DirectoryName -ErrorAction Stop

        foreach ($pair in $task.Environment.GetEnumerator()) {
            $current = [Environment]::GetEnvironmentVariable($pair.Key, 'Process')
            if ($null -eq $current -or ![string]::Equals($current, $pair.Value, [StringComparison]::Ordinal)) {
                $before[$pair.Key] = $current
                [Environment]::SetEnvironmentVariable($pair.Key, $pair.Value, 'Process')
            }
        }

        if ($state.Applications.psbase.Count) {
            & "$PSScriptRoot\Confirm-Commands.ps1" $state.Applications
        }
    } catch {
        foreach ($pair in $before.GetEnumerator()) {
            if ($null -eq $pair.Value) {
                [Environment]::SetEnvironmentVariable($pair.Key, [Management.Automation.Language.NullString]::Value, 'Process')
            } else {
                [Environment]::SetEnvironmentVariable($pair.Key, $pair.Value, 'Process')
            }
        }

        Microsoft.PowerShell.Management\Set-Location -LiteralPath $previousLocation -ErrorAction Stop
        throw
    }

    foreach ($pair in $globals.GetEnumerator()) {
        $ExecutionContext.SessionState.PSVariable.Set('global:' + $pair.Key, $pair.Value)
    }

    & {
        param($__pushpinLocals, $__pushpinFile, $__pushpinAction)
        $ErrorActionPreference = $__pushpinAction

        foreach ($__pushpinItem in $__pushpinLocals.GetEnumerator()) {
            $ExecutionContext.SessionState.PSVariable.Set('local:' + $__pushpinItem.Key, $__pushpinItem.Value)
        }

        & $__pushpinFile
    } $locals $path $CallerAction
} finally {
    if ([IO.File]::Exists($path)) {
        [IO.File]::Delete($path)
    }
}
