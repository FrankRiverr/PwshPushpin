param([Parameter(Mandatory)][string]$Root, [switch]$Uninstall)

$ErrorActionPreference = 'Stop'
if ($HOME -ne "$Root\user" -or $env:TEMP -ne "$Root\temp") {
    throw 'Run this test through tests\Run.ps1 in an isolated profile.'
}

$repo = Split-Path -Parent $PSScriptRoot
$install = Join-Path $repo 'installer\Install-CurrentUser.ps1'
$manifest = Import-PowerShellDataFile -LiteralPath "$repo\PwshPushpin\PwshPushpin.psd1"
$userRoot = Join-Path $HOME 'Documents\PowerShell\Modules'
$expected = Join-Path $userRoot "PwshPushpin\$($manifest.ModuleVersion)"
$remove = Join-Path $repo 'installer\Uninstall-CurrentUser.ps1'

if ($Uninstall) {
    $env:PSModulePath = "$Root\模块;$userRoot;$PSHOME\Modules"
    $before = $env:PSModulePath
    $other = Join-Path $userRoot 'PwshPushpin\99.1.2'
    $null = [IO.Directory]::CreateDirectory($other)
    [IO.File]::WriteAllText("$other\sentinel.txt", 'keep')

    & $remove -Version $manifest.ModuleVersion -WhatIf
    if (!(Test-Path -LiteralPath "$expected\PwshPushpin.psd1")) {
        throw 'WhatIf removed the current-user module.'
    }

    $extra = Join-Path $expected 'unrelated.txt'
    [IO.File]::WriteAllText($extra, 'keep')
    try {
        & $remove
        throw 'Uninstall accepted an unexpected file.'
    } catch {
        if ($_.Exception.Message -notlike '*Unexpected module file*' -or [IO.File]::ReadAllText($extra) -cne 'keep') {
            throw
        }
    }

    [IO.File]::Delete($extra)
    $locked = [IO.File]::OpenRead("$expected\PwshPushpin.psm1")
    try {
        & $remove
        throw 'Uninstall accepted a locked module.'
    } catch {
        if ($_.Exception.Message -notlike 'Cannot remove*' -or !(Test-Path -LiteralPath "$expected\GUIDELINES.md")) {
            throw
        }
    } finally {
        $locked.Dispose()
    }

    & $remove -Version $manifest.ModuleVersion
    & $remove
    if ((Test-Path -LiteralPath $expected) -or [IO.File]::ReadAllText("$other\sentinel.txt") -cne 'keep' -or
        $env:PSModulePath -cne $before -or (.\hello.exe) -cne 'Hello demo' -or $LASTEXITCODE) {
        throw 'Uninstall affected another version, the search path or the saved task.'
    }

    'PASS current-user uninstall, WhatIf, repeated removal and preservation of other versions and saved tasks.'
    return
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
try {
    & $install
    throw 'Installer accepted an unrelated search path.'
} catch {
    if ($_.Exception.Message -notlike '*missing from PSModulePath*') {
        throw
    }
}

$env:PSModulePath = "$Root\模块;$userRoot\;$PSHOME\Modules"
$before = $env:PSModulePath
& $install -WhatIf
if (Test-Path -LiteralPath $expected) {
    throw 'WhatIf wrote files.'
}

$installed = & $install
if ($installed.FullName -ne "$expected\PwshPushpin.psd1" -or $env:PSModulePath -cne $before) {
    throw 'Unexpected module location or search path change.'
}

$null = New-Starter -Help
$module = Get-Module PwshPushpin
if ($module.ModuleBase -ne $expected -or $module.ExportedCommands.Count -ne 4 -or (Get-Module PSReadLine)) {
    throw 'Automatic discovery failed or loaded the editor.'
}

try {
    & $remove
    throw 'The uninstaller removed a loaded module.'
} catch {
    if ($_.Exception.Message -notlike 'Close PowerShell sessions*') {
        throw
    }
}

$project = 'demo'
$null = New-Starter {
    $env:PUSHPIN_DEMO = $project
    "Hello $project"
} -OutputFile .\hello.exe

$project = 'changed'
$text = .\hello.exe
$code = $LASTEXITCODE
$result = Invoke-Starter .\hello.exe
if ($text -cne 'Hello demo' -or $code -ne 0 -or !$result.Complete -or $result.ExitCode -ne 0 -or
    $result.Output[0] -cne $text -or 'PUSHPIN_DEMO' -notin $result.EnvironmentChanges.Name -or $env:PUSHPIN_DEMO) {
    throw 'The direct command and report example failed.'
}

try {
    & $install
    throw 'The installer overwrote a version in use.'
} catch {
    if ($_.Exception.Message -notlike 'Review the existing installation*') {
        throw
    }
}

'PASS current-user installation, discovery, direct execution, report output and conflict handling.'
