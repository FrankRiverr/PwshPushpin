param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\CleanStartupProbe.cs") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot\TerminalPlan.cs"))
$cli = '-NoLogo -NoProfile -NoExit -File "' + $PSScriptRoot + '\RevisionShell.ps1" "' + $Root + '"'
$bs = [string][char]127
$selectAll = [string][char]1
$undo = [string][char]26
$redo = [string][char]25
$homeKey = "`e[H"
$left = "`e[D"
$up = "`e[A"
$apply = "`e[20~"
$discard = "`e[21~"
[IO.File]::WriteAllText("$PWD\FIXED.txt", '')
# Win32 input mode sends VK_RETURN with SHIFT_PRESSED via this child ConPTY.
$shiftEnter = "`e[13;28;13;1;16;1_`e[13;28;13;0;16;1_"
$deleteKey = "`e[3~"
$down = "`e[B"
$waits = @('Trial>', 'KEYS_READY', 'KEYS_Enter_None_Enter_Shift')
$keys = @("Test-EnterKeys`r", "`r$shiftEnter", '')
$expected = [ordered]@{}

function Add-RevisionCase($name, $text, $steps, [string]$absent = 'STALE|Cannot apply\.|Not staged\.') {
    $script:expected[$name] = @{
        Text   = $text
        Absent = $absent
    }

    $script:waits += 'Trial>'
    $script:keys += "Test-Revision $name`r"

    for ($i = 0; $i -lt $steps.Count; $i += 2) {
        $script:waits += $steps[$i]
        $script:keys += $steps[$i + 1]
    }

    $script:waits += "CHECK_$name"
    $script:keys += ''
}

# Enter inserts at point, preserving the suffix, empty lines and final LF.
Add-RevisionCase MiddleEnter "Write-Output A`nZB" @('>>>', "Write-Output AB$left`r", '>>>', "Z$apply")
Add-RevisionCase MiddleShift "Write-Output A`nZB" @('>>>', "Write-Output AB$left$shiftEnter", '...', "Z$apply")
Add-RevisionCase BlankLines "`nWrite-Output KEEP`n`nWrite-Output END`n" @(
    '>>>', ("`rWrite-Output KEEP" + $shiftEnter + "`rWrite-Output END" + $shiftEnter + $apply))
Add-RevisionCase OneLF "A`nB" @('>>>', ("A`r$shiftEnter$bs" + "B$apply"))
Add-RevisionCase OneBackspace 'AB' @('>>>', "AB$left`r", '>>>', "$bs$apply")
Add-RevisionCase ShiftBackspace 'AB' @('>>>', "AB$left$shiftEnter", '...', "$bs$apply")
Add-RevisionCase ForwardDelete 'AB' @('>>>', "AB$left`r", '>>>', "$left$deleteKey$apply")
Add-RevisionCase Fix 'Write-Output FIXED' @('>>>', "Write-Output STALE`r", '>>>', (($bs * 6) + "FIXED$apply"))
Add-RevisionCase Drop 'Write-Output KEEP' @(
    '>>>', "Write-Output KEEP`r", '>>>', 'STALE', 'STALE', (($bs * 6) + $apply))
Add-RevisionCase Repeat 'Write-Output FIXED' @('>>>', "Write-Output STALE`rx`r", '>>>', (($bs * 8) + "FIXED$apply"))
Add-RevisionCase Join 'Write-Output A-B' @('>>>', "Write-Output A`r", '>>>', "B$left$bs-$apply")
Add-RevisionCase UndoJoin "Write-Output A`nB" @('>>>', "Write-Output A`r", '>>>', "B$left$bs$undo$apply")
Add-RevisionCase UndoLineFeed 'AB' @('>>>', "AB$left$shiftEnter", '...', "$undo$apply")
Add-RevisionCase UndoBeforeEnter 'A' @('>>>', "AB`r", '>>>', "$undo$undo$apply")
Add-RevisionCase Preserve "Write-Output FIXED`nWrite-Output KEEP" @(
    '>>>', "Write-Output STALE`r", '>>>', ("Write-Output KEEP$homeKey$left" + ($bs * 5) + "FIXED$apply"))
