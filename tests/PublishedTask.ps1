#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)][ValidateSet('pwsh', 'powershell')][string]$Engine,
    [Parameter(Mandatory)][ValidateSet('Variable', 'Runner', 'Legacy')][string]$Case,
    [ValidateSet('Command', 'Result')][string]$Mode = 'Result',
    [Parameter(Mandatory)][string]$OutputFile
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\WarmCommon.ps1"
$module = Import-Module "$Root\reference\PwshPushpin.psd1" -PassThru
if ($module.Version -ne [version]'1.0.0') {
    throw 'A published 1.0.0 build is required to create compatibility fixtures.'
}

if ($Case -eq 'Variable') {
    $global:SavedVariableValue = ("压缩 Ω Δ — á `n" * 32768) + $engine
    $null = New-Starter {
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($global:SavedVariableValue)))
        } finally {
            $sha.Dispose()
        }

        exit 37
    } -Engine $engine -Snapshot Medium -OutputMode Result -OutputFile $OutputFile
} elseif ($Case -eq 'Runner') {
    $source = {
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            $bytes = [IO.File]::ReadAllBytes([IO.Path]::Combine($PSScriptRoot, $env:RUNNER_SAMPLE))
            [Convert]::ToBase64String($sha.ComputeHash($bytes))
        } finally {
            $sha.Dispose()
        }

        exit 37
    }

    $null = New-Starter $source -Engine $Engine -OutputMode $Mode -LoadProfile:($Mode -ne 'Result') -OutputFile $OutputFile
} else {
    $env:PREWARM_VALUE = '1.0.0'
    $null = New-Starter {
        "release-$env:PREWARM_VALUE"
        exit 37
    } -OutputFile $OutputFile -Engine $Engine -OutputMode Result -Snapshot Light
}
