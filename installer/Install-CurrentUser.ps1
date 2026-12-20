#Requires -Version 7.3
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Common.ps1"
$directory = Get-PushpinUserDirectory
$source = Get-PushpinReleaseInfo "$PSScriptRoot\..\PwshPushpin"
$destination = Join-Path $directory $source.Version.ToString()
if (!$PSCmdlet.ShouldProcess($destination, 'Install PwshPushpin for the current user')) {
    return
}

if (Test-Path -LiteralPath $destination) {
    throw "Review the existing installation at $destination before replacing it."
}

$null = [IO.Directory]::CreateDirectory($directory)
$stage = Join-Path $directory ('.install-' + [guid]::NewGuid().ToString('N'))
try {
    Write-PushpinModule $stage
    $installed = Get-PushpinReleaseInfo $stage
    if ($installed.Version -ne $source.Version) {
        throw 'The module version changed during installation.'
    }

    [IO.Directory]::Move($stage, $destination)
} finally {
    if ([IO.Directory]::Exists($stage)) {
        [IO.Directory]::Delete($stage, $true)
    }
}

Get-Item -LiteralPath "$destination\PwshPushpin.psd1"
