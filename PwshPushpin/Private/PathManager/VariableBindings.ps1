function Find-PushpinBinding {
    param($Caller, [string]$Name, [string]$Scope, $BoundModule)

    $frames = $Caller.Frames
    $locals = $Caller.Locals
    if ($Scope -ne 'global') {
        if ($BoundModule) {
            $bound = $BoundModule.SessionState.PSVariable.Get("script:$Name")
            if ($bound) {
                return $bound
            }
        }

        if ($Scope -eq 'script') {
            for ($level = $Frames.Length - 1; $level -ge 0; $level--) {
                if ($Frames[$level].ScriptName -eq $Frames[0].ScriptName -and $Frames[$level].FunctionName -eq '<ScriptBlock>') {
                    if ($locals[$level].ContainsKey($Name)) {
                        return $locals[$level][$Name]
                    }

                    # A called function cannot shadow a top-level script binding.
                    break
                }
            }
        } else {
            foreach ($map in $locals) {
                if ($map.ContainsKey($Name)) {
                    return $map[$Name]
                }
            }
        }
    }

    $ExecutionContext.SessionState.PSVariable.Get("global:$Name")
}

function Get-PushpinReferencedNames {
    param($Source, $Task)

    $body = $source.Ast
    $names = @{}

    $assigned = @{}

    foreach ($node in $body.FindAll({ param($n) $n -is [Management.Automation.Language.VariableExpressionAst] -or
                $n -is [Management.Automation.Language.CommandAst] }, $true)) {
        if ($node -is [Management.Automation.Language.CommandAst]) {
            # Calls inside a module resolve in its own session state.
            if ($source.Path) {
                continue
            }

            $cmd = $node.GetCommandName()
            if (!$cmd) {
                Add-PushpinDiagnostic $Task "Dynamic command at line $($node.Extent.StartLineNumber)."
            }

            if ($cmd -in 'Get-Variable', 'gv', 'Microsoft.PowerShell.Utility\Get-Variable') {
                $literal = Get-PushpinLiteralArgument $node 'Name'
                if ($literal -match '^[\p{L}_]\w*$') {
                    $names[$literal] = $true
                } else {
                    Add-PushpinDiagnostic $Task "Dynamic variable lookup at line $($node.Extent.StartLineNumber)."
                }
            }

            continue
        }

        $path = $node.VariablePath.UserPath
        $target = $node

        while ($target.Parent -is [Management.Automation.Language.AttributedExpressionAst]) {
            $target = $target.Parent
        }

        $parent = $target.Parent
        if ($parent -is [Management.Automation.Language.ParameterAst] -and $parent.Name -eq $target) {
            $assigned[$path] = $parent.Parent.Parent
            continue
        }

        if ($parent -is [Management.Automation.Language.ForEachStatementAst] -and $parent.Variable -eq $target) {
            continue
        }

        if ($parent -is [Management.Automation.Language.AssignmentStatementAst] -and
            $parent.Left -eq $target -and $parent.Operator -eq 'Equals') {
            # A root assignment can hide later reads, but its right-hand side can still use the old value.
            if ($parent.Parent -eq $body.EndBlock) {
                $assigned[$path] = $parent
            }

            continue
        }

        $prior = $assigned[$path]
        if ($prior -is [Management.Automation.Language.AssignmentStatementAst] -and $prior.Extent.EndOffset -le $node.Extent.StartOffset) {
            continue
        }

        if ($prior -is [Management.Automation.Language.ScriptBlockAst] -and
            $node.Extent.StartOffset -ge $prior.Extent.StartOffset -and $node.Extent.EndOffset -le $prior.Extent.EndOffset) {
            continue
        }

        $names[$path] = $true
    }

    $names
}

function Get-PushpinVariableRecords {
    param($Caller, $References, $Task, $Graph, $Skip)

    $records = @{}

    foreach ($source in $References) {
        $names = Get-PushpinReferencedNames $source $Task

        foreach ($path in $names.Keys) {
            if ($path -notmatch '^(?:(global|script|local|private):)?([\p{L}_]\w*)$') {
                continue
            }

            $scope = $Matches[1]
            $key = $Matches[2]
            if ($skip.Contains($key) -or $key -like '__pushpin*' -or $key -like '__um*') {
                continue
            }

            $modulePath = $source.Path
            if ($modulePath -and $scope -notin 'script', 'global') {
                continue
            }

            if ($scope -eq 'global') {
                $modulePath = $null
            }

            if ($modulePath) {
                $binding = $source.Module.SessionState.PSVariable.Get("script:$key")
                if (!$binding) {
                    continue
                }
            } else {
                $binding = Find-PushpinBinding $Caller $key $scope $source.Module
            }

            if (!$binding) {
                continue
            }

            $targetScope = if ($scope -eq 'global') {
                'global'
            } elseif (!$modulePath -and $scope -ne 'script' -and $names.ContainsKey("script:$key")) {
                'local'
            } else {
                'script'
            }

            $id = "$modulePath|$targetScope|$key"
            if ($records.ContainsKey($id)) {
                continue
            }

            try {
                $data = ConvertTo-PushpinValue $binding.Value $graph
            } catch {
                if ($modulePath) {
                    Add-PushpinDiagnostic $Task "Module variable '$key' in '$modulePath' requires initialization."
                    continue
                }

                throw "Cannot capture variable '$path'. $($_.Exception.Message)"
            }

            $records[$id] = @{
                Name   = $key
                Scope  = $targetScope
                Module = $modulePath
                Data   = $data
            }
        }
    }

    $records
}

function Add-PushpinGlobalVariables {
    param($Records, $Graph, $Skip)

    foreach ($variable in Microsoft.PowerShell.Utility\Get-Variable -Scope Global) {
        $key = $variable.Name
        if ($skip.Contains($key) -or $key -notmatch '^[\p{L}_]\w*$' -or $key -match '^(__|PS[A-Z]|Maximum|IsCoreCLR|NestedPromptLevel)' -or
            $variable.ModuleName -or $variable.Options -ne 'None' -or $variable.GetType() -ne [Management.Automation.PSVariable] -or
            $records.ContainsKey("|global|$key") -or $records.ContainsKey("|script|$key") -or $records.ContainsKey("|local|$key")) {
            continue
        }

        try {
            $data = ConvertTo-PushpinValue $variable.Value $graph
        } catch {
            continue
        }

        $records["|global|$key"] = @{
            Name         = $key
            Scope        = 'global'
            Module       = $null
            Data         = $data
            Supplemental = $true
        }
    }
}
