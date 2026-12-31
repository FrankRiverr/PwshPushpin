function Get-PushpinLiteralArgument {
    param($Command, [string]$Parameter)

    $parts = $Command.CommandElements
    $index = if ($parts.Count -gt 1 -and $parts[1].ParameterName -eq $Parameter) {
        2
    } else {
        1
    }

    if ($index -lt $parts.Count -and
        $parts[$index] -is [Management.Automation.Language.StringConstantExpressionAst]) {
        return $parts[$index].Value
    }
}

function Add-PushpinCommandRequirement {
    param($Requirements, $Command, $Scan, $Task)

    $name = $Command.GetCommandName()
    if (!$name) {
        $Requirements.Opaque = $true
        Add-PushpinDiagnostic $Task "Dynamic command at line $($Command.Extent.StartLineNumber)."
        return
    }

    $applications = $Requirements.Applications
    if ($name -match '(?i)\.ps1$' -or $name -in 'iex', 'Invoke-Expression' -or
        ($applications.ContainsKey($name) -and $applications[$name].Kind -eq 'ExternalScript')) {
        $Requirements.Opaque = $true
    }

    if ($name -in 'gv', 'Get-Variable', 'Microsoft.PowerShell.Utility\Get-Variable') {
        $literal = Get-PushpinLiteralArgument $Command 'Name'
        if ($null -eq $literal -or $literal -notmatch '^[\p{L}_]\w*$') {
            $Requirements.DynamicVariables = $true
            Add-PushpinDiagnostic $Task "Dynamic variable lookup at line $($Command.Extent.StartLineNumber)."
        } else {
            $Scan.Names[$literal] = $true
        }

        return
    }

    if ($name -eq 'New-Object') {
        $literal = Get-PushpinLiteralArgument $Command 'TypeName'
        if ($null -eq $literal) {
            $Requirements.Opaque = $true
        } else {
            $null = $Requirements.Types.Add($literal)
        }
    }
}

function Get-PushpinSnapshotRequirements {
    param($References, $Task)

    $requirements = @{
        Applications     = $References[0].Applications
        Sources          = [Collections.Generic.List[object]]::new()
        Types            = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        Fields           = [Collections.Generic.List[string]]::new()
        Opaque           = $false
        DynamicVariables = $false
    }

    foreach ($source in $References) {
        $scan = @{ Source = $source; Names = @{}; Assigned = @{} }
        $requirements.Sources.Add($scan)

        $nodes = $source.Ast.FindAll({
            param($node)
            $node -is [Management.Automation.Language.VariableExpressionAst] -or
                $node -is [Management.Automation.Language.TypeExpressionAst] -or
                $node -is [Management.Automation.Language.TypeConstraintAst] -or
                $node -is [Management.Automation.Language.CommandAst]
        }, $true)

        foreach ($node in $nodes) {
            if ($node -is [Management.Automation.Language.VariableExpressionAst]) {
                Add-PushpinVariableRead $scan $node
                continue
            }

            if ($source.Path) {
                continue
            }

            if ($node -is [Management.Automation.Language.CommandAst]) {
                Add-PushpinCommandRequirement $requirements $node $scan $Task
                continue
            }

            $typeName = $node.TypeName.FullName
            foreach ($part in $typeName -split '[\[\], ]+') {
                if ($part) {
                    $null = $requirements.Types.Add($part)
                }
            }

            if ($node.Parent -is [Management.Automation.Language.MemberExpressionAst] -and $node.Parent.Static) {
                $requirements.Fields.Add($typeName + '::' + $node.Parent.Member.Value)
            }
        }
    }

    $requirements
}

function Select-PushpinSnapshot {
    param($Request, $Task, $Needs, $Records)

    $levels = 'Light', 'Medium', 'Max'
    $requested = switch ($Request) {
        'Light' { 'Light' }
        'Medium' { 'Medium' }
        'Max' { 'Max' }
        default { 'Auto' }
    }

    $inventory = [PwshPushpin.Snapshot.AssemblyState]::Capture(
        $PSHOME, [string[]]$Needs.Types, $Needs.Fields.ToArray(), ($requested -eq 'Max' -or $Needs.Opaque)
    )

    $minimum = if ($Needs.Opaque -or $inventory.Files.Count) {
        'Max'
    } elseif ($Records.Count -or $Needs.DynamicVariables -or $Task.Functions.Count -or
        $Task.Modules.Count -or $Task.Aliases.Count) {
        'Medium'
    } else {
        'Light'
    }

    $tier = if ($requested -eq 'Auto') { $minimum } else { $requested }
    if ([array]::IndexOf($levels, $tier) -lt [array]::IndexOf($levels, $minimum)) {
        throw "InsufficientSnapshot: requested $tier, need $minimum."
    }

    foreach ($item in $inventory.Files.Values) {
        Add-PushpinDependency $Task $item.File
    }

    @{
        Request      = $requested
        Tier         = $tier
        Files        = $inventory.Files
        AllVariables = ($Needs.Opaque -or $Needs.DynamicVariables -or $requested -in 'Medium', 'Max')
    }
}
