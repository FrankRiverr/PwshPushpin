#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][object[]]$Layout,
    [Parameter(Mandatory)][Collections.IDictionary[]]$Published,
    [Parameter(Mandatory)][string]$Destination,
    [Collections.IDictionary]$Current
)

$ErrorActionPreference = 'Stop'

function Get-DigestLiteral {
    param([string]$Digest, [string]$Name)

    if ($Digest -cnotmatch '^[0-9A-F]{64}$') {
        throw "Missing or invalid digest for $Name."
    }

    '"' + $Digest + '"'
}

$lines = @(
    'namespace PwshPushpin.Runtime {'
    '    internal static class TemplateMap {'
    '        internal static readonly TemplateDefinition[] Entries = {'
    foreach ($item in $Layout) {
        $name = $item.Name
        $role = $item.Role
        $currentId = if ($Current) { Get-DigestLiteral $Current[$name] $name } else { 'null' }
        $releaseIds = foreach ($set in $Published) {
            if ($set.Contains("$name.bin")) {
                Get-DigestLiteral $set["$name.bin"] $name
            } else {
                'null'
            }
        }

        '            new TemplateDefinition("{0}", TemplateRole.{1}, {2}, {3}, {4}),' -f
            $name, $role, $item.MinimumBuild, $currentId, ($releaseIds -join ', ')
    }

    '        };'
    '    }'
    '}'
)

[IO.File]::WriteAllLines($Destination, [string[]]$lines, [Text.Encoding]::ASCII)
