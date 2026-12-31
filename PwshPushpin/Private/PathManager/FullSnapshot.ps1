function Set-PushpinModuleExports {
    param($Binding, $Module, $Visible)

    $exports = @{
        Function = $Module.ExportedFunctions
        Cmdlet   = $Module.ExportedCmdlets
        Alias    = $Module.ExportedAliases
        Variable = $Module.ExportedVariables
    }

    # Import-Module can expose a prefixed key while keeping the original command name.
    foreach ($kind in 'Function', 'Cmdlet') {
        if ($Binding.Prefix) {
            break
        }

        foreach ($pair in $exports[$kind].GetEnumerator()) {
            $name = $pair.Value.Name
            $extra = $pair.Key.Length - $name.Length
            if ($extra -gt 0) {
                $offset = $name.IndexOf('-') + 1
                if ($pair.Key.Remove($offset, $extra) -eq $name) {
                    $Binding.Prefix = $pair.Key.Substring($offset, $extra)
                    break
                }
            }
        }
    }

    $filters = @{}
    foreach ($kind in $exports.Keys) {
        $selected = @(foreach ($pair in $exports[$kind].GetEnumerator()) {
                $name = $pair.Value.Name
                $key = $pair.Key
                if ($Binding.Prefix -and $name -eq $key -and $kind -ne 'Variable') {
                    $key = $name.Insert($name.IndexOf('-') + 1, $Binding.Prefix)
                }

                if ($Visible[$kind][$key].ModuleName -eq $Module.Name) {
                    [Management.Automation.WildcardPattern]::Escape($name)
                }
            })

        if ($selected.Count -ne $exports[$kind].Count) {
            $filters[$kind] = $selected
        }
    }

    if ($filters.Count) {
        $Binding.ExportFilters = $filters
    }
}

function Get-PushpinVisibleCommands {
    param($Root)

    $providers = $ExecutionContext.SessionState.InvokeProvider.ChildItem
    $visible = @{ Function = @{}; Cmdlet = @{}; Alias = @{}; Variable = @{} }
    foreach ($alias in Microsoft.PowerShell.Utility\Get-Alias -Scope Global) {
        $visible.Alias[$alias.Name] = $alias
    }

    foreach ($command in $providers.Get('Function:', $false)) {
        $visible.Function[$command.Name] = $command
    }

    foreach ($command in Microsoft.PowerShell.Core\Get-Command -CommandType Cmdlet -ListImported) {
        $visible.Cmdlet[$command.Name] = $command
    }

    $Root.GlobalVariables = @(Microsoft.PowerShell.Utility\Get-Variable -Scope Global)
    foreach ($variable in $Root.GlobalVariables) {
        $visible.Variable[$variable.Name] = $variable
    }

    $visible
}

function Save-PushpinFullModules {
    param($State, $Modules, $Visible)

    $task = $State.Task
    $root = $State.References[0]
    $root.ModuleScopes = @{}
    foreach ($module in $Modules) {
        if ($module.Name -eq $ExecutionContext.SessionState.Module.Name) {
            continue
        }

        if (![IO.File]::Exists($module.Path)) {
            Add-PushpinDiagnostic $task "Skipped session-only module '$($module.Name)'."
            continue
        }

        $file = Add-PushpinModuleBinding $State $module
        if ($root.ModuleScopes.ContainsKey($file)) {
            Add-PushpinDiagnostic $task "Multiple instances of '$($module.Name)' share one module file."
            continue
        }

        $root.ModuleScopes[$file] = $module
        Set-PushpinModuleExports $root.Imports[$file] $module $Visible
    }
}

function Get-PushpinCommandDefaults {
    param($Root, $Visible)

    # Compare definitions so user overrides of built-ins such as prompt are retained.
    $defaults = @{ Alias = @{}; Function = @{} }
    $Root.RemovedCommands = [Collections.Generic.List[object]]::new()
    foreach ($entry in [Management.Automation.Runspaces.InitialSessionState]::CreateDefault2().Commands) {
        if ($entry.CommandType -in 'Alias', 'Function') {
            $kind = [string]$entry.CommandType
            $defaults[$kind][$entry.Name] = $entry.Definition
            if (!$Visible[$kind].ContainsKey($entry.Name)) {
                $Root.RemovedCommands.Add(@{
                        Kind       = $kind
                        Name       = $entry.Name
                        Definition = $entry.Definition
                    })
            }
        }
    }

    $defaults
}

function Save-PushpinFullBindings {
    param($State, $Modules)

    $task = $State.Task
    $root = $State.References[0]
    $visible = Get-PushpinVisibleCommands $root
    Save-PushpinFullModules $State $Modules $visible
    $defaults = Get-PushpinCommandDefaults $root $visible

    foreach ($alias in $visible.Alias.Values) {
        if ($alias.Module -or $alias.Definition -ceq $defaults.Alias[$alias.Name]) {
            continue
        }

        if (!$alias.Definition) {
            Add-PushpinDiagnostic $task "Skipped alias '$($alias.Name)' without a target."
            continue
        }

        $task.Aliases.Add($alias.Name, $alias.Definition)
    }

    foreach ($fn in $visible.Function.Values) {
        $name = $fn.Name
        if ($fn.Module) {
            if (![IO.File]::Exists($fn.Module.Path)) {
                Add-PushpinDiagnostic $task "Skipped session-only module '$($fn.Module.Name)'."
            }

            continue
        }

        if ($fn.Definition -ceq $defaults.Function[$name]) {
            continue
        }

        if ($fn.CommandType -ne 'Function' -or $name -notmatch '^[\p{L}_][\w.-]*\z') {
            Add-PushpinDiagnostic $task "Skipped unsupported $($fn.CommandType) '$name'."
            continue
        }

        $task.Functions.Add($name, $fn.ScriptBlock.ToString())
    }
}

