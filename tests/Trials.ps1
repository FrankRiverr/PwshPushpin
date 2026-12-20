param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"

Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\CleanStartupProbe.cs") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot\TerminalPlan.cs"))
$cli = '-NoLogo -NoProfile -NoExit -File "' + $PSScriptRoot + '\TrialsShell.ps1" "' + $Root + '"'
$run = "`e[15~"; $preview = "`e[18~"; $apply = "`e[20~"; $discard = "`e[21~"
$refresh = "`e[116;63;0;1;8;1_`e[116;63;0;0;8;1_"
$session = "`e[116;63;0;1;16;1_`e[116;63;0;0;16;1_"
$soft = "`e[13;28;13;1;16;1_`e[13;28;13;0;16;1_"
$left = "`e[D"; $undo = [string][char]26
$keys = @(); $waits = @()

function Add-Trial([string]$Name, [string[]]$Steps) {
    $script:waits += 'Trial>'
    $script:keys += "Test-Trial $Name`r"

    for ($i = 0; $i -lt $Steps.Length; $i += 2) {
        $script:waits += $Steps[$i]
        $script:keys += $Steps[$i + 1]
    }

    $script:waits += "CHECK_$Name"
    $script:keys += ''
}

$code = '$env:PUSHPIN_TRIAL="child"; "ran-$localProbe"; Add-Content -LiteralPath .\events.txt -Value "once"; exit 37'
Add-Trial Repeat @('>>>', ($code + $run), 'Exit 37', $preview, 'Exit 37', $refresh, 'Exit 37', $apply)
Add-Trial Edit @('>>>', ("'AZ'" + $soft + "'UV'" + $left + $left + $run), 'Exit 0', ("B" + $apply))
Add-Trial Undo @('>>>', ("'go'" + $soft + $run), 'Exit 0', ($undo + $apply))
Add-Trial Input @('>>>', ('$v=Read-Host "Answer"; "reply-$v"' + $run), 'Answer:', "sample`r", 'reply-sample', $discard)
Add-Trial Persist @('>>>', ('$env:PUSHPIN_TRIAL="retained"; "in-pwsh"' + $session), '[y/N]', 'n', 'InSession canceled', $session, '[y/N]', 'y', 'InSession complete', $discard)
Add-Trial Guard @('>>>', ('exit 19' + $session), '[y/N]', 'y', 'InSession failed', $discard)
Add-Trial Syntax @('>>>', ('1 +' + $run), 'Cannot apply', (" 2" + $run), 'Exit 0', $discard)
Add-Trial Long @('>>>', ("'" + ('long-text-' * 50) + "'; exit 57" + $run), 'Exit 57', $discard)
$plan = [TerminalPlan]::new($waits, $keys, 7500)
$res = $plan.Start("$PSHOME\pwsh.exe", $cli, $PWD.Path, $false)
[IO.File]::WriteAllText("$Root\trials.vt", $res.Output)
if ($plan.Failure -or $res.Error) {
    throw "$($plan.Failure) $($res.Error)"
}

foreach ($case in 'Repeat', 'Edit', 'Undo', 'Input', 'Persist', 'Guard', 'Syntax', 'Long') {
    $data = ConvertFrom-Json -AsHashtable -InputObject ([IO.File]::ReadAllText("$Root\$case.json"))
    $count = [int]($case -in 'Repeat', 'Edit', 'Undo')
    $expected = if ($case -eq 'Persist') {
        'retained'
    } else {
        'outer'
    }

    if ($data.Count -ne $count -or $data.Outer -ne $expected -or !$data.Isolated -or $data.Leaks -or
        ($case -ne 'Persist' -and $data.Last -ne 82)) {
        throw "$case $($data|ConvertTo-Json -Compress)"
    }

    if ($case -eq 'Repeat' -and ($data.Input -cne $code -or $data.Mode -ne 'Auto')) {
        throw 'Preview changed the saved policy.'
    }

    if ($case -eq 'Edit' -and ($data.Input -cne "'AZ'`n'UBV'" -or $data.Mode -ne 'Hidden')) {
        throw 'Cursor or final policy mismatch.'
    }

    if ($case -eq 'Undo' -and $data.Input -cne "'go'") {
        throw 'Undo history lost.'
    }

    "PASS $case"
}

if ([IO.File]::ReadAllLines("$PWD\events.txt").Count -ne 3 -or
    $res.Output -notmatch 'ran-caller-value' -or $res.Output -notmatch 'Preview \| cached' -or $res.Output -notmatch 'Refresh \| captured') {
    throw 'Wrong execution count, caller frame or cache behavior.'
}

if ([IO.File]::ReadAllText("$Root\history.txt") -match 'PUSHPIN_TRIAL|reply-sample|events\.txt') {
    throw 'History leak.'
}