Add-RevisionCase Move "A1`nB2`nC3" @('>>>', ("A`rB`rC" + $up + $up + "1" + $down + "2" + $down + "3" + $apply))
Add-RevisionCase Block "if (1) {`n  Write-Output FIXED`n  }" @(
    '>>>', "if (1) {`r", '>>>', ("Write-Output FIXED" + $shiftEnter + "}" + $apply))
Add-RevisionCase Nested "if (1) {`n  if (2) {`n    42`n    }`n  43`n  }`n44" @(
    '>>>', ("if (1) {`rif (2) {" + $shiftEnter + "42`r}`r43`r}" + $shiftEnter + "44$apply"))
Add-RevisionCase Hashtable "@{`n  Value = 3`n  }`n42" @('>>>', "@{`rValue = 3`r}`r42$apply")
Add-RevisionCase StringBrace "Write-Output '{'`n42" @('>>>', "Write-Output '{'`r42$apply")
Add-RevisionCase CommentBrace "# {`n42" @('>>>', "# {`r42$apply")
Add-RevisionCase Balanced "if (1) {`n  1 | ? { `$_ }`n  42`n  }`n43" @(
    '>>>', "if (1) {`r1 | ? { `$_ }`r42`r}`r43$apply")
Add-RevisionCase IndentUndo 'if (1) {}' @('>>>', "if (1) {`r", '>>>', "$undo}$apply")
Add-RevisionCase BraceBackspace 'if (1) {}' @('>>>', "if (1) {$shiftEnter", '...', (($bs * 3) + "}$apply"))
Add-RevisionCase Literal "if (1) {`n  'A`nB'`n}" @('>>>', "if (1) {`r'A`rB'`r}$apply")
$wide = "Write-Output '" + ('中文' * 47) + "' "
Add-RevisionCase Wrapped ($wide + 'FIXED') @('>>>', ($wide + "STALE`r"), '>>>', (($bs * 6) + "FIXED$apply"))
Add-RevisionCase Scroll 'Write-Output FIXED' @('>>>', "Write-Output STALE`r", '>>>', (($bs * 6) + "FIXED$apply"))
Add-RevisionCase Borrowed "Write-Output ANCHOR`nWrite-Output FIXED" @(
    '>>>', $up, 'ANCHOR', "`rWrite-Output FIXED$apply")
Add-RevisionCase NoHistory 'Write-Output FIXED' @('>>>', ($up + "Write-Output FIXED$apply"))
Add-RevisionCase Selection 'Write-Output FIXED' @('>>>', "STALE`rSTALE", '>>>', ("$selectAll$bs" + "Write-Output FIXED$apply"))
Add-RevisionCase ReplaceWithLF "`nFIXED" @('>>>', 'STALE', 'STALE', ("$selectAll$shiftEnter" + "FIXED$apply"))
Add-RevisionCase Completion "Write-Output KEEP`nls .\FIXED.txt" @('>>>', "Write-Output KEEP`r", '>>>', "ls .\FIX`t$apply")
Add-RevisionCase Cancel $null @('>>>', "Write-Output STALE`r", '>>>', "STALE$discard")
Add-RevisionCase Empty 'Write-Output FIXED' @('>>>', ("`r$shiftEnter$apply$selectAll" + "Write-Output FIXED$apply"))
Add-RevisionCase Invalid 'Write-Output FIXED' @(
    '>>>', "Write-Output FIXED)`r", '>>>', "$bs$apply", 'Cannot apply.', "$bs$apply")
