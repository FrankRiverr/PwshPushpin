#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Upstream,  # PSReadLine v2.4.5 source root
    [Parameter(Mandatory)][string]$Packages,  # Offline NuGet cache
    [string]$InstalledModule = "$PSHOME\Modules\PSReadLine"
)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath("$PSScriptRoot\..\..")
. "$root\installer\Common.ps1"
$version = (Get-PushpinReleaseInfo "$root\PwshPushpin").Version

$src = (Get-Item -LiteralPath "$Upstream\PSReadLine").FullName
$packages = (Get-Item -LiteralPath $Packages).FullName
$module = (Get-Item -LiteralPath $InstalledModule).FullName
if ([Reflection.AssemblyName]::GetAssemblyName("$module\Microsoft.PowerShell.PSReadLine.dll").Version -ne [version]'2.4.5.0' -or
    ![IO.File]::ReadAllText("$src\PSReadLine.csproj").Contains('<AssemblyVersion>2.4.5.0</AssemblyVersion>')) {
    throw 'The source patch and public API reference require PSReadLine 2.4.5.'
}

$dest = [IO.Path]::GetFullPath("$PSScriptRoot\..\..\PwshPushpin\Private\ScriptReader")
$license = [IO.File]::ReadAllText("$src\..\License.txt").ReplaceLineEndings()
if ($license -cne [IO.File]::ReadAllText("$dest\License.txt").ReplaceLineEndings()) {
    throw 'The bundled PSReadLine license differs from the upstream license.'
}

$work = [IO.Directory]::CreateDirectory("$PSScriptRoot\obj\source").FullName

foreach ($file in [IO.Directory]::EnumerateFiles($src, '*.cs')) {
    $name = [IO.Path]::GetFileName($file)
    if ($name -in 'OnImportAndRemove.cs', 'AssemblyInfo.cs') {
        continue
    }

    $code = [IO.File]::ReadAllText($file).Replace("`r`n", "`n")
    [IO.File]::WriteAllText("$work\$name", $code)
}

[IO.File]::Copy("$src\PSReadLineResources.resx", "$work\PSReadLineResources.resx", $true)

# Apply the patch to a build copy only. The original checkout stays untouched.
$prefix = [IO.Path]::GetRelativePath($root, $work).Replace('\', '/')
& git -C $root -c core.autocrlf=false apply -p2 "--directory=$prefix" --whitespace=nowarn "$PSScriptRoot\PSReadLine-2.4.5.patch"
if ($LASTEXITCODE -or ![IO.File]::ReadAllText("$work\ReadLine.cs").Contains('InitializeDraftHistory();')) {
    throw 'PSReadLine source patch did not apply.'
}

# Keep upstream resource names and external PowerShell APIs. Only move the editor types.
foreach ($file in [IO.Directory]::EnumerateFiles($work, '*.cs')) {
    $code = [IO.File]::ReadAllText($file)
    $code = $code -creplace '(?m)^(namespace|using) Microsoft\.PowerShell(?=;|\s|\.Internal[; {]|\.(?:Internal|PSReadLine)$|\.PSReadLine[; {])', '$1 PwshPushpin.ScriptReader'
    $code = $code -creplace '(?<![\w.])PowerShell\.KeyHandler\b', 'PwshPushpin.ScriptReader.KeyHandler'
    $code = $code.Replace('public partial class PSConsoleReadLine', 'internal partial class PSConsoleReadLine')
    if ($file.EndsWith('\DynamicHelp.cs')) {
        $code = "using Pager = Microsoft.PowerShell.Pager;`n" + $code
    }

    [IO.File]::WriteAllText($file, $code)
}

$settings = @{
    DOTNET_CLI_HOME                    = "$PSScriptRoot\obj\dotnet"
    DOTNET_CLI_TELEMETRY_OPTOUT        = '1'
    DOTNET_GENERATE_ASPNET_CERTIFICATE = 'false'
    DOTNET_ADD_GLOBAL_TOOLS_TO_PATH    = 'false'
    DOTNET_NOLOGO                      = '1'
    TEMP                               = "$PSScriptRoot\obj"
    TMP                                = "$PSScriptRoot\obj"
    NUGET_HTTP_CACHE_PATH              = "$PSScriptRoot\obj\nuget-http"
    NUGET_PLUGINS_CACHE_PATH           = "$PSScriptRoot\obj\nuget-plugins"
    NUGET_PACKAGES                     = $packages
}

$previous = @{}

try {
    foreach ($name in $settings.Keys) {
        $previous[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, $settings[$name])
    }

    & dotnet build "$PSScriptRoot\Pushpin.ScriptReader.csproj" -c Release --source $packages `
        "-p:Version=$version" "-p:InstalledModule=$module" -p:UseSharedCompilation=false -p:NuGetAudit=false --nologo -v:minimal
    if ($LASTEXITCODE) {
        throw 'Build failed.'
    }
} finally {
    foreach ($name in $previous.Keys) {
        # Preserve the distinction between an absent variable and an empty value.
        [Environment]::SetEnvironmentVariable($name, ($previous[$name] ?? [NullString]::Value))
    }
}

$target = "$dest\Pushpin.ScriptReader.dll"
$temp = "$PSScriptRoot\obj\$([guid]::NewGuid().ToString('N')).tmp"
[IO.File]::Copy("$PSScriptRoot\bin\Release\netstandard2.0\Pushpin.ScriptReader.dll", $temp)
if ([IO.File]::Exists($target)) {
    [IO.File]::Replace($temp, $target, [NullString]::Value)
} else {
    [IO.File]::Move($temp, $target)
}
