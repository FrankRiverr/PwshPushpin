#Requires -Version 7.3
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$layout = Import-PowerShellDataFile -LiteralPath "$PSScriptRoot\LauncherLayout.psd1"
$builds = [Collections.Generic.HashSet[int]]::new()
$names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$roles = 'User', 'Admin', 'SharedLayer', 'PublishedLayer'
if (Compare-Object $roles @($layout.Roles.Keys) -CaseSensitive) {
    throw 'The launcher role set is incomplete.'
}

foreach ($platform in $layout.Platforms) {
    if ($platform.Name -cnotmatch '^[A-Za-z][A-Za-z0-9]*$' -or $platform.Target -cnotin 'exe', 'winexe' -or
        $platform.MinimumBuild -isnot [int] -or $platform.MinimumBuild -lt 0 -or !$builds.Add($platform.MinimumBuild)) {
        throw 'Invalid or ambiguous Windows platform.'
    }

    foreach ($role in $roles) {
        $suffix = $layout.Roles[$role]
        $name = "$($platform.Name)-$suffix"
        if ($suffix -cnotmatch '^[A-Za-z][A-Za-z0-9-]*$' -or !$names.Add($name)) {
            throw "Invalid or repeated launcher name $name."
        }

        [pscustomobject]@{
            Name = $name
            Role = $role
            MinimumBuild = $platform.MinimumBuild
            Target = $platform.Target
            IsLayer = $role -in 'SharedLayer', 'PublishedLayer'
        }
    }
}

if (!$builds.Contains(0)) {
    throw 'A fallback Windows platform is required.'
}
