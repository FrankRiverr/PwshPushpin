param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
# The synthetic child ends normally at the OS level before it can report.
# A launcher must not interpret this as a successful task.
$caller = $PID
$fixture = New-Starter {
    if ($PID -eq $caller) {
        throw 'Expected a separate task process.'
    }

    [Environment]::Exit(0)
} -OutputMode Result -OutputFile .\unfinished.exe

foreach ($mode in 'direct', 'module') {
    $r = if ($mode -eq 'direct') {
        & $fixture.FullName
    } else {
        Invoke-Starter $fixture.FullName
    }

    if ($LASTEXITCODE -ne 1 -or $r.LauncherExitCode -ne 1 -or $null -ne $r.ExitCode -or
        $r.Complete -or $r.Succeeded -or $r.ReportError -notlike '*Missing task report*') {
        throw "Missing receipt was mishandled in $mode."
    }

    "$mode confirmed missing report with task code null and launcher code 1."
}

if (Get-ChildItem -LiteralPath $env:TEMP -Filter 'PwshPushpin-*') {
    throw 'A temporary task directory remains.'
}

exit 0
