param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$env:PUSHPIN_FROZEN = 'frozen'
$global:PushpinFlag = 11
$global:SomeNumber = 25
$record = @{X = 12 }

$another = $record

function Assert-Snapshot([bool]$Test, [string]$Message) {
    if (!$Test) {
        throw $Message
    }

    $script:checks++
}

$light = New-Starter {
    [int]37
    $env:PUSHPIN_FROZEN
} -OutputFile .\light.exe
$info = Get-Starter $light
Assert-Snapshot ($info.Snapshot -eq 'Light' -and $info.SnapshotRequest -eq 'Auto') 'Auto Light'
$medium = New-Starter {
    $record.X++
    $another.X + $global:SomeNumber
} -OutputFile .\medium.exe
Assert-Snapshot ((Get-Starter $medium).Snapshot -eq 'Medium') 'Auto Medium'
$__umbrella = @{ Name = '晴天'; Count = 2 }
$__umbrella.Cycle = $__umbrella
$otherRef = $__umbrella
$readByName = 'literal'
$aliasGraph = New-Starter {
    $__umbrella.Count += 3
    $otherRef.Cycle.Count
    $__umbrella.Name
    Get-Variable -Name readByName -ValueOnly
} -OutputFile .\aliases.exe
$readByName = 'changed'
$r = Invoke-Starter $aliasGraph.FullName
Assert-Snapshot ((Get-Starter $aliasGraph).Snapshot -eq 'Medium' -and
    $r.Complete -and ($r.Output -join '/') -ceq '5/晴天/literal' -and $__umbrella.Count -eq 2) 'cyclic references and literal variable lookup'

# Dot-sourcing switches this caller to dictionary-backed locals.
[IO.File]::WriteAllText("$Root\scope-helper.ps1", "function Get-FixtureText { 'scope' }")
$project = 'outer'
& {
    . "$Root\scope-helper.ps1"
    $project = 'demo'
    $file = New-Starter {
        $env:PUSHPIN_DEMO = $project
        "Hello $project"
    } -OutputFile .\hello.exe
    $project = 'changed'

    $info = Get-Starter $file
    Assert-Snapshot ($info.Snapshot -eq 'Medium' -and $info.VariableCount -eq 1) 'Missing caller variable after dot-sourcing'
    $lines = @(& $file.FullName)
    Assert-Snapshot ($LASTEXITCODE -eq 0 -and ($lines -join '') -ceq 'Hello demo') 'Direct output from nested caller'

    $result = Invoke-Starter $file.FullName
    $change = @($result.EnvironmentChanges | Where-Object Name -eq 'PUSHPIN_DEMO')
    Assert-Snapshot ($result.Complete -and $result.ExitCode -eq 0 -and ($result.Output -join '') -ceq 'Hello demo' -and
        $change.Count -eq 1 -and $change[0].After -ceq 'demo' -and !(Test-Path Env:PUSHPIN_DEMO) -and
        $project -ceq 'changed') 'Nested caller snapshot or environment isolation'
}

& {
    Set-Variable -Name project -Value 'dynamic'
    $file = New-Starter { $project; $script:project } -OutputFile .\scopes.exe
    $result = Invoke-Starter $file.FullName
    Assert-Snapshot ($result.Complete -and ($result.Output -join '/') -ceq 'dynamic/outer') 'Dynamic local shadowing script scope'
}

Assert-Snapshot ($project -ceq 'outer') 'Nested capture changed the parent'

$localAssignment = New-Starter {
    $inside = 9
    $inside
} -OutputFile .\assigned.exe
Assert-Snapshot ((Get-Starter $localAssignment).Snapshot -eq 'Light') 'assignment inside a command does not require external data'
$global:SomeNumber = 10
$r = Invoke-Starter $medium.FullName
Assert-Snapshot ($r.Complete -and $r.Output[0] -eq 38 -and $record.X -eq 12 -and $global:SomeNumber -eq 10) "Reference mismatch $($r.Errors)"
$var = 'SomeNumber'
$dynamic = New-Starter {
    Get-Variable -Name $var -ValueOnly
} -OutputFile .\dynamic.exe -WarningAction SilentlyContinue
$global:SomeNumber = 16
$r = Invoke-Starter $dynamic.FullName
Assert-Snapshot ($r.Output[0] -eq 10) "Dynamic variable $($r.Errors)"
try {
    New-Starter {
        $record
    } -Snapshot Light -OutputFile .\rejected.exe
    throw 'should reject'
} catch {
    if ($_.Exception.Message -notlike 'InsufficientSnapshot*') {
        throw
    }
}