Add-RevisionCase Incomplete 'if (1) {}' @('>>>', "if (1) {$apply", 'Cannot apply.', "}$apply")
Add-RevisionCase Package "Write-Output KEEP`n`nWrite-Output FIXED`n" @(
    '>>>', "Write-Output KEEP`r", '>>>', ($shiftEnter + "Write-Output STALE`r"), 'STALE', (($bs * 6) + "FIXED`r$apply"))
Add-RevisionCase UndoShiftDelete "A`nB" @('>>>', ("A" + $shiftEnter + "B" + $left + $bs + $undo + $apply))
Add-RevisionCase RedoShift "A`nB" @('>>>', ("A" + $shiftEnter + $undo + $redo + "B" + $apply))
Add-RevisionCase InsertAbove "A`nB`nC" @('>>>', ("AB" + $shiftEnter + "C" + $left + $left + $left + "`r" + $apply))
Add-RevisionCase DeleteAbove "AB`nC" @('>>>', ("A`rB" + $shiftEnter + "C" + $left + $left + $left + $bs + $apply))
Add-RevisionCase UndoSelection "A`nB`nC" @('>>>', ("A" + $shiftEnter + "B`rC" + $selectAll + "`r" + $undo + $apply))
Add-RevisionCase SwitchBreak "A`nB" @('>>>', ("A" + $shiftEnter + $bs + "`rB" + $apply))
Add-RevisionCase Parsing "Write-Output 1 |`nForEach-Object { `$_ + 1 }`n'next'`n20 +`n22" @(
    '>>>', "Write-Output 1 |$shiftEnter", '...', "ForEach-Object { `$_ + 1 }`r", '>>>',
    ("'next'" + $shiftEnter + "20 +" + $shiftEnter + "22" + $apply))
# One-based positions of surviving Shift+Enter boundaries after editing.
$softLines = @{
    MiddleShift     = 1
    BlankLines      = 2, 4
    Block           = 2
    Nested          = 2, 6
    ReplaceWithLF   = 1
    Package         = 2
    UndoShiftDelete = 1
    RedoShift       = 1
    InsertAbove     = 2
    DeleteAbove     = 1
    UndoSelection   = 1
    Parsing         = 1, 3, 4
}

$plan = [TerminalPlan]::new($waits, $keys, 12000)
$res = $plan.Start("$PSHOME\pwsh.exe", $cli, $PWD.Path, $false)
[IO.File]::WriteAllText("$Root\revision.vt", $res.Output)
if ($plan.Failure -or $res.Error) {
    throw "$($plan.Failure) $($res.Error)"
}

foreach ($name in $expected.Keys) {
    $checks = ConvertFrom-Json -AsHashtable -InputObject ([IO.File]::ReadAllText("$Root\revision-$name.json"))
    $want = $expected[$name]
    $continuations = [regex]::Matches($checks.Screen, '\.\.\.').Count
    $lineFeeds = [regex]::Matches([string]$want.Text, "`n").Count
    $markers = '>>>' + ( -join $(for ($i = 1; $i -le $lineFeeds; ++$i) {
                if ($i -in $softLines[$name]) {
                    '...'
                } else {
                    '>>>'
                }
            }))
    $shown = [regex]::Matches($checks.Screen, '>>>|\.\.\.').Value -join ''
    if ($shown -cne $markers -or $checks.Screen -match 'Shift\+Enter|Enter /|New line' -or
        ($name -eq 'Parsing' -and ($checks.Execution -cne '2,next,42' -or $checks.Screen -notmatch 'Pushpin \| F5 Run   F6 Debug   F7 Preview   F9 Apply   F10 Discard')) -or
        $checks.Input -cne $want.Text -or
        $checks.Screen -match $want.Absent -or !$checks.HistoryIsolated) {
        throw "$name expected $markers got $shown. $($checks|ConvertTo-Json -Compress)"
    }

    "$name passed. LF $lineFeeds, continuation prompts $continuations."
}

if ([IO.File]::ReadAllText("$Root\history.txt") -match 'STALE|FIXED') {
    throw 'Draft leaked into the parent history file.'
}
