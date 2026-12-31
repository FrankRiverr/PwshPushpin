#Requires -Version 7.3
[CmdletBinding(DefaultParameterSetName = 'Installer')]
param(
    [Parameter(ParameterSetName = 'Installer')]
    [string]$Msi,
    [Parameter(Mandatory, ParameterSetName = 'Source')]
    [switch]$SourceOnly
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\installer\Common.ps1"
$release = Get-PushpinReleaseInfo "$PSScriptRoot\PwshPushpin"

if ($SourceOnly) {
    $tracked = git -C $PSScriptRoot -c core.quotePath=false ls-files -- .
    if ($LASTEXITCODE -or !$tracked) {
        throw 'Run the source check from a Git checkout.'
    }

    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $count = 0
    foreach ($path in $tracked) {
        $file = Join-Path $PSScriptRoot $path
        if (!(Test-Path -LiteralPath $file)) {
            continue
        }

        $item = Get-Item -LiteralPath $file -Force
        if ($item.LinkType -or $item.PSIsContainer -or $item.Length -gt 2MB) {
            throw "Unexpected source file $path."
        }

        $text = [IO.File]::ReadAllText($file, $utf8)
        if ($text.Contains([char]0) -or $text.Contains($PSScriptRoot) -or $text.Contains($env:USERPROFILE + '\') -or
            $text -match '(?i)[a-z]:[\\/](Users|UserSpace)[\\/]|g-p-[a-f0-9]{32}|BEGIN (RSA |OPENSSH )?PRIVATE KEY-----') {
            throw "Check private data in $path."
        }

        if ($path -match '\.ps(m|d)?1$') {
            $parseErrors = $null
            $null = [Management.Automation.Language.Parser]::ParseInput($text, $file, [ref]$null, [ref]$parseErrors)
            if ($parseErrors.Count) {
                throw "PowerShell syntax error in $path."
            }
        }

        $count++
    }

    "PASS checked $count tracked source files."
    return
}

if (!$Msi) {
    $Msi = "$PSScriptRoot\dist\windows\PwshPushpin-$($release.Version)-win-x64.msi"
}

$msiPath = (Get-Item -LiteralPath $Msi).FullName
$digest = (Get-FileHash -LiteralPath $msiPath -Algorithm SHA256).Hash
$tested = & "$PSScriptRoot\installer\Test-Packages.ps1" -Msi $msiPath -PassThru

$log = [IO.Directory]::CreateDirectory("$PSScriptRoot\lab\release-$([guid]::NewGuid().ToString('N').Substring(0,8))").FullName
$suites = @(
    'Help', 'Smoke', 'Isolation', 'Snapshots', 'Full', 'Batch', 'Bindings', 'Scripts', 'Plans',
    'Editor', 'Completion', 'Revision', 'Trials', 'Listing', 'Console', 'Interruption'
)

foreach ($suite in $suites) {
    & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$PSScriptRoot\tests\Run.ps1" -ModuleDirectory $tested.Directory -ExpectedDigest $tested.Digest -Suite $suite *> "$log\$suite.log"
    if ($LASTEXITCODE) {
        Get-Content -LiteralPath "$log\$suite.log" -Tail 16
        throw "Release suite $suite failed."
    }

    "PASS $suite"
}

if ((Get-FileHash -LiteralPath $msiPath).Hash -cne $digest -or (Get-PushpinModuleDigest $tested.Directory) -cne $tested.Digest) {
    throw 'MSI or extracted module changed while testing'
}

@{
    SHA256       = $digest
    ModuleSHA256 = $tested.Digest
    Passed       = $suites
    HostVersion  = $PSVersionTable.PSVersion.ToString()
} | ConvertTo-Json | Set-Content -LiteralPath "$log\passed.json" -Encoding utf8BOM
"$($suites.Count) suites passed. $digest. Logs under $log"
