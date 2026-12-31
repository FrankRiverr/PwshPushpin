function Find-PushpinBinding {
    param($Caller, [string]$Name, [string]$Scope, $BoundModule)

    if ($Scope -ne 'global' -and $BoundModule -and $BoundModule -ne $Caller.Session.Module) {
        $bound = $BoundModule.SessionState.PSVariable.Get("script:$Name")
        if ($bound) {
            return $bound
        }
    }

    # Call stack frames omit variables created dynamically or in dot-sourced scopes.
    $path = if ($Scope) { $Scope + ':' + $Name } else { $Name }
    $Caller.Session.PSVariable.Get($path)
}

function Add-PushpinVariableRead {
    param($Scan, $Node)

    $path = $Node.VariablePath.UserPath
    $target = $Node

    while ($target.Parent -is [Management.Automation.Language.AttributedExpressionAst]) {
        $target = $target.Parent
    }

    $parent = $target.Parent
    if ($parent -is [Management.Automation.Language.ParameterAst] -and $parent.Name -eq $target) {
        $Scan.Assigned[$path] = $parent.Parent.Parent
        return
    }

    if ($parent -is [Management.Automation.Language.ForEachStatementAst] -and $parent.Variable -eq $target) {
        return
    }

    if ($parent -is [Management.Automation.Language.AssignmentStatementAst] -and
        $parent.Left -eq $target -and $parent.Operator -eq 'Equals') {
        # A root assignment can hide later reads, but its right-hand side can still use the old value.
        if ($parent.Parent -eq $Scan.Source.Ast.EndBlock) {
            $Scan.Assigned[$path] = $parent
        }

        return
    }

    $prior = $Scan.Assigned[$path]
    if ($prior -is [Management.Automation.Language.AssignmentStatementAst] -and $prior.Extent.EndOffset -le $Node.Extent.StartOffset) {
        return
    }

    if ($prior -is [Management.Automation.Language.ScriptBlockAst] -and
        $Node.Extent.StartOffset -ge $prior.Extent.StartOffset -and $Node.Extent.EndOffset -le $prior.Extent.EndOffset) {
        return
    }

    $Scan.Names[$path] = $true
}

function Resolve-PushpinVariable {
    param($Caller, $Scan, $Path, $Skip)

    if ($Path -notmatch '^(?:(global|script|local|private):)?([\p{L}_]\w*)$') {
        return
    }

    $scope = $Matches[1]
    $key = $Matches[2]
    if ($Skip.Contains($key) -or $key -like '__pushpin*') {
        return
    }

    $modulePath = $Scan.Source.Path
    if ($modulePath -and $scope -notin 'script', 'global') {
        return
    }

    if ($scope -eq 'global') {
        $modulePath = $null
    }

    $binding = if ($modulePath) {
        $Scan.Source.Module.SessionState.PSVariable.Get("script:$key")
    } else {
        Find-PushpinBinding $Caller $key $scope $Scan.Source.Module
    }

    if (!$binding) {
        return
    }

    $targetScope = if ($scope -eq 'global') {
        'global'
    } elseif (!$modulePath -and $scope -ne 'script' -and $Scan.Names.ContainsKey("script:$key")) {
        'local'
    } else {
        'script'
    }

    @{
        Id      = "$modulePath|$targetScope|$key"
        Name    = $key
        Scope   = $targetScope
        Module  = $modulePath
        Binding = $binding
    }
}

function Get-PushpinVariableRecords {
    param($Caller, $Requirements, $Task, $Graph, $Skip)

    $records = @{}
    foreach ($scan in $Requirements.Sources) {
        foreach ($path in $scan.Names.Keys) {
            $variable = Resolve-PushpinVariable $Caller $scan $path $Skip
            if (!$variable -or $records.ContainsKey($variable.Id)) {
                continue
            }

            try {
                $data = ConvertTo-PushpinValue $variable.Binding.Value $Graph
            } catch {
                if ($variable.Module) {
                    Add-PushpinDiagnostic $Task "Module variable '$($variable.Name)' in '$($variable.Module)' requires initialization."
                    continue
                }

                throw "Cannot capture variable '$path'. $($_.Exception.Message)"
            }

            $records[$variable.Id] = @{
                Name   = $variable.Name
                Scope  = $variable.Scope
                Module = $variable.Module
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