# Inspect the exact bytes and policy using the private implementation in this
# disposable session. Never run a graphical task in the unattended suite.
Import-Module PwshPushpin
& (Get-Module PwshPushpin) {
    $ctx = @{
        Policy     = Resolve-PushpinPolicy @{
            WindowMode = 'Hidden'
        }

        Frames     = @()
        OutputMode = 'Command'
        Snapshot   = 'Auto'
    }

    $dest = "$PWD\contract.exe"
    $draft = New-PushpinDraftSession $ctx $dest $false
    try {
        $source = '$env:PUSHPIN_TEST_FREEZE'
        $env:PUSHPIN_TEST_FREEZE = 'alpha'
        $original = Get-PushpinTrialImage $draft Preview $source
        $env:PUSHPIN_TEST_FREEZE = 'beta'
        $run = Get-PushpinTrialImage $draft Run $source
        $debug = Get-PushpinTrialImage $draft Debug $source
        $base = Read-PushpinPackage $original.Path
        $f5 = Read-PushpinPackage $run.Path
        $f6 = Read-PushpinPackage $debug.Path
        if ($f5.WindowMode -ne 'Current' -or $f5.KeepOpen -or $f6.WindowMode -ne 'NewConsole' -or !$f6.KeepOpen -or
            $base.WindowMode -ne 'Hidden' -or $base.TaskId -cne $f5.TaskId -or $base.TaskId -cne $f6.TaskId -or
            $f5.Data.Environment['PUSHPIN_TEST_FREEZE'] -cne 'alpha') {
            throw 'Trial variant mismatch.'
        }

        $new = Get-PushpinTrialImage $draft Refresh $source
        if ((Read-PushpinPackage $new.Path).Data.Environment['PUSHPIN_TEST_FREEZE'] -cne 'beta' -or
            [IO.File]::Exists($original.Path)) {
            throw 'Refresh did not replace snapshot.'
        }

        $candidate = Get-PushpinTrialImage $draft Preview $source
        $final = Complete-PushpinDraft $draft $source
        if ($candidate.Hash -cne (Get-PushpinFileDigest $dest) -or [IO.File]::Exists($candidate.Path)) {
            throw 'F9 repackaged the trial.'
        }
    } finally {
        Clear-PushpinDraftImages $draft
    }

    $draft = New-PushpinDraftSession $ctx $dest $true
    try {
        $first = Get-PushpinTrialImage $draft Preview "'abc'"
        $second = Get-PushpinTrialImage $draft Preview "'ABC'"
        if ([IO.File]::Exists($first.Path) -or $first.Hash -ceq $second.Hash) {
            throw 'Case-sensitive edit missed.'
        }

        $ctx.Engine = 'missing'
        try {
            $null = Get-PushpinTrialImage $draft Refresh "'ABC'"
            throw 'Invalid engine accepted.'
        } catch {
            if ($_.Exception.Message -notmatch 'Engine must') {
                throw
            }
        }

        $ctx.Engine = $null
        if ($draft.Package -or $draft.Source -or $draft.Images.Count) {
            throw 'Failed refresh retained stale content.'
        }

        $null = Get-PushpinTrialImage $draft Preview "'saved'"
        $expected = (Get-PushpinTrialImage $draft Preview "'saved'").Hash
        $null = Complete-PushpinDraft $draft "'saved'"
        if ($expected -cne (Get-PushpinFileDigest $dest)) {
            throw 'Replace changed bytes.'
        }
    } finally {
        Clear-PushpinDraftImages $draft
    }

    $draft = New-PushpinDraftSession $ctx $dest $true
    try {
        $null = Get-PushpinTrialImage $draft Preview "'new'"
        [IO.File]::WriteAllText($dest, 'unrelated data')
        try {
            $null = Complete-PushpinDraft $draft "'new'"
            throw 'Concurrent update lost.'
        } catch {
            if ($_.Exception.Message -notmatch 'destination changed') {
                throw
            }
        }

        if ([IO.File]::ReadAllText($dest) -cne 'unrelated data') {
            throw 'Destination corrupted.'
        }

        [IO.File]::Delete($dest)
    } finally {
        Clear-PushpinDraftImages $draft
    }

    if ([IO.Directory]::GetFiles($env:TEMP, '.pushpin-trial-*').Length) {
        throw 'Trial residue.'
    }

    'PASS policies, reuse, forced refresh, invalidation, byte-for-byte promotion and destination conflict'
    & {
        function Get-PushpinTemplateIndex {
            @{}
        }

        $pins = Import-PowerShellDataFile -LiteralPath "$script:PushpinRoot\Private\Core\Runtime.lock.psd1"
        $sample = @{
            Data      = @{Administrator = $false }

            RuntimeId = $pins['Detached-User.bin']
        }

        $null = Confirm-PushpinPackage $sample

        foreach ($id in $pins['Legacy-Admin.bin'], ('0' * 64)) {
            $sample.RuntimeId = $id
            try {
                $null = Confirm-PushpinPackage $sample
                throw 'Foreign launcher identity accepted.'
            } catch {
                if ($_.Exception.Message -notlike 'Unknown Pushpin runtime*') {
                    throw
                }
            }
        }

        'PASS runtime pins with a different build index, admin mismatch and unknown template rejection'
    }
}
