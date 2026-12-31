#Requires -Version 7.3
[CmdletBinding(SupportsShouldProcess)]
param([switch]$Prewarm)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Common.ps1"
. "$PSScriptRoot\SourceTree.ps1"

$directory = Get-PushpinUserDirectory
$source = Get-PushpinReleaseInfo "$PSScriptRoot\..\PwshPushpin"
$destination = Join-Path $directory $source.Version.ToString()
$action = 'Install PwshPushpin for the current user'
if ($Prewarm) {
    $action += ' and register the prewarm manager at logon'
}

if (!$PSCmdlet.ShouldProcess($destination, $action)) {
    return
}

if (Test-Path -LiteralPath $destination) {
    throw "Review the existing installation at $destination before replacing it."
}

$tree = [PushpinSourceTree]::new($directory)
$published = $false
$stage = Join-Path $directory ('.install-' + [guid]::NewGuid().ToString('N'))
try {
    $tree.Prepare()
    Write-PushpinModule $stage
    $installed = Get-PushpinReleaseInfo $stage
    if ($installed.Version -ne $source.Version) {
        throw 'The module version changed during installation.'
    }

    [IO.Directory]::Move($stage, $destination)
    $published = $true
    if ($Prewarm) {
        try {
            Invoke-PushpinRegistration -Directory $destination -Operation register
        } catch {
            throw "PwshPushpin was installed without a confirmed logon registration. Retry with the manager's register command. $_"
        }
    }
} finally {
    if ([IO.Directory]::Exists($stage)) {
        [IO.Directory]::Delete($stage, $true)
    }

    if (!$published) {
        $tree.Rollback()
    }
}

Get-Item -LiteralPath "$destination\PwshPushpin.psd1"
