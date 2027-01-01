#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Compiler,
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)][object[]]$Layout,
    [Parameter(Mandatory)][version]$Version
)

$ErrorActionPreference = 'Stop'
$src = Split-Path -Parent $PSScriptRoot
$root = Split-Path -Parent $src

# Compile against the common PowerShell 5.1 API. The target shell supplies the actual assembly.
$desktop = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$sma = & $desktop -NoLogo -NoProfile -NonInteractive -Command '[System.Management.Automation.PSObject].Assembly.Location'
if ($LASTEXITCODE -or ![IO.File]::Exists($sma)) {
    throw 'Missing Windows PowerShell reference assembly.'
}

$assemblies = "$src\AssemblyState.cs", "$src\AssemblyRestore.cs", "$Stage\FileVersion.cs"
$shared = [IO.Directory]::GetFiles("$src\Shared", '*.cs')
$common = @($assemblies) + @($shared)
$original = Import-PowerShellDataFile -LiteralPath "$root\PwshPushpin\Private\Core\Runtime.lock.psd1"
$catalog = Import-PowerShellDataFile -LiteralPath "$PSScriptRoot\LauncherLayout.psd1"
$published = @($original) + @($catalog.PublishedSets)

& "$PSScriptRoot\Build-Runners.ps1" -Compiler $Compiler -PowerShellAssembly $sma -CommonSources $common -Stage $Stage
& "$PSScriptRoot\Write-LauncherCatalog.ps1" -Layout $Layout -Published $published -Destination "$Stage\ControllerTemplates.cs"
& "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$PSScriptRoot\Build-Controller.ps1" -Version $Version
if ($LASTEXITCODE) {
    throw 'The desktop controller build failed.'
}

$controller = "$Stage\Pushpin.Controller.exe"
$digest = (Get-FileHash -LiteralPath $controller).Hash
$identity = 'internal static class ControllerBuild { internal const string Sha256 = "' + $digest + '"; }'
[IO.File]::WriteAllText("$Stage\ControllerBuild.cs", $identity, [Text.Encoding]::ASCII)

& "$PSScriptRoot\Build-Launchers.ps1" -Compiler $Compiler -Stage $Stage -Layout $Layout -Published $published -Version $Version

$index = [ordered]@{}
foreach ($template in $Layout) {
    $id = $template.Name
    $index[$id] = (Get-FileHash -LiteralPath "$Stage\$id.exe").Hash
}

if (($index.Values | Sort-Object -Unique).Count -ne $index.Count) {
    throw 'Expected distinct Windows launcher templates.'
}

& "$PSScriptRoot\Write-LauncherCatalog.ps1" -Layout $Layout -Published $published -Current $index `
    -Destination "$Stage\ModuleTemplates.cs"
$launcherSources = [IO.Directory]::GetFiles("$src\Launcher", '*.cs')
$launcherSources += [IO.Directory]::GetFiles("$src\Authoring", '*.cs')
$launcherSources += "$Stage\BuildInfo.cs", "$src\MachineLayout.cs", "$src\DemandConsent.cs", "$Stage\ControllerBuild.cs", "$Stage\ModuleTemplates.cs"
$options = @(
    '/nologo', '/platform:anycpu', '/optimize+', '/r:System.Security.dll', '/r:System.Xml.Linq.dll'
    "/resource:$Stage\Pushpin.LocalEngine.dll,Pushpin.LocalEngine.dll"
    "/resource:$src\Runtime\Wait.ps1,Wait.ps1"
    "/resource:$Stage\Quick.ps1,Quick.ps1"
    "/resource:$Stage\Execute.ps1,Execute.ps1"
    "/resource:$Stage\Direct.ps1,Direct.ps1"
    "/resource:$Stage\Batch.ps1,Batch.ps1"
    "/resource:$src\Runtime\Debug.ps1,Debug.ps1"
)

& $Compiler /target:library "/out:$Stage\Pushpin.Runtime.dll" "/r:$sma" @common @launcherSources @options
if ($LASTEXITCODE) {
    throw 'Runtime library did not compile.'
}

[IO.File]::WriteAllText("$Stage\Templates.json", ($index | ConvertTo-Json))