Assert-Snapshot (![IO.File]::Exists("$PWD\rejected.exe")) 'Rejected snapshot created output'
$env:PUSHPIN_FROZEN = 'caller'
$global:PushpinFlag = 42
$dir = $PWD.Path
$inplace = New-Starter {
    $env:PUSHPIN_ACTION = 'edited'
    $record.X++
    $global:PushpinFlag++
    [pscustomobject]@{
        PID      = $PID
        Runspace = [runspace]::DefaultRunspace.InstanceId
        Saved    = $env:PUSHPIN_FROZEN
        N        = $another.X
    }
} -OutputFile .\session.exe
$global:PushpinFlag = -1
$env:PUSHPIN_FROZEN = 'updated'
$env:PUSHPIN_EXTRA = 'keep'
Set-Location -LiteralPath $Root
$null = Invoke-Starter $inplace.FullName -InSession -WhatIf
Assert-Snapshot ($PWD.Path -eq $Root -and $env:PUSHPIN_FROZEN -eq 'updated' -and $global:PushpinFlag -eq -1 -and !$env:PUSHPIN_ACTION) 'InSession WhatIf mutated caller'
$result = Invoke-Starter $inplace.FullName -InSession
Assert-Snapshot ($result.PID -eq $PID -and $result.Runspace -eq [runspace]::DefaultRunspace.InstanceId -and $result.N -eq 13) 'Expected same runspace and restored object graph'
Assert-Snapshot ($PWD.Path -eq $dir -and $result.Saved -eq 'caller' -and $env:PUSHPIN_ACTION -eq 'edited' -and $env:PUSHPIN_EXTRA -eq 'keep' -and $global:PushpinFlag -eq 43) 'Incorrect InSession effects'
Assert-Snapshot ($record.X -eq 12 -and !(Get-ChildItem -LiteralPath $env:TEMP -Filter 'PwshPushpin-*.ps1')) 'Local variables or task files leaked'
$bad = New-Starter { exit 55 } -OutputFile .\bad.exe
$env:PUSHPIN_FROZEN = 'still here'
try {
    Invoke-Starter $bad.FullName -InSession
    throw 'expected exit rejection'
} catch {
    if ($_.Exception.Message -notlike '*without exit*') {
        throw
    }
}

Assert-Snapshot ($env:PUSHPIN_FROZEN -ceq 'still here') 'Exit rejection changed caller'
$dll = "$Root\Fixture.dll"
Add-Type -TypeDefinition 'namespace SnapshotFixture {public static class Sample { public static int N; public static int Value() {return N + 1;} }}' -OutputAssembly $dll
$null = [Reflection.Assembly]::LoadFrom($dll)
[SnapshotFixture.Sample]::N = 41
$max = New-Starter { [SnapshotFixture.Sample]::Value() } -OutputFile .\max.exe
$info = Get-Starter $max
Assert-Snapshot ($info.Snapshot -eq 'Max' -and $info.AssemblyCount -eq 1) "Auto Max assembly count $($info.AssemblyCount)"
try {
    New-Starter {
        [SnapshotFixture.Sample]::Value()
    } -Snapshot Medium -OutputFile .\rejected.exe
    throw 'should reject'
} catch {
    if ($_.Exception.Message -notlike 'InsufficientSnapshot*') {
        throw
    }
}

$scriptFile = "$dir\source.ps1"
[IO.File]::WriteAllText($scriptFile, '[IO.File]::WriteAllText((Join-Path $PWD "touched"),"ok"); [SnapshotFixture.Sample]::Value() + $global:SomeNumber')
$external = New-Starter { & .\source.ps1 } -OutputFile .\external.exe
Assert-Snapshot ((Get-Starter $external).Snapshot -eq 'Max' -and !(Test-Path .\touched)) 'Opaque .ps1 was executed during generation'
[SnapshotFixture.Sample]::N = 3
$global:SomeNumber = -5
$r = Invoke-Starter $max.FullName
Assert-Snapshot ($r.Complete -and $r.Output[0] -eq 42 -and [SnapshotFixture.Sample]::N -eq 3) "DLL restore $($r.Output) $($r.Errors) $($r.ReportError)"
$r = Invoke-Starter $external.FullName
Assert-Snapshot ($r.Complete -and $r.Output[0] -eq 58 -and (Test-Path .\touched)) "Opaque script $($r.Output) $($r.Errors) $($r.ReportError)"

foreach ($tier in 'light', 'Medium', 'MAX') {
    $fixed = New-Starter { 'fixed' } -OutputFile ".\fixed-$tier.exe" -Snapshot $tier
    $info = Get-Starter $fixed
    Assert-Snapshot ($info.Snapshot -eq $tier -and $info.SnapshotRequest -eq $tier) "Unexpected tier $tier"
    $r = Invoke-Starter $fixed.FullName
    Assert-Snapshot ($r.Complete -and $r.Output[0] -eq 'fixed') "Fixed $tier $($r.Errors)"
}

"PASS snapshots $checks checks"
exit 0
