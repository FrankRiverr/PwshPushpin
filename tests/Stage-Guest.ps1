#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Msi,
    [Parameter(Mandatory)][string]$PreviousMsi,
    [Parameter(Mandatory)][string]$ReferenceModule,
    [string]$MigrationMsi,
    [string]$CompactModule
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
. "$repo\installer\Common.ps1"

function Copy-ReviewFile {
    param([string]$File, [string]$Target)

    $item = Get-Item -LiteralPath $File -Force
    if ($item.PSIsContainer -or $item.LinkType -or $item.Length -gt 64MB) {
        throw "Unexpected fixture file $File."
    }

    $full = [IO.Path]::GetFullPath($Target, $kit)
    if (!$full.StartsWith($kit + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Refusing a destination outside the guest kit.'
    }

    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($full))
    [IO.File]::Copy($item.FullName, $full, $false)
}

function Copy-ReviewModule {
    param([string]$Directory, [string]$Target)

    $from = (Get-Item -LiteralPath $Directory).FullName
    foreach ($file in Get-ChildItem -LiteralPath $from -File -Recurse -Force) {
        $relative = [IO.Path]::GetRelativePath($from, $file.FullName)
        if ($relative -notmatch '^[\w.\\-]+\.(psd1|psm1|ps1|txt|md|dll|json|bin)$' -and
                $relative -cnotin 'Private\Launcher\Pushpin.Startup.exe', 'Private\Launcher\Pushpin.Controller.exe') {
            throw "Unexpected module file $relative."
        }

        Copy-ReviewFile $file.FullName "$Target\$relative"
    }
}

$work = [IO.Directory]::CreateDirectory("$repo\lab\fixture-$([guid]::NewGuid().ToString('N').Substring(0,8))").FullName
$kit = [IO.Directory]::CreateDirectory("$work\guest").FullName
Write-PushpinModule "$work\expected"
$expected = Get-PushpinModuleDigest "$work\expected"
& "$PSScriptRoot\Test-PrewarmImages.ps1" -ModuleDirectory "$repo\PwshPushpin"
& "$repo\installer\Test-Packages.ps1" -Msi $Msi -DatabaseOnly -ExpectedDigest $expected

$packages = @($Msi, $PreviousMsi)
if ($MigrationMsi) {
    $packages += $MigrationMsi
}

foreach ($package in $packages) {
    $hash = (Get-FileHash -LiteralPath $package).Hash
    if ($hash -cne ([IO.File]::ReadAllText((Get-Item -LiteralPath "$package.sha256").FullName).Trim() -split '\s+')[0]) {
        throw 'The package checksum does not match.'
    }

    $name = [IO.Path]::GetFileName($package)
    Copy-ReviewFile $package "dist\windows\$name"
    Copy-ReviewFile "$package.sha256" "dist\windows\$name.sha256"
}

$trusted = Import-PowerShellDataFile -LiteralPath "$repo\PwshPushpin\Private\Core\Runtime.lock.psd1"
foreach ($file in $trusted.Keys) {
    if ((Get-FileHash -LiteralPath "$ReferenceModule\Private\Launcher\$file").Hash -cne $trusted[$file]) {
        throw "The reference build does not match the published runtime for $file."
    }
}

Copy-ReviewModule "$repo\PwshPushpin" 'PwshPushpin'
Copy-ReviewModule $ReferenceModule 'reference'
if ($CompactModule) {
    Copy-ReviewModule $CompactModule 'compact'
    & "$PSScriptRoot\Test-CompactReference.ps1" -ModuleDirectory "$kit\compact"
}

foreach ($path in 'LICENSE', 'README.md', 'RELEASE.md', 'Test-Release.ps1', 'src\Controller\TerminalEnvironment.cs',
    'src\Pushpin.Launcher.manifest', 'src\Build\Get-LauncherLayout.ps1', 'src\Build\LauncherLayout.psd1') {
    Copy-ReviewFile "$repo\$path" $path
}

foreach ($folder in 'installer', 'tests') {
    foreach ($file in Get-ChildItem -LiteralPath "$repo\$folder" -File) {
        if ($file.Extension -in '.cs', '.ps1', '.txt' -and $file.Name -notin 'Stage-Guest.ps1', 'Build-Msi.ps1') {
            Copy-ReviewFile $file.FullName "$folder\$($file.Name)"
        }
    }
}

$manifest = @(foreach ($file in Get-ChildItem -LiteralPath $kit -File -Recurse | Sort-Object FullName) {
    [pscustomobject]@{
        Path = [IO.Path]::GetRelativePath($kit, $file.FullName)
        SHA256 = (Get-FileHash -LiteralPath $file.FullName).Hash
    }
})
$manifest | Export-Csv "$kit\files.csv" -Encoding utf8BOM -NoTypeInformation
[pscustomobject]@{ Directory = $kit; Count = $manifest.Count; Payload = $expected; Manifest = (Get-FileHash "$kit\files.csv").Hash }
