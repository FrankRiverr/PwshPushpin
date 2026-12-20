param($Applications, $ImportedAliases)

$ErrorActionPreference = 'Stop'
$PSDefaultParameterValues = @{}

foreach ($entry in $Applications.GetEnumerator()) {
    $name = $entry.Key
    $expected = $entry.Value
    if ($name -notmatch '^[\p{L}_][\w.-]*$' -or $expected.Kind -notin 'Application', 'ExternalScript') {
        throw 'Invalid external command binding.'
    }

    # Only a disposable worker can supply aliases introduced by its own imports.
    if ($ImportedAliases -and $ImportedAliases.ContainsKey($name)) {
        $candidate = $ImportedAliases[$name]
        $items = $ExecutionContext.SessionState.InvokeProvider.Item
        if ($items.Exists("Alias:$name", $false, $true)) {
            $aliasInfo = $items.Get([string[]]@("Alias:$name"), $false, $true)[0]
            if ([object]::ReferenceEquals($aliasInfo, $candidate.Alias) -and
                $aliasInfo.Definition -ceq $candidate.Target -and $aliasInfo.Options -eq 'None') {
                $items.Remove("Alias:$name", $false)
            }
        }
    }

    # Filtering by external command type would hide shadowing aliases and functions.
    $commands = @(Microsoft.PowerShell.Core\Get-Command -Name $name -ListImported -ErrorAction Ignore)
    if (!$commands.Count) {
        throw "Command binding conflict for '$name'. Cannot resolve '$($expected.Path)'."
    }

    $found = $commands[0]
    if ($found.CommandType -ne $expected.Kind) {
        throw "Command binding conflict for '$name'. Expected '$($expected.Path)', found $($found.CommandType) '$($found.Name)'."
    }

    if (![string]::Equals($found.Path, $expected.Path, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Command binding conflict for '$name'. Expected '$($expected.Path)', found '$($found.Path)'."
    }
}
