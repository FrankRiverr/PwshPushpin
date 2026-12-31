#Requires -Version 7.3
[CmdletBinding()]
param([string]$ModuleDirectory = "$PSScriptRoot\..\PwshPushpin")

$ErrorActionPreference = 'Stop'
$ModuleDirectory = (Get-Item -LiteralPath $ModuleDirectory).FullName
$dir = Join-Path $ModuleDirectory 'Private\Launcher'
$controllerHash = (Get-FileHash -LiteralPath "$dir\Pushpin.Controller.exe").Hash

function Get-ImagePattern {
    param([string]$Text)

    [Text.Encoding]::Latin1.GetString([Text.Encoding]::Unicode.GetBytes($Text))
}

$pin = Get-ImagePattern $controllerHash
$endpoint = Get-ImagePattern 'Pushpin.Desktop.'
$table = Get-Content -LiteralPath "$dir\Templates.json" -Raw | ConvertFrom-Json -AsHashtable
$layout = @(& "$PSScriptRoot\..\src\Build\Get-LauncherLayout.ps1")
if (Compare-Object $layout.Name @($table.Keys) -CaseSensitive) {
    throw 'Unexpected set of launcher templates.'
}

$released = Import-PowerShellDataFile -LiteralPath "$ModuleDirectory\Private\Core\Runtime.lock.psd1"
$users = $layout.Where({ $_.Role -eq 'User' })
$runtime = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes("$dir\Pushpin.Runtime.dll"))
if (!$runtime.Contains($pin)) {
    throw 'The module does not pin this controller.'
}

$resources = 'Batch.ps1', 'Debug.ps1', 'Direct.ps1', 'Quick.ps1', 'Pushpin.LocalEngine.dll'
$emptySlot = 'PwshPushpin.TaskResource/3' + ([string][char]0) * 64
foreach ($entry in $layout) {
    $id = $entry.Name
    $path = "$dir\$id.bin"
    $file = [IO.File]::ReadAllBytes($path)
    $raw = [Text.Encoding]::Latin1.GetString($file)
    $reader = [Reflection.PortableExecutable.PEReader]::new([IO.MemoryStream]::new($file, $false))
    try {
        $headers = $reader.PEHeaders
        $expected = if ($entry.Target -eq 'winexe') { 'WindowsGui' } else { 'WindowsCui' }
        if (!$reader.HasMetadata -or !$raw.Contains('.NETFramework,Version=v4.8') -or
            $headers.CoffHeader.Machine -ne 'Amd64' -or $headers.PEHeader.Subsystem -ne $expected) {
            throw "Expected a Compact x64 launcher with the correct subsystem in $id."
        }

        $metadata = [Reflection.Metadata.PEReaderExtensions]::GetMetadataReader($reader)
        $names = @(foreach ($handle in $metadata.ManifestResources) {
            $resource = $metadata.GetManifestResource($handle)
            $metadata.GetString($resource.Name)
        })

        if ($entry.Role -eq 'SharedLayer') {
            if ($names.Count) {
                throw "The shared layer duplicated a runner in $id."
            }
        } elseif (Compare-Object $resources $names -CaseSensitive) {
            throw "Unexpected embedded runner set in $id."
        }
    } finally {
        $reader.Dispose()
    }

    if ($raw.Contains('PublishedResource') -ne ($entry.Role -eq 'PublishedLayer')) {
        throw "Unexpected published resource reader in $id."
    }

    $admin = $entry.Role -eq 'Admin'
    $hash = (Get-FileHash -LiteralPath $path).Hash
    if ($hash -cne $table[$id] -or !$runtime.Contains((Get-ImagePattern $hash)) -or
        $raw.Contains('requireAdministrator') -ne $admin -or $raw.Contains('asInvoker') -eq $admin -or
        $raw.Contains('WaitNamedPipeW') -ne $entry.IsLayer -or $raw.Contains($pin) -ne $entry.IsLayer -or
        $raw.Contains($endpoint) -ne $entry.IsLayer -or $raw.Contains($emptySlot)) {
        throw "Unexpected runtime contract in $id."
    }

    foreach ($user in $users) {
        $local = Get-ImagePattern $table[$user.Name]
        if ($raw.Contains($local) -ne ($entry.Role -eq 'SharedLayer')) {
            throw "Unexpected current base catalog in $id."
        }

        $published = $released["$($user.Name).bin"]
        if ($published -and $raw.Contains((Get-ImagePattern $published)) -ne ($entry.Role -eq 'PublishedLayer')) {
            throw "Unexpected published base catalog in $id."
        }
    }

    "PASS Compact $id ($($file.Length) bytes) x64, subsystem, elevation, pipe, resource, controller and base identities."
}

$editor = [Reflection.AssemblyName]::GetAssemblyName("$ModuleDirectory\Private\ScriptReader\Pushpin.ScriptReader.dll")
$module = Import-PowerShellDataFile -LiteralPath "$ModuleDirectory\PwshPushpin.psd1"
if ($editor.Version.ToString(3) -cne $module.ModuleVersion) {
    throw 'Editor version drift.'
}

$release = (Import-PowerShellDataFile -LiteralPath "$PSScriptRoot\..\src\Build\LauncherLayout.psd1").Release
$launcherVersion = $module.ModuleVersion
if ($controllerHash -ceq $release.Controller) {
    if ((Get-FileHash -LiteralPath "$dir\Templates.json").Hash -cne $release.Catalog -or
        (Get-FileHash -LiteralPath "$dir\Pushpin.Runtime.dll").Hash -cne $release.Runtime) {
        throw 'The retained controller requires the matching runtime and launcher set.'
    }

    $launcherVersion = $release.Version
}

$images = @('Pushpin.Controller.exe', 'Pushpin.Runtime.dll') + @($table.Keys | ForEach-Object { "$_.bin" })
foreach ($name in $images + 'Pushpin.Startup.exe') {
    $expectedVersion = if ($name -in $images) { $launcherVersion } else { $module.ModuleVersion }
    $info = [Diagnostics.FileVersionInfo]::GetVersionInfo("$dir\$name")
    if ($info.FileVersion -cne "$expectedVersion.0") {
        throw "File version drift in $name."
    }

    if ($name.EndsWith('.bin') -and $info.ProductVersion -cne 'PwshPushpin.Result/2') {
        throw "Result protocol marker changed in $name."
    }
}

'PASS module controller pin, editor identity, file versions and result protocol.'
