param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$env:PUSHPIN_TEST_VALUE = 'frozen'
$label = '中文'
$command = {
    [pscustomobject]@{
        Message   = $label
        Captured  = $env:PUSHPIN_TEST_VALUE
        Location  = $PWD.Path
        Arguments = $args.Count
    }

    $env:PUSHPIN_TEST_VALUE = 'changed'
    cmd.exe /d /c 'exit 37'
    'done'
}

$created = New-Starter $command -OutputMode Result
if ($created.Name -cne 'pushpin.exe' -or (Get-Module PwshPushpin).Guid -ne '2302cb3d-355d-4e4f-b188-1358d5f8d851') {
    throw 'Unexpected default task name or module identity.'
}

$copy = Copy-Item -LiteralPath $created.FullName -Destination "$Root\移动后\独立 sample.exe" -PassThru
if ((Get-Starter $copy -Command) -cne $command.ToString()) {
    throw 'Stored command differs.'
}

$env:PUSHPIN_TEST_VALUE = 'outer'
$env:PSModulePath = "$PSHOME\Modules"
$label = 'other'
$original = $PWD.Path
Set-Location -LiteralPath "$Root\移动后"
if (@(Get-ChildItem -Force).Count -ne 1) {
    throw 'The target directory should contain only one EXE.'
}

$r = & $copy.FullName 'ignored' 'any'
$code = $LASTEXITCODE
"Direct launcher=$code reported=$($r.ExitCode) complete=$($r.Complete) message=$($r.ReportError)"
if ($code -ne 37 -or !$r.Complete -or $r.ExitCode -ne 37 -or $r.Output[0].Message -cne '中文' -or
    $r.Output[0].Captured -ne 'frozen' -or $r.Output[0].Location -ne $original -or $r.Output[0].Arguments -ne 0 -or
    $r.EnvironmentChanges[0].After -ne 'changed' -or $env:PUSHPIN_TEST_VALUE -ne 'outer') {
    $r | Select-Object -Property ExitCode, ReportError, Output, Errors, StandardError | Format-List
    throw 'Single-file smoke test failed.'
}

"One EXE confirmed, frozen environment and native exit are intact."
if (Get-ChildItem -LiteralPath $env:TEMP -Filter 'PwshPushpin-*') {
    throw 'A temporary task directory remains.'
}

exit 0
