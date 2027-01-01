#Requires -Version 7.3
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ModuleDirectory)

$ErrorActionPreference = 'Stop'
$layout = Import-PowerShellDataFile -LiteralPath "$PSScriptRoot\..\src\Build\LauncherLayout.psd1"
$release = $layout.Release
$manifest = Import-PowerShellDataFile -LiteralPath "$ModuleDirectory\PwshPushpin.psd1"
if ($manifest.ModuleVersion -notin $release.CompatibleModules) {
    throw 'Use a release that matches the recorded Compact reference set.'
}

$launcher = Join-Path $ModuleDirectory 'Private\Launcher'
function Confirm-ReferenceFile {
    param([string]$Name, [string]$Digest)

    $item = Get-Item -LiteralPath (Join-Path $launcher $Name)
    if ($item.LinkType -or $item.PSIsContainer -or (Get-FileHash -LiteralPath $item.FullName).Hash -cne $Digest) {
        throw "Unexpected Compact reference file $Name."
    }
}

Confirm-ReferenceFile 'Pushpin.Controller.exe' $release.Controller
Confirm-ReferenceFile 'Pushpin.Runtime.dll' $release.Runtime
Confirm-ReferenceFile 'Templates.json' $release.Catalog
$catalog = Get-Content -LiteralPath "$launcher\Templates.json" -Raw | ConvertFrom-Json -AsHashtable
foreach ($name in $catalog.Keys) {
    Confirm-ReferenceFile "$name.bin" $catalog[$name]
}
