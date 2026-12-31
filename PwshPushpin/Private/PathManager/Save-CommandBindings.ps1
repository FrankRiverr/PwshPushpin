function Add-PushpinModuleBinding {
    param($State, $Info)

    $task = $State.Task
    if (!$Info -or !$Info.Path) {
        return
    }

    $psd = [IO.Path]::Combine($Info.ModuleBase, $Info.Name + '.psd1')
    $file = if ([IO.File]::Exists($psd)) {
        $psd
    } else {
        $Info.Path
    }

    if ($State.Modules.Add($file)) {
        $Task.Modules.Add($file)
        $State.References[0].Imports[$file] = @{
            Name    = $Info.Name
            Version = [string]$Info.Version
            Guid    = [string]$Info.Guid
            Prefix  = [string]$Info.Prefix
        }

        Add-PushpinDependency $Task $file
        Add-PushpinDependency $Task $Info.Path
    }

    $file
}

function Add-PushpinCommandReferences {
    param($State, $Tree)

    $task = $State.Task
    $defined = @{}

    $commands = $Tree.FindAll({
            param($node)
            $node -is [Management.Automation.Language.CommandAst] -or
            $node -is [Management.Automation.Language.FunctionDefinitionAst]
        }, $true)

    foreach ($command in $commands) {
        if ($command -is [Management.Automation.Language.FunctionDefinitionAst]) {
            if ($command.Parent -eq $Tree.EndBlock) {
                $defined[$command.Name] = $true
            }

            continue
        }

        $name = $command.GetCommandName()
        if ($name -and $defined[$name]) {
            continue
        }

        if ($name -and $name -match '^[\p{L}_][\w.-]*$') {
            $State.Pending.Enqueue($name)
        } elseif ($name -and $name -match '[\\/]') {
            if ($name -match '^[\w.-]+\\[\w.-]+$' -and $name -notmatch '^\.\.?\\') {
                $loaded = $State.Loaded[($name -split '\\')[0]]
                if ($loaded.Path) {
                    $null = Add-PushpinModuleBinding $State $loaded
                }

                continue
            }

            $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($name)
            if ([IO.File]::Exists($resolved)) {
                Add-PushpinDependency $Task $resolved
            } else {
                Add-PushpinDiagnostic $Task "Command path is unresolved at creation: '$name'."
            }
        }
    }
}

function Save-PushpinFunction {
    param($State, [string]$Name, $FunctionInfo)

    $task = $State.Task
    $references = $State.References
    if ($FunctionInfo.Module -and [IO.File]::Exists($FunctionInfo.Module.Path)) {
        $file = Add-PushpinModuleBinding $State $FunctionInfo.Module
        $References.Add(@{
                Ast    = $FunctionInfo.ScriptBlock.Ast
                Module = $FunctionInfo.Module
                Path   = $file
                Label  = $name
            })
    } elseif ($FunctionInfo.Module) {
        throw "Function '$name' uses a session-only module. Make it available as a file first."
    } else {
        $text = $FunctionInfo.ScriptBlock.ToString()
        $Task.Functions.Add($name, $text)
        $tree = $FunctionInfo.ScriptBlock.Ast
        if ($tree -is [Management.Automation.Language.FunctionDefinitionAst]) {
            # Reparse the body so parameters declared after the function name shadow caller variables.
            if ($tree.Parameters.Count) {
                $tok = $err = $null
                $tree = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$tok, [ref]$err)
                if ($err.Count) {
                    throw "Cannot snapshot function '$name'."
                }
            } else {
                $tree = $tree.Body
            }
        }

        $References.Add(@{
                Ast    = $tree
                Module = $null
                Path   = $null
                Label  = $name
            })
        Add-PushpinCommandReferences $State $tree
    }
}

function Save-PushpinExternalCommand {
    param($State, [string]$Name)

    $task = $State.Task
    $lookup = $ExecutionContext.InvokeCommand
    $externalTypes = [Management.Automation.CommandTypes]'Cmdlet,Application,ExternalScript'
    $external = $null

    foreach ($candidate in $lookup.GetCommands($name, $externalTypes, $false)) {
        $external = $candidate
        break
    }

    if ($external -is [Management.Automation.CmdletInfo]) {
        if ($external.Module.Path -and (!$external.Module.Path.StartsWith("$PSHOME\", [StringComparison]::OrdinalIgnoreCase) -or
                $PSModuleAutoLoadingPreference -in 'None', 'ModuleQualified')) {
            $null = Add-PushpinModuleBinding $State $external.Module
        }
    } elseif ($external.Path) {
        Add-PushpinDependency $Task $external.Path
        $State.References[0].Applications[$name] = @{
            Kind = [string]$external.CommandType
            Path = $external.Path
        }
    }
}

function Save-CommandBindings {
    param(
        [PwshPushpin.Runtime.TaskData]$Task,
        [Management.Automation.Language.ScriptBlockAst]$Ast,
        $References,
        [switch]$Full
    )

    $state = @{
        Task       = $Task
        References = $References
        Pending    = [Collections.Generic.Queue[string]]::new()
        Modules    = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        Loaded     = @{}
    }

    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $items = $ExecutionContext.SessionState.InvokeProvider.Item

    $References[0].Applications = @{}
    $References[0].Imports = @{}
    $modules = @(Microsoft.PowerShell.Core\Get-Module)
    $References[0].LoadedModules = @(foreach ($loaded in $modules) {
            if (!$state.Loaded.ContainsKey($loaded.Name)) {
                $state.Loaded[$loaded.Name] = $loaded
            }

            @{
                Name    = $loaded.Name
                Path    = $loaded.Path
                Version = [string]$loaded.Version
                Guid    = [string]$loaded.Guid
                Prefix  = $loaded.Prefix
            }
        })

    if ($Full) {
        Save-PushpinFullBindings $state $modules
        return
    }

    Add-PushpinCommandReferences $state $Ast

    while ($state.Pending.Count) {
        $name = $state.Pending.Dequeue()
        if (!$seen.Add($name)) {
            continue
        }

        # Provider lookup avoids triggering module discovery through Get-Command.
        $aliasInfo = if ($items.Exists("Alias:$name", $false, $true)) {
            $items.Get([string[]]@("Alias:$name"), $false, $true)[0]
        }

        $fn = if ($items.Exists("Function:$name", $false, $true)) {
            $items.Get([string[]]@("Function:$name"), $false, $true)[0]
        }

        if ($aliasInfo) {
            $target = $aliasInfo.Definition
            if (!$target) {
                throw "Alias '$name' has no target."
            }

            $Task.Aliases.Add($name, $target)
            if ([IO.Path]::IsPathRooted($target) -and [IO.File]::Exists($target)) {
                Add-PushpinDependency $Task $target
            }

            if ($target -match '^[\p{L}_][\w.-]*$') {
                $state.Pending.Enqueue($target)
            }
        } elseif ($fn) {
            Save-PushpinFunction $state $name $fn
        } else {
            Save-PushpinExternalCommand $state $name
        }
    }
}
