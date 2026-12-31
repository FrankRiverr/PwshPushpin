#Requires -Version 7.3
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
    throw 'Build with PowerShell 7 x64 on Windows.'
}

$src = "$PSScriptRoot\src"
$build = "$src\Build"
$dest = [IO.Directory]::CreateDirectory("$PSScriptRoot\PwshPushpin\Private\Launcher").FullName
$stage = [IO.Directory]::CreateDirectory("$PSScriptRoot\lab\build").FullName
$framework = Join-Path ([Environment]::GetFolderPath('Windows')) 'Microsoft.NET\Framework64'
$compiler = Get-ChildItem -Path "$framework\v4.*\csc.exe" -File | Sort-Object {
    [version]$_.Directory.Name.TrimStart('v')
} -Descending | Select-Object -First 1 -ExpandProperty FullName
if (!$compiler) {
    throw 'A 64-bit .NET Framework 4 C# compiler is required.'
}

# Compile against the common PowerShell 5.1 API. The target shell supplies the actual assembly.
$desktop = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$sma = & $desktop -NoLogo -NoProfile -NonInteractive -Command '[System.Management.Automation.PSObject].Assembly.Location'
if ($LASTEXITCODE -or ![IO.File]::Exists($sma)) {
    throw 'Missing Windows PowerShell reference assembly.'
}

. "$PSScriptRoot\installer\Common.ps1"
$version = (Get-PushpinReleaseInfo "$PSScriptRoot\PwshPushpin").Version
$fileVersion = "$stage\FileVersion.cs"
$attribute = '[assembly: System.Reflection.AssemblyFileVersion("' + $version + '.0")]'
[IO.File]::WriteAllText($fileVersion, $attribute, [Text.Encoding]::ASCII)

$assemblies = "$src\AssemblyState.cs", "$src\AssemblyRestore.cs", $fileVersion
$shared = [IO.Directory]::GetFiles("$src\Shared", '*.cs')
$common = @($assemblies) + @($shared)
$layout = @(& "$build\Get-LauncherLayout.ps1")
$published = Import-PowerShellDataFile -LiteralPath "$PSScriptRoot\PwshPushpin\Private\Core\Runtime.lock.psd1"

& "$build\Build-Runners.ps1" -Compiler $compiler -PowerShellAssembly $sma -CommonSources $common -Stage $stage
& "$build\Write-LauncherCatalog.ps1" -Layout $layout -Published $published -Destination "$stage\ControllerTemplates.cs"
& "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$build\Build-Controller.ps1" -Version $version
if ($LASTEXITCODE) {
    throw 'The desktop controller build failed.'
}

$controller = "$stage\Pushpin.Controller.exe"
$digest = (Get-FileHash -LiteralPath $controller).Hash
$identity = 'internal static class ControllerBuild { internal const string Sha256 = "' + $digest + '"; }'
[IO.File]::WriteAllText("$stage\ControllerBuild.cs", $identity, [Text.Encoding]::ASCII)
& "$build\Build-Launchers.ps1" -Compiler $compiler -Stage $stage -Layout $layout -Published $published -Version $version

$index = [ordered]@{}
foreach ($template in $layout) {
    $id = $template.Name
    $index[$id] = (Get-FileHash -LiteralPath "$stage\$id.exe").Hash
}

if (($index.Values | Sort-Object -Unique).Count -ne $index.Count) {
    throw 'Expected distinct Windows launcher templates.'
}

& "$build\Write-LauncherCatalog.ps1" -Layout $layout -Published $published -Current $index `
    -Destination "$stage\ModuleTemplates.cs"
$launcherSources = [IO.Directory]::GetFiles("$src\Launcher", '*.cs')
$launcherSources += [IO.Directory]::GetFiles("$src\Authoring", '*.cs')
$launcherSources += "$stage\ControllerBuild.cs", "$stage\ModuleTemplates.cs"
$options = @(
    '/nologo', '/platform:anycpu', '/optimize+', '/r:System.Security.dll', '/r:System.Xml.Linq.dll'
    "/resource:$stage\Pushpin.LocalEngine.dll,Pushpin.LocalEngine.dll"
    "/resource:$src\Runtime\Wait.ps1,Wait.ps1"
    "/resource:$stage\Quick.ps1,Quick.ps1"
    "/resource:$stage\Execute.ps1,Execute.ps1"
    "/resource:$stage\Direct.ps1,Direct.ps1"
    "/resource:$stage\Batch.ps1,Batch.ps1"
    "/resource:$src\Runtime\Debug.ps1,Debug.ps1"
)

& $compiler /target:library "/out:$stage\Pushpin.Runtime.dll" "/r:$sma" @common @launcherSources @options
if ($LASTEXITCODE) {
    throw 'Runtime library did not compile.'
}

$buildInfo = 'internal static class BuildInfo { internal const string Version = "' + $version + '"; }'
[IO.File]::WriteAllText("$stage\BuildInfo.cs", $buildInfo, [Text.Encoding]::ASCII)
$registration = [IO.Directory]::GetFiles("$src\Registration", '*.cs') + @("$stage\BuildInfo.cs", $fileVersion)
& $compiler /nologo /target:winexe /platform:x64 /optimize+ /r:Microsoft.CSharp.dll /r:System.Xml.Linq.dll `
    "/out:$stage\Pushpin.Startup.exe" @registration
if ($LASTEXITCODE) {
    throw 'The registration adapter failed to compile.'
}

# Publish by replacement so an existing test shell can keep its mapped DLL.
$target = "$dest\Pushpin.Runtime.dll"
$temp = "$stage\$([guid]::NewGuid().ToString('N')).tmp"
[IO.File]::Copy("$stage\Pushpin.Runtime.dll", $temp)
if ([IO.File]::Exists($target)) {
    [IO.File]::Replace($temp, $target, [NullString]::Value)
} else {
    [IO.File]::Move($temp, $target)
}

foreach ($id in $index.Keys) {
    [IO.File]::Copy("$stage\$id.exe", "$dest\$id.bin", $true)
}

[IO.File]::WriteAllText("$dest\Templates.json", ($index | ConvertTo-Json))
[IO.File]::Copy($controller, "$dest\Pushpin.Controller.exe", $true)
[IO.File]::Copy("$stage\Pushpin.Startup.exe", "$dest\Pushpin.Startup.exe", $true)
"Compiled the manager, registration adapter, runtime library and $($index.Count) Compact templates."
