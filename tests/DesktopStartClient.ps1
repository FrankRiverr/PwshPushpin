param([string]$Root, [string]$Core, [switch]$Hold)

$ErrorActionPreference = 'Stop'
$ctl = "$Root\模块\PwshPushpin\Private\Launcher\Pushpin.Controller.exe"
$lines = & $ctl start both 90 $Core
if ($LASTEXITCODE) {
    throw "Startup failed $LASTEXITCODE."
}

[IO.File]::WriteAllLines("$Root\from-$PID.csv", [string[]]$lines)
if ($Hold) {
    [Console]::WriteLine('PS Shell>')
    [Console]::WriteLine("CLOSE_CREATOR-$PID")
    [Threading.Thread]::Sleep(10000)
    [IO.File]::WriteAllText("$Root\ended-$PID", 'normal')
}
