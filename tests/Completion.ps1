param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\CleanStartupProbe.cs") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot\TerminalPlan.cs"))
$cli = '-NoProfile -NoLogo -NoExit -File "' + $PSScriptRoot + '\CompletionShell.ps1" "' + $Root + '"'

foreach ($name in 'AAFirst.txt', 'BBSecond.txt') {
    [IO.File]::WriteAllText("$PWD\$name", '')
}

$null = [IO.Directory]::CreateDirectory("$PWD\many")
$null = [IO.Directory]::CreateDirectory("$PWD\pair")

foreach ($name in 'Alpha.txt', 'Beta.txt') {
    [IO.File]::WriteAllText("$PWD\pair\$name", '')
}

# Each name occupies a full column in this 160 x 40 terminal.
foreach ($n in 0..89) {
    $name = '{0:D2}-PageItem-{1}.txt' -f $n, ('x' * 70)
    [IO.File]::WriteAllText("$PWD\many\$name", '')
}

$apply = "`e[20~"
$wrapped = "Write-Output '" + ('中文' * 42) + "'; ls .\"
$waits = @()
$keys = @()
$expected = [ordered]@{}

function Add-CompletionCase($name, $inputText, $steps, [int]$prompts = 1) {
    $script:expected[$name] = @{
        Text    = $inputText
        Prompts = $prompts
    }

    $script:waits += 'Trial>'
    $script:keys += "Test-Completion $name`r"

    for ($i = 0; $i -lt $steps.Count; $i += 2) {
        $script:waits += $steps[$i]
        $script:keys += $steps[$i + 1]
    }

    $script:waits += "CHECK_$name"
    $script:keys += ''
}

Add-CompletionCase Basic 'ls .\' @('>>>', "ls`t`t", 'lsProbeAlpha', " .\`t`t", 'AAFirst.txt', "`t`t$apply")
Add-CompletionCase Middle 'ls .\ -Name' @(
    '>>>', ("ls -Name" + ("`e[D" * 6) + "`t`t"), 'lsProbeAlpha', " .\$apply")
Add-CompletionCase Query 'ls .\' @(
    '>>>', "ls .\`t`t", 'possibilities?', 'y', 'AAFirst.txt', $apply)
Add-CompletionCase Multiline "ls .\`nls .\AAFirst.txt" @(
    '>>>', "ls .\`t`t", 'BBSecond.txt', "`r", '>>>', "ls .\`t`t", 'BBSecond.txt', "AAF`t$apply") 2
Add-CompletionCase ShiftNewline "ls .\`nls .\AAFirst.txt" @(
    '>>>', "ls .\`t`t", 'BBSecond.txt', "`e[13;28;13;1;16;1_`e[13;28;13;0;16;1_",
    '...', "ls .\`t`t", 'BBSecond.txt', "AAF`t$apply")
Add-CompletionCase Cancel $null @('>>>', "ls`t`t", 'lsProbeAlpha', "`e[21~")
Add-CompletionCase Escape 'ls' @('>>>', "ls`t", 'lsProbeAlpha', "`e", '', $apply)
Add-CompletionCase Wrapped $wrapped @('>>>', "$wrapped`t`t", 'BBSecond.txt', $apply)
Add-CompletionCase Pages 'ls .\many\' @(
    '>>>', "ls .\many\`t`t", '[1/3]', "`t", '[2/3]', "`e[6~", '[3/3]', "`e[5~", '[2/3]', $apply)
Add-CompletionCase Cycle 'ls .\pair\Beta.txt' @('>>>', "ls .\pair\`t`t$apply")
Add-CompletionCase Select 'ls .\pair\Alpha.txt' @('>>>', "ls .\pair\`t", 'Beta.txt', $apply)
$plan = [TerminalPlan]::new($waits, $keys, 20000)
$res = $plan.Start("$PSHOME\pwsh.exe", $cli, $PWD.Path, $false)
[IO.File]::WriteAllText("$Root\completion.vt", $res.Output)
if ($plan.Failure -or $res.Error) {
    throw "$($plan.Failure) $($res.Error)"
}

$items = [regex]::Matches($res.Output, '\d\d-PageItem-') | ForEach-Object { $_.Value } | Sort-Object -Unique
if ($items.Count -ne 90) {
    throw "Only $($items.Count) of 90 file names were observed across the preview pages."
}

foreach ($name in $expected.Keys) {
    $checks = ConvertFrom-Json -AsHashtable -InputObject ([IO.File]::ReadAllText("$Root\completion-$name.json"))
    if ($checks.Input -cne $expected[$name].Text -or $checks.Prompts -ne $expected[$name].Prompts -or !$checks.CandidatesCleared -or !$checks.ParentTab) {
        throw "$name failed. $($checks|ConvertTo-Json -Compress)"
    }

    "$name passed. Prompts $($checks.Prompts), candidates cleared, draft and parent binding correct."
}
