# Optional, interactive desktop test. Only the synthetic debug console is opened.
param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"

Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\CleanStartupProbe.cs") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot\TerminalPlan.cs"))
$cli = '-NoLogo -NoProfile -NoExit -File "' + $PSScriptRoot + '\TrialsShell.ps1" "' + $Root + '"'
# The debug prompt checks that F9 worked in the original terminal while the
# debug session was still alive. It always closes its own process afterwards.
$proofScript = @'
$end=[datetime]::UtcNow.AddSeconds(15)
while (![IO.File]::Exists("$PWD\Debug.exe") -and [datetime]::UtcNow -lt $end) {Start-Sleep -Milliseconds 100}
$receipt=@{Status=(sti).ExitCode; Saved=[IO.File]::Exists("$PWD\Debug.exe"); Value=$trialValue; Task=(sti).TaskId; Source=(sti command)}
[IO.File]::WriteAllText("$PWD\proof.json",($receipt|ConvertTo-Json))
'@
[IO.File]::WriteAllText("$PWD\Proof.ps1", $proofScript, [Text.UTF8Encoding]::new($true))
$line = '$trialValue=164; function global:prompt { try { .\Proof.ps1 } finally { [Environment]::Exit(0) } }; exit 41'
$f6 = "`e[117;64;0;1;0;1_`e[117;64;0;0;0;1_"
$plan = [TerminalPlan]::new(@('Trial>', '>>>', '41', 'Exit 41', 'CHECK_Debug'), @("Test-Trial Debug`r", $line, $f6, "`e[20~", ''), 30000)
$res = $plan.Start("$PSHOME\pwsh.exe", $cli, $PWD.Path, $false)
[IO.File]::WriteAllText("$Root\trials.vt", $res.Output)
if ($plan.Failure -or $res.Error) {
    throw "$($plan.Failure) $($res.Error)"
}

$timeout = [datetime]::UtcNow.AddSeconds(16)

while (![IO.File]::Exists("$PWD\proof.json") -and [datetime]::UtcNow -lt $timeout) {
    Start-Sleep -Milliseconds 100
}

$proof = Get-Content -LiteralPath "$PWD\proof.json" -Raw | ConvertFrom-Json
$saved = Get-Content -LiteralPath "$Root\Debug.json" -Raw | ConvertFrom-Json
$actual = Get-Starter "$PWD\Debug.exe"
$loaded = Get-Module PwshPushpin
if ($loaded.ModuleBase -ne "$Root\模块\PwshPushpin") {
    throw 'Debug verification used a different module.'
}

if ($saved.Mode -ne 'Auto' -or $saved.Leaks -or !$proof.Saved -or $proof.Status -ne 41 -or $proof.Value -ne 164 -or
    $actual.TaskId -cne $proof.Task -or $saved.Input -cne $proof.Source -or $proof.Source -cne $line) {
    throw 'Debug transfer or restoration failed.'
}

'PASS F6 task returned 41, retained session saw F9, sti and TaskId agree, policy unchanged.'
