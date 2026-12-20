param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\CleanStartupProbe.cs") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot\TerminalPlan.cs"))
$cli = '-NoProfile -NoLogo -File "' + $PSScriptRoot + '\ConsoleShell.ps1" "' + $Root + '"'
$plan = [TerminalPlan]::new([string[]]@('ConsoleInput', 'FIRST_OK', 'ConsoleInput', 'SECOND_OK'), [string[]]@("alpha`r", '', "beta`r", ''), 9000)
$res = $plan.Start("$PSHOME\pwsh.exe", $cli, $PWD.Path, $false)
[IO.File]::WriteAllText("$Root\console.vt", $res.Output)
if ($res.Output -notmatch 'replied alpha' -or $res.Output -notmatch 'replied beta') {
    throw 'Console replies were lost.'
}

if ($plan.Failure -or $res.Error) {
    throw "$($plan.Failure) $($res.Error)"
}

'Current interactive host passed via module and EXE.'
