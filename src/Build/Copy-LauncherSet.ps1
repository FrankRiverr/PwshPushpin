#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ModuleDirectory,
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)][version]$Version,
    [Parameter(Mandatory)][object[]]$Layout
)

$ErrorActionPreference = 'Stop'
$source = Join-Path (Get-Item -LiteralPath $ModuleDirectory).FullName 'Private\Launcher'
$release = (Import-PowerShellDataFile -LiteralPath "$PSScriptRoot\LauncherLayout.psd1").Release

if ($Version.ToString() -notin $release.CompatibleModules) {
    throw "The published runtime is incompatible with module $Version. Run Build.ps1 without -LauncherModule."
}

function Read-ReleaseFile {
    param([string]$Name, [string]$ExpectedDigest)

    $file = Get-Item -LiteralPath (Join-Path $source $Name)
    if ($file.LinkType -or $file.Length -gt 64MB -or $ExpectedDigest -cnotmatch '^[A-F0-9]{64}$') {
        throw "Invalid release input $Name."
    }

    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -cne $ExpectedDigest) {
        throw "Expected the unmodified $Name from PwshPushpin $($release.Version)."
    }

    return ,$bytes
}

$json = Read-ReleaseFile 'Templates.json' $release.Catalog
$catalog = ConvertFrom-Json -AsHashtable -InputObject ([Text.Encoding]::UTF8.GetString($json))
if (Compare-Object $Layout.Name @($catalog.Keys) -CaseSensitive) {
    throw 'The release launcher set does not match the requested layout.'
}

# The runtime and templates embed matching scripts and local engine hashes.
$manager = Read-ReleaseFile 'Pushpin.Controller.exe' $release.Controller
$runtime = Read-ReleaseFile 'Pushpin.Runtime.dll' $release.Runtime
[IO.File]::WriteAllBytes("$Stage\Pushpin.Controller.exe", $manager)
[IO.File]::WriteAllBytes("$Stage\Pushpin.Runtime.dll", $runtime)
[IO.File]::WriteAllBytes("$Stage\Templates.json", $json)

foreach ($name in $Layout.Name) {
    $template = Read-ReleaseFile "$name.bin" $catalog[$name]
    [IO.File]::WriteAllBytes("$Stage\$name.exe", $template)
}
