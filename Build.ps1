#Requires -Version 7.3
[CmdletBinding()]
param([string]$LauncherModule)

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

. "$PSScriptRoot\installer\Common.ps1"
$version = (Get-PushpinReleaseInfo "$PSScriptRoot\PwshPushpin").Version
$fileVersion = "$stage\FileVersion.cs"
$attribute = '[assembly: System.Reflection.AssemblyFileVersion("' + $version + '.0")]'
[IO.File]::WriteAllText($fileVersion, $attribute, [Text.Encoding]::ASCII)

$buildInfo = 'internal static class BuildInfo { internal const string Version = "' + $version + '"; }'
[IO.File]::WriteAllText("$stage\BuildInfo.cs", $buildInfo, [Text.Encoding]::ASCII)

$layout = @(& "$build\Get-LauncherLayout.ps1")
if ($LauncherModule) {
    & "$build\Copy-LauncherSet.ps1" -ModuleDirectory $LauncherModule -Layout $layout -Stage $stage -Version $version
} else {
    & "$build\Build-LauncherSet.ps1" -Compiler $compiler -Stage $stage -Layout $layout -Version $version
}

$registration = [IO.Directory]::GetFiles("$src\Registration", '*.cs') + @("$stage\BuildInfo.cs", "$src\MachineLayout.cs", "$src\DemandConsent.cs", $fileVersion)
& $compiler /nologo /target:winexe /define:SETUP /platform:x64 /optimize+ /r:Microsoft.CSharp.dll /r:System.Xml.Linq.dll `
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

foreach ($id in $layout.Name) {
    [IO.File]::Copy("$stage\$id.exe", "$dest\$id.bin", $true)
}

foreach ($name in 'Templates.json', 'Pushpin.Controller.exe', 'Pushpin.Startup.exe') {
    [IO.File]::Copy("$stage\$name", "$dest\$name", $true)
}

"Prepared the manager, setup adapter, runtime library and $($layout.Count) Compact templates."