function Add-PushpinFullVariable {
    param($Set, $Variable, [string]$Scope, [string]$ModulePath = '')

    $name = $Variable.Name
    if ($Set.Skip.Contains($name) -or $name -like '__pushpin*' -or
        $name -notmatch '^[\p{L}_]\w*\z' -or (!$ModulePath -and $Variable.ModuleName)) {
        return
    }

    $id = "$ModulePath|$Scope|$name"
    if (!$Set.Seen.Add($id)) {
        return
    }

    if ($Variable.Options -ne 'None' -or $Variable.GetType().FullName -notin
        'System.Management.Automation.PSVariable', 'System.Management.Automation.LocalVariable') {
        Add-PushpinDiagnostic $Set.Task "Skipped protected or special variable '$name' in $Scope scope."
        return
    }

    try {
        $data = ConvertTo-PushpinValue $Variable.Value $Set.Graph
    } catch {
        Add-PushpinDiagnostic $Set.Task "Skipped unsupported variable '$name' in $Scope scope."
        return
    }

    $Set.Records[$id] = @{
        Name   = $name
        Scope  = $Scope
        Module = $ModulePath
        Data   = $data
    }
}

function Get-PushpinLocalSlots {
    param($Frames)

    # Optimized variables get a fresh LocalVariable wrapper on every lookup.
    $scriptFrame = $Frames | Where-Object {
        $_.FunctionName -eq '<ScriptBlock>' -and $_.ScriptName -eq $Frames[0].ScriptName
    } | Select-Object -Last 1

    $names = @{}
    foreach ($frame in $Frames) {
        if ([object]::ReferenceEquals($frame, $scriptFrame)) {
            break
        }

        foreach ($name in $frame.GetFrameVariables().Keys) {
            $names[$name] = $true
        }
    }

    $names
}

function Add-PushpinCallerVariables {
    param($Set, $Caller)

    $slots = Get-PushpinLocalSlots $Caller.Frames
    $variables = $Caller.Session.PSVariable

    # Bind only this fixed provider query to the caller. Never run the task to discover variables.
    $query = {
        $ExecutionContext.SessionState.InvokeProvider.ChildItem.Get('Microsoft.PowerShell.Core\Variable::', $false)
    }.Ast.GetScriptBlock()

    foreach ($visible in $ExecutionContext.InvokeCommand.InvokeScript($Caller.Session, $query, @())) {
        $name = $visible.Name
        if ($Set.Skip.Contains($name) -or $name -notmatch '^[\p{L}_]\w*\z') {
            continue
        }

        $globalBinding = $variables.Get("global:$name")
        if ([object]::ReferenceEquals($visible, $globalBinding)) {
            continue
        }

        $scriptBinding = $variables.Get("script:$name")
        if (!$scriptBinding -or [object]::ReferenceEquals($scriptBinding, $globalBinding)) {
            Add-PushpinFullVariable $Set $visible 'script'
            continue
        }

        Add-PushpinFullVariable $Set $scriptBinding 'script'
        $sameSlot = $visible.GetType().Name -eq 'LocalVariable' -and
            $visible.GetType() -eq $scriptBinding.GetType() -and !$slots.ContainsKey($name)
        if (!$sameSlot -and ![object]::ReferenceEquals($visible, $scriptBinding)) {
            Add-PushpinFullVariable $Set $visible 'local'
        }
    }
}

function Get-PushpinFullRecords {
    param($Caller, $Inventory, $Task, $Graph, $Skip)

    $set = @{
        Task    = $Task
        Graph   = $Graph
        Skip    = $Skip
        Seen    = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        Records = @{}
    }

    $null = $Skip.Add('PSSessionOption')
    foreach ($variable in $Inventory.GlobalVariables) {
        Add-PushpinFullVariable $set $variable 'global'
    }

    Add-PushpinCallerVariables $set $Caller

    foreach ($pair in $Inventory.ModuleScopes.GetEnumerator()) {
        $module = $pair.Value
        if ($module.ModuleType -ne 'Script' -or !$module.SessionState) {
            continue
        }

        $variables = & $module { Microsoft.PowerShell.Utility\Get-Variable -Scope Script }
        foreach ($variable in $variables) {
            Add-PushpinFullVariable $set $variable 'script' $pair.Key
        }
    }

    $set.Records
}

function Get-PushpinFullSnapshot {
    param($Task)

    $inventory = [PwshPushpin.Snapshot.AssemblyState]::Capture($PSHOME, @(), @(), $true)
    foreach ($item in $inventory.Files.Values) {
        Add-PushpinDependency $Task $item.File
    }

    foreach ($item in $inventory.Skipped) {
        if ($item -ne 'Anonymously Hosted DynamicMethods Assembly/Dynamic') {
            Add-PushpinDiagnostic $Task "Skipped unsupported .NET state '$item'."
        }
    }

    @{
        Request = 'Full'
        Tier    = 'Full'
        Files   = $inventory.Files
    }
}
