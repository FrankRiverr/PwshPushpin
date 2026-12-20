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

function Select-PushpinSnapshot($Request, $Task, $References, $Records) {
    $levels = 'Light', 'Medium', 'Max'
    $requested = switch ($Request) {
        'Light' {
            'Light'
        }

        'Medium' {
            'Medium'
        }

        'Max' {
            'Max'
        }

        default {
            'Auto'
        }
    }

    $types = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $fields = [Collections.Generic.List[string]]::new()
    $opaque = $false
    $dynamicVariables = $false

    foreach ($source in $References) {
        if ($source.Path) {
            continue
        }

        $nodes = $source.Ast.FindAll({
                param($node)
                $node -is [Management.Automation.Language.TypeExpressionAst] -or
                $node -is [Management.Automation.Language.TypeConstraintAst] -or
                $node -is [Management.Automation.Language.CommandAst]
            }, $true)

        foreach ($node in $nodes) {
            if ($node -is [Management.Automation.Language.CommandAst]) {
                $name = $node.GetCommandName()
                if (!$name -or $name -match '(?i)\.ps1$' -or $name -in 'iex', 'Invoke-Expression' -or
                    ($References[0].Applications.ContainsKey($name) -and $References[0].Applications[$name].Kind -eq 'ExternalScript')) {
                    $opaque = $true
                }

                if ($name -in 'gv', 'Get-Variable', 'Microsoft.PowerShell.Utility\Get-Variable') {
                    $literal = Get-PushpinLiteralArgument $node 'Name'
                    if ($null -eq $literal -or $literal -notmatch '^[\p{L}_]\w*$') {
                        $dynamicVariables = $true
                    }
                }

                if ($name -eq 'New-Object') {
                    $literal = Get-PushpinLiteralArgument $node 'TypeName'
                    if ($null -eq $literal) {
                        $opaque = $true
                    } else {
                        $null = $types.Add($literal)
                    }
                }

                continue
            }

            $typeName = $node.TypeName.FullName

            foreach ($part in $typeName -split '[\[\], ]+') {
                if ($part) {
                    $null = $types.Add($part)
                }
            }

            if ($node.Parent -is [Management.Automation.Language.MemberExpressionAst] -and $node.Parent.Static) {
                $fields.Add($typeName + '::' + $node.Parent.Member.Value)
            }
        }
    }

    $inventory = [PwshPushpin.Snapshot.AssemblyState]::Capture(
        $PSHOME, [string[]]$types, $fields.ToArray(), ($requested -eq 'Max' -or $opaque)
    )

    $minimum = if ($opaque -or $inventory.Files.Count) {
        2
    } elseif ($Records.Count -or $dynamicVariables -or $Task.Functions.Count -or
        $Task.Modules.Count -or $Task.Aliases.Count) {
        1
    } else {
        0
    }

    $tier = if ($requested -eq 'Auto') {
        $levels[$minimum]
    } else {
        $requested
    }

    if ([array]::IndexOf($levels, $tier) -lt $minimum) {
        throw "InsufficientSnapshot: requested $tier, need $($levels[$minimum])."
    }

    foreach ($item in $inventory.Files.Values) {
        Add-PushpinDependency $Task $item.File
    }

    @{
        Request      = $requested
        Tier         = $tier
        Files        = $inventory.Files
        AllVariables = ($opaque -or $dynamicVariables -or $requested -in 'Medium', 'Max')
    }
}
