#Requires -Version 7.3
[CmdletBinding(SupportsShouldProcess)]
param([version]$Version)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Common.ps1"
. "$PSScriptRoot\SourceTree.ps1"

$directory = Get-PushpinUserDirectory
if (!$Version) {
    $Version = (Get-PushpinReleaseInfo "$PSScriptRoot\..\PwshPushpin").Version
}

$destination = Join-Path $directory $Version.ToString()
if (!(Test-Path -LiteralPath $destination)) {
    return
}

if ((Get-Item -LiteralPath $destination -Force).LinkType) {
    throw "Refusing to remove a linked module directory at $destination."
}

$installed = Get-PushpinReleaseInfo $destination
if ($installed.Version -ne $Version) {
    throw "The installed manifest does not match version $Version."
}

if ($destination -in (Get-Module PwshPushpin).ModuleBase) {
    throw 'Close PowerShell sessions using this version and retry in a fresh pwsh -NoProfile session.'
}

# Check the entire file list before deleting anything. Leave unrelated versions intact.
$null = Get-PushpinModuleDigest $destination
if (!$PSCmdlet.ShouldProcess($destination, 'Drain the manager, unregister its logon task and uninstall the current user module')) {
    return
}

Invoke-PushpinRegistration -Directory $destination -Operation drain

# Check for open modules and read-only files before removing the first file.
foreach ($name in $installed.Files) {
    $file = Join-Path $destination $name
    try {
        [IO.File]::Open($file, 'Open', 'ReadWrite', 'None').Dispose()
    } catch {
        throw "Cannot remove $file. Check permissions and close sessions using the module."
    }
}

Invoke-PushpinRegistration -Directory $destination -Operation unregister

$folders = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($name in $installed.Files) {
    $file = Join-Path $destination $name
    [IO.File]::Delete($file)
    $folder = [IO.Path]::GetDirectoryName($file)
    while ($folder -ne $destination -and $folders.Add($folder)) {
        $folder = [IO.Path]::GetDirectoryName($folder)
    }
}

foreach ($path in @($folders | Sort-Object Length -Descending) + @($destination)) {
    if (![IO.Directory]::GetFileSystemEntries($path).Length) {
        [IO.Directory]::Delete($path, $false)
    }
}

$tree = [PushpinSourceTree]::new($directory)
$tree.Release()
