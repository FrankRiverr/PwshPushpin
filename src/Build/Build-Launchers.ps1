#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Compiler,
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)][object[]]$Layout,
    [Parameter(Mandatory)][Collections.IDictionary[]]$Published,
    [Parameter(Mandatory)][version]$Version
)

$ErrorActionPreference = 'Stop'
$src = Split-Path -Parent $PSScriptRoot

function Write-LauncherManifest {
    param($Template, [string]$Destination)

    $manifest = [xml][IO.File]::ReadAllText("$src\Pushpin.Launcher.manifest")
    $manifest.assembly.assemblyIdentity.SetAttribute('version', "$Version.0")
    $namespace = 'urn:schemas-microsoft-com:asm.v3'
    if ($Template.Target -eq 'winexe') {
        $node = $manifest.GetElementsByTagName('application', $namespace)[0]
        $null = $node.ParentNode.RemoveChild($node)
    }

    if ($Template.Role -eq 'Admin') {
        $access = $manifest.GetElementsByTagName('requestedExecutionLevel', $namespace)[0]
        $access.SetAttribute('level', 'requireAdministrator')
    }

    $manifest.Save($Destination)
}

function Build-Launcher {
    param($Template, [string[]]$Inputs)

    $name = $Template.Name
    $manifest = "$Stage\$name.manifest"
    Write-LauncherManifest $Template $manifest
    $options = @('/nologo', '/platform:x64', '/optimize+', '/r:System.Security.dll', '/r:System.Xml.Linq.dll')
    $symbols = @('PUSHPIN_EXE')
    if (!$Template.IsLayer) {
        $symbols += 'STANDARD_PUSHPIN'
    }

    if ($Template.Role -eq 'SharedLayer') {
        $symbols += 'SHARED_RUNNERS'
        $Inputs += "$Stage\RunnerCatalog.cs"
    } else {
        $options += $embedded
        if ($Template.Role -eq 'PublishedLayer') {
            $symbols += 'PUBLISHED_BASE'
            $Inputs += "$Stage\PublishedBases.cs", "$src\Launcher\PublishedResource.cs"
        }
    }

    & $Compiler @options "/target:$($Template.Target)" "/define:$($symbols -join ',')" `
        "/win32manifest:$manifest" "/out:$Stage\$name.exe" @Inputs
    if ($LASTEXITCODE -or ![IO.File]::Exists("$Stage\$name.exe")) {
        throw "Cannot build launcher $name."
    }
}

$resources = [ordered]@{
    'Pushpin.LocalEngine.dll' = "$Stage\Pushpin.LocalEngine.dll"
    'Debug.ps1' = "$src\Runtime\Debug.ps1"
    'Quick.ps1' = "$Stage\Quick.ps1"
    'Batch.ps1' = "$Stage\Batch.ps1"
    'Direct.ps1' = "$Stage\Direct.ps1"
}

$embedded = foreach ($name in $resources.Keys) {
    "/resource:$($resources[$name]),$name"
}

$sources = @("$src\Program.cs", "$Stage\FileVersion.cs", "$Stage\ExecuteSection.cs") + [IO.Directory]::GetFiles("$src\Shared", 'Task*.cs')
$sources += [IO.Directory]::GetFiles("$src\Launcher", 'Task*.cs')
foreach ($name in 'LaunchPlan', 'Package', 'PrewarmGroup', 'ReportWriter', 'RuntimeHost', 'SessionDirectory', 'WindowsConsole') {
    $sources += "$src\Launcher\$name.cs"
}

foreach ($template in $Layout.Where({ !$_.IsLayer })) {
    Build-Launcher $template $sources
}

$users = $Layout.Where({ $_.Role -eq 'User' })
$bases = foreach ($user in $users) {
    "$Stage\$($user.Name).exe"
}

$catalog = & "$src\Get-RunnerCatalog.ps1" -Templates $bases -Resources $resources
[IO.File]::WriteAllLines("$Stage\RunnerCatalog.cs", [string[]]$catalog, [Text.Encoding]::ASCII)

$publishedIds = foreach ($user in $users) {
    foreach ($set in $Published) {
        $digest = $set["$($user.Name).bin"]
        if (!$digest) {
            continue
        }

        if ($digest -cnotmatch '^[0-9A-F]{64}$') {
            throw 'Invalid published user template.'
        }

        '"' + $digest + '"'
    }
}

if (!$publishedIds) {
    throw 'No supported published user templates.'
}

$baseCatalog = 'internal static class PublishedBases { internal static readonly string[] UserTemplates = { ' +
    ($publishedIds -join ', ') + ' }; }'
[IO.File]::WriteAllText("$Stage\PublishedBases.cs", $baseCatalog, [Text.Encoding]::ASCII)

$sources += "$Stage\BuildInfo.cs", "$src\MachineLayout.cs", "$src\DemandConsent.cs", "$Stage\ControllerBuild.cs", "$src\Shared\StandbyAssignment.cs"
$sources += [IO.Directory]::GetFiles("$src\Launcher", 'Desktop*.cs')
$sources += "$src\Launcher\PrewarmClient.cs", "$src\Launcher\PrewarmWire.cs"

foreach ($template in $Layout.Where({ $_.IsLayer })) {
    Build-Launcher $template $sources
}
