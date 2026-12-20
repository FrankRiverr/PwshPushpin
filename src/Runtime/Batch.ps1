param(
    [string]$TaskId, [string]$SessionKey, [string]$Mode,
    [switch]$CaptureResult, [switch]$BatchProfile, [switch]$Compact, [switch]$TextInput
)

$ErrorActionPreference = 'Stop'
$null = [Reflection.Assembly]::LoadFrom("$PSScriptRoot\Pushpin.LocalEngine.dll")
$state = [PwshPushpin.LocalEngine.Engine]::RunBatch(
    $PSScriptRoot, $TaskId, $SessionKey, $PROFILE, [bool]$TextInput, [bool]$BatchProfile, [bool]$Compact)

if ($state.FileView) {
    . "$PSScriptRoot\FileView.ps1"
}

exit [PwshPushpin.LocalEngine.Engine]::CompleteBatch($state)
