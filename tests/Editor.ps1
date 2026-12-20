param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"

Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\CleanStartupProbe.cs") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot\TerminalPlan.cs"))
$cli = '-NoProfile -NoLogo -NoExit -File "' + $PSScriptRoot + '\EditorShell.ps1" "' + $Root + '"'
$up = "`e[A"; $down = "`e[B"; $apply = "`e[20~"; $discard = "`e[21~"
$one = '$file=New-Starter -OutputFile .\applied.exe'
$two = '$second=New-Starter -OutputFile .\second.exe -DraftHistory:$false'
$three = 'New-Starter -OutputFile .\cancelled.exe'
$waits = @('Trial>', 'Trial>', '>>>', 'PREVIOUS', '>>>', 'Trial>', '>>>', '>>>', 'Trial>', '>>>', 'Trial>', 'CHECK_COMPLETED')
$keys = @("Write-Output PREVIOUS`r", "$one`r", $up, "`r", "Write-Output ONLY_INSIDE$apply",
    "$two`r", ($up + "Write-Output IN_SECOND`r"), ($up + "_EDITED" + $down + "Write-Output LAST$apply"),
    "$three`r", ("Write-Output ABANDON" + $discard + "Test-Trial`r"), '', '')
$plan = [TerminalPlan]::new($waits, $keys, 12000)
$res = $plan.Start("$PSHOME\pwsh.exe", $cli, $PWD.Path, $false)
[IO.File]::WriteAllText("$Root\editor.vt", $res.Output)
if ($plan.Failure -or $res.Error) {
    throw "$($plan.Failure) $($res.Error)"
}

$checks = ConvertFrom-Json -AsHashtable -InputObject ([IO.File]::ReadAllText("$Root\editor.json"))
if ($checks.Values -contains $false -or [IO.File]::ReadAllText("$Root\history.txt") -match 'ONLY_INSIDE|IN_SECOND|ABANDON') {
    throw "Draft isolation failed. $($checks|ConvertTo-Json -Compress)"
}

"Editor passed with PSReadLine $($checks.EditorVersion). $($checks.Count-1) checks plus history on disk."
