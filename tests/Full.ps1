param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$env:PUSHPIN_FULL = 'before'
$global:FullData = @{ Label = '漢字-Ω'; Count = 7 }
$global:FullData.Self = $global:FullData
$linked = $global:FullData
$global:FullScope = 'global'
$global:__umbrella = 'nonreserved'
$global:PSCustomMarker = 'custom'
$script:checks = 0

function Assert-Full([bool]$Test, [string]$Message) {
    if (!$Test) {
        throw $Message
    }

    $script:checks++
}

function global:Get-FullValue([int]$Delta) {
    $global:FullData.Count += $Delta
    "$($global:FullData.Label)/$($global:FullData.Count)"
}

function global:Get-UnusedMarker {
    'available'
}

Set-Alias -Scope Global -Name full-value -Value Get-FullValue
Remove-Alias -Scope Global -Name echo -Force
$script:PSDefaultParameterValues['Get-ChildItem:Force'] = $true
$null = New-PSDrive -Scope Global -Name FullDrive -PSProvider FileSystem -Root $Root
$env:FULL_MARKER = 'marker'

function Test-PlainFull {
    $image = New-Starter {
        Get-UnusedMarker
        $env:FULL_MARKER
        $global:__umbrella
    } -Engine powershell -Snapshot Full -OutputFile .\desktop.exe
    $result = Invoke-Starter $image.FullName
    Assert-Full ($result.Complete -and ($result.Output -join '/') -ceq 'available/marker/nonreserved') "Desktop restore $($result.Errors)"
}

