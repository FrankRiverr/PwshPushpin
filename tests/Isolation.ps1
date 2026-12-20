param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Run only in the isolated test process.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"

function Assert-Probe($Condition, [string]$Target) {
    if (!$Condition) {
        throw "Isolation check failed for $Target"
    }

    $script:checks++
}

$public = 'Get-Starter,Invoke-Starter,New-Starter,Set-Starter'
$fixture = [IO.Directory]::CreateDirectory("$Root\模块\SideEffectFixture").FullName
[IO.File]::WriteAllText("$fixture\SideEffectFixture.psm1", @'
$env:PUSHPIN_IMPORTED='unexpected'
function Invoke-SideEffectProbe { 'fixture' }
Export-ModuleMember -Function Invoke-SideEffectProbe
'@)
$other = [IO.Directory]::CreateDirectory("$Root\模块\Neighbour").FullName
[IO.File]::WriteAllText("$other\Neighbour.psm1", @'
$script:Secret=42
function Get-PushpinPlan {'neighbour-plan'}
function Get-PushpinOutcome {'neighbour-outcome'}
function Read-ScriptDraft {'neighbour-draft'}
function Get-SessionEnvironmentSnapshot {$script:Secret}
Export-ModuleMember -Function Get-PushpinPlan,Get-PushpinOutcome,Read-ScriptDraft,Get-SessionEnvironmentSnapshot
'@)
Import-Module Neighbour
$peer = Get-Module Neighbour

function Test-OriginalBindings {
    Assert-Probe ([object]::ReferenceEquals((Get-Module Neighbour), $peer)) 'neighbour identity'
    Assert-Probe ((Get-PushpinPlan) -ceq 'neighbour-plan' -and (Read-ScriptDraft) -ceq 'neighbour-draft' -and (Get-PushpinOutcome) -ceq 'neighbour-outcome') 'private names'
    Assert-Probe ((Get-SessionEnvironmentSnapshot) -eq 42) 'private state'
    Assert-Probe (!$env:PUSHPIN_IMPORTED -and !(Get-Module SideEffectFixture)) 'command resolution imported another module'
    Assert-Probe ($env:PATH -ceq $savedPath -and $env:PSModulePath -ceq $savedSearch -and $PWD.Path -ceq "$Root\任务 dir") 'environment'
}

$savedPath = $env:Path
$savedSearch = $env:PSModulePath
$global:LASTEXITCODE = 63
$null = New-Starter -Reader { throw 'Reader must not run on WhatIf' } -OutputFile .\test.exe -WhatIf
Assert-Probe (!(Test-Path .\test.exe)) 'WhatIf'
$manager = Get-Module PwshPushpin
Assert-Probe ((($manager.ExportedCommands.Keys | Sort-Object) -join ',') -ceq $public) 'exports'
Assert-Probe (!$manager.ExportedVariables.Count -and !$manager.ExportedCmdlets.Count -and $manager.ExportedAliases.Count -eq 1) 'export kinds'
Assert-Probe (((Get-Command -Module PwshPushpin | Sort-Object Name).Name -join ',') -ceq $public) 'visible commands'
Test-OriginalBindings
$null = New-Starter -Reader { return } -OutputFile .\test.exe
Assert-Probe (!(Test-Path .\test.exe)) 'cancel'
$draft = New-Starter -Reader { "'private reader'" } -OutputFile .\test.exe
Assert-Probe ((Get-Starter $draft -Command) -ceq "'private reader'") 'private reader resolution'
$null = New-Starter { Invoke-SideEffectProbe } -OutputFile .\unloaded.exe
Test-OriginalBindings
$target = New-Starter { Get-SessionEnvironmentSnapshot } -OutputFile .\neighbour.exe
Assert-Probe ($LASTEXITCODE -eq 63) 'generation exit code'
try {
    . Invoke-Starter $target.FullName
    throw 'Dot-source accepted'
} catch {
    if ($_.Exception.Message -notlike '*Dot-sourcing*') {
        throw
    }
}

Assert-Probe (!(Test-Path Function:Read-PushpinPackage)) 'dot-source leaked helpers'
$null = Invoke-Starter $target.FullName -WhatIf
Assert-Probe ($LASTEXITCODE -eq 63) 'WhatIf changed last exit'
$r = Invoke-Starter $target.FullName
Assert-Probe ($r.Complete -and $r.Output[0] -eq 42 -and $LASTEXITCODE -eq 0) "isolated execution $($r.Errors)"
Test-OriginalBindings
Remove-Module PwshPushpin
Test-OriginalBindings
Assert-Probe (!(Test-Path Alias:Invoke-Starter) -and !(Test-Path Function:New-Starter)) 'unload'

function global:Get-Starter {
    'owned'
}

Set-Alias Invoke-Starter Get-Date -Scope Global
try {
    Import-Module PwshPushpin -ErrorAction Stop
} catch {
    $failure = $_.Exception.Message
}

Assert-Probe ($failure -and (Get-Starter) -ceq 'owned' -and (Get-Alias Invoke-Starter).Definition -eq 'Get-Date') 'public conflict'
"PASS isolation $checks checks"
exit 0
