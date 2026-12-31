#Requires -Version 7.3
[CmdletBinding()]
param([Parameter(Mandatory)][version]$Version)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath("$PSScriptRoot\..\..")
$project = "$root\src\Pushpin.Controller.csproj"
$artifacts = "$root\lab\sdk\manager"
$target = "$root\lab\build\Pushpin.Controller.exe"
$cache = if ($env:NUGET_PACKAGES) {
    $env:NUGET_PACKAGES
} else {
    Join-Path $HOME '.nuget\packages'
}

# Build.ps1 calls this script in a dedicated process so the SDK settings stay local.
$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = '0'
$env:DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE = 'true'
$env:TEMP = $env:TMP = "$root\lab"
$env:DOTNET_CLI_HOME = "$root\lab\dotnet"
$env:NUGET_PACKAGES = $cache
$env:DOTNET_NOLOGO = '1'

& dotnet restore $project --source $cache --artifacts-path $artifacts -r win-x64 --nologo
if ($LASTEXITCODE) {
    throw 'Offline controller restore failed. Populate the SDK package cache first.'
}

& dotnet publish $project --no-restore --artifacts-path $artifacts --nologo -r win-x64 -c Release `
    "-p:NativeBinary=$target" "-p:Version=$Version" '-p:IncludeSourceRevisionInInformationalVersion=false'
if ($LASTEXITCODE -or ![IO.File]::Exists($target)) {
    throw 'Cannot build the desktop controller.'
}