Test-PlainFull
$prefixModule = "$Root\PrefixProbe.psm1"
[IO.File]::WriteAllText($prefixModule, @'
function Get-Entry {
    'prefix'
}
Set-Alias -Name Get-Shortcut -Value Get-Entry
Export-ModuleMember -Function Get-Entry -Alias Get-Shortcut
'@)
Import-Module -Name $prefixModule -Prefix Saved -Scope Global

$moduleFile = "$Root\FullProbe.psm1"
[IO.File]::WriteAllText($moduleFile, @'
$script:Label = 'default'
function Set-ProbeLabel([string]$Value) {
    $script:Label = $Value
}
function Get-ProbeLabel {
    $script:Label
}
function Get-ProbePrivate {
    'private'
}
function Get-ProbeOmitted {
    'not imported'
}
Set-Alias -Name probe-label -Value Get-ProbeLabel
Set-Alias -Name removed-probe -Value Get-ProbeLabel
Export-ModuleMember -Function Get-ProbeLabel, Set-ProbeLabel, Get-ProbeOmitted -Alias probe-label, removed-probe
'@)
Import-Module -Name $moduleFile -Scope Global -Function Get-ProbeLabel, Set-ProbeLabel -Alias '*'
Set-ProbeLabel 'changed'
Remove-Alias -Name removed-probe -Scope Global
Assert-Full (!(Test-Path Function:Get-ProbeOmitted) -and !(Test-Path Alias:echo) -and (Get-SavedShortcut) -ceq 'prefix') 'Invalid reference session'

$dll = "$Root\FullFixture.dll"
Add-Type -TypeDefinition 'namespace FullFixture {public static class Options {public static int Number;}}' -OutputAssembly $dll
$null = [Reflection.Assembly]::LoadFrom($dll)
[FullFixture.Options]::Number = 73

[IO.File]::WriteAllText("$PWD\late.ps1", @'
$call = 'full-' + 'value'
& $call 2
[object]::ReferenceEquals($global:FullData, $linked)
[object]::ReferenceEquals($linked.Self, $linked)
probe-label
[bool](Get-Alias -Name removed-probe -ErrorAction Ignore)
[FullFixture.Options]::Number
$env:PUSHPIN_FULL
$global:PSCustomMarker
$FullScope
$global:FullScope
$FullDynamic
Get-SavedShortcut
Test-Path Function:Get-ProbeOmitted
Test-Path Alias:echo
Test-Path FullDrive:\
$PSDefaultParameterValues['Get-ChildItem:Force']
'@)

[IO.File]::WriteAllText("$Root\Capture.ps1", @'
$FullScope = 'script'
Set-Variable -Name FullDynamic -Value 'outer'
function New-FullFixture {
    $FullScope = 'local'
    Set-Variable -Name FullDynamic -Value 'inner'
    New-Starter {
        & .\late.ps1
        $script:FullScope
        $script:FullDynamic
    } -Snapshot fULL -StrictSnapshot -OutputFile .\full.exe
}

New-FullFixture
'@)
$saved = & "$Root\Capture.ps1"
$info = Get-Starter $saved
Assert-Full ($info.Snapshot -ceq 'Full' -and $info.SnapshotRequest -ceq 'Full') 'Full tier'
Assert-Full ($info.SavedFunctions -contains 'Get-UnusedMarker' -and $info.SavedAliases -contains 'full-value') 'Unreferenced commands'
Assert-Full ($info.RequiredModules -contains $moduleFile -and $info.AssemblyCount -ge 1) 'Unreferenced module and .NET assembly'
Assert-Full ($info.SavedFunctions -notcontains 'New-Starter' -and $info.SavedFunctions -notcontains 'Get-ProbePrivate' -and
    $info.SavedAliases -notcontains 'Invoke-Starter' -and !($info.RequiredModules -match 'PwshPushpin\.ps[dm]1$')) 'Recorder or module private command leaked'
Assert-Full ($info.VariableCount -gt 0 -and !$info.Diagnostics.Count -and !$info.CompactDirect) 'Incomplete metadata'
Assert-Full ((Get-Starter $saved -Command).Trim().StartsWith('& .\late.ps1')) 'Task text changed'

$env:PUSHPIN_FULL = 'after'
$global:FullData.Count = -1
[FullFixture.Options]::Number = 1
Set-ProbeLabel 'caller'
Remove-Alias -Name full-value -Scope Global
Remove-Item -LiteralPath Function:Get-FullValue
$r = Invoke-Starter $saved.FullName
$expected = '漢字-Ω/9|True|True|changed|False|73|before|custom|local|global|inner|prefix|False|False|True|True|script|outer'
Assert-Full ($r.Complete -and $r.ExitCode -eq 0 -and ($r.Output -join '|') -ceq $expected) "Restore $($r.Output -join '|') $($r.Errors) $($r.ReportError)"
Assert-Full ((Get-ProbeLabel) -eq 'caller' -and $global:FullData.Count -eq -1 -and [FullFixture.Options]::Number -eq 1) 'Caller changed'

try {
    $null = Invoke-Starter $saved.FullName -InSession
    throw 'InSession accepted Full.'
} catch {
    if ($_.Exception.Message -notlike 'Full snapshots require*') {
        throw
    }
}

Assert-Full ($env:PUSHPIN_FULL -eq 'after') 'InSession rejection happened after restoration'
Assert-Full (!(Test-Path Alias:echo) -and !(Test-Path Alias:removed-probe) -and !(Test-Path Function:Get-ProbePrivate)) 'Restoration leaked commands'
'PASS unreferenced commands, modules, scopes, aliases, data graph, assembly and isolation.'

$global:Unsaveable = [IO.MemoryStream]::new()
$global:DataOnly = [pscustomobject]@{ Id = 8 }
Add-Member -InputObject $global:DataOnly -MemberType ScriptProperty -Name Touch -Value {
    $env:PUSHPIN_GETTER = 'bad'
    1
}
$null = New-Module -Name TemporaryProbe -ScriptBlock {
    function Get-TemporaryValue {
        'temporary'
    }
    Export-ModuleMember -Function Get-TemporaryValue
} | Import-Module -Global

$partial = New-Starter {
    [IO.File]::WriteAllText("$PWD\should-not-run", 'bad')
    & $unknown
    & .\missing.ps1
} -Snapshot Full -WarningAction SilentlyContinue -OutputFile .\partial.exe
$notes = (Get-Starter $partial).Diagnostics -join ' '
Assert-Full ($notes -like '*Unsaveable*' -and $notes -like '*DataOnly*' -and $notes -like '*TemporaryProbe*') "Missing exclusions $notes"
Assert-Full ($notes -notlike '*Dynamic command*' -and $notes -notlike '*missing.ps1*') 'Full analyzed the task'
Assert-Full (!$env:PUSHPIN_GETTER -and ![IO.File]::Exists("$PWD\should-not-run")) 'Capture ran user code'

try {
    $null = New-Starter { 'ok' } -Snapshot Full -StrictSnapshot -OutputFile .\strict.exe
    throw 'Expected strict rejection.'
} catch {
    if ($_.Exception.Message -notlike '*Unsaveable*') {
        throw
    }
}

Assert-Full (![IO.File]::Exists("$PWD\strict.exe")) 'Strict rejection created an EXE'
try {
    $null = New-Starter -Reader { 'if (' } -Snapshot Full -OutputFile .\invalid.exe
    throw 'Invalid task was accepted.'
} catch {
    if ($_.Exception.Message -notlike 'Invalid task *at line*') {
        throw
    }
}

Assert-Full (![IO.File]::Exists("$PWD\invalid.exe")) 'Invalid draft created an EXE'
$global:Unsaveable.Dispose()
$auto = New-Starter { 1 } -OutputFile .\auto.exe
Assert-Full ((Get-Starter $auto).Snapshot -eq 'Light') 'Full must be opt-in'
$max = New-Starter { 1 } -Snapshot Max -OutputFile .\max.exe
Assert-Full ((Get-Starter $max).SavedFunctions -notcontains 'Get-UnusedMarker') 'Max widened'
"PASS Full $checks checks"
