param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

$env:RUN_LOG = "$Root\calls.txt"
$body = {
    [IO.File]::AppendAllText($env:RUN_LOG, "$PID,")
    [Environment]::ProcessorCount
    $env:CAPTURE
    exit 37
}
$env:CAPTURE = 'normal'
$normal = New-Starter -Prewarm $body -OutputMode Result -OutputFile .\normal.exe
$env:CAPTURE = 'special'
$env:DOTNET_PROCESSOR_COUNT = if ([Environment]::ProcessorCount -eq 3) { '2' } else { '3' }
$want = [int]$env:DOTNET_PROCESSOR_COUNT
$guarded = New-Starter -Prewarm $body -OutputMode Result -OutputFile .\fixed.exe
$env:DOTNET_PROCESSOR_COUNT = $null
$env:CAPTURE = 'caller'
$object = New-Starter -Prewarm { 'object' } -OutputMode Object -OutputFile .\object.exe
$disabled = New-Starter -Prewarm { $PID } -Engine powershell -OutputMode Result -OutputFile .\disabled.exe
$diagnosticName = 'DOTNET_PUSHPIN,Failed,TEST'
try {
    [Environment]::SetEnvironmentVariable($diagnosticName, 'diagnostic')
    $punctuation = New-Starter -Prewarm { 'fallback' } -OutputMode Result -OutputFile .\punctuation.exe
} finally {
    [Environment]::SetEnvironmentVariable($diagnosticName, [NullString]::Value)
}

Assert-Warm ($null -eq [Environment]::GetEnvironmentVariable($diagnosticName)) 'diagnostic key removed before pool startup'

$history = @()
try {
    Start-DesktopPool pwsh
    $first = Get-DesktopStatus pwsh
    $out = ConvertFrom-WarmXml (Invoke-WarmProbe $guarded.FullName).Out
    $history += $out.ProcessId
    Assert-Warm ($out.Complete -and $out.ExitCode -eq 37 -and $out.Output[0] -eq $want -and $out.Output[1] -ceq 'special' -and
        $out.ProcessId -ne $first.Worker) 'fixed startup mismatch uses a normal launch'
    $status = Get-DesktopStatus pwsh
    Assert-Warm ($status.Miss -eq 'Startup:DOTNET_PROCESSOR_COUNT' -and $status.Worker -eq $first.Worker) "fixed startup guard (miss=$($status.Miss), worker=$($status.Worker), expected=$($first.Worker))"
    $fallback = ConvertFrom-WarmXml (Invoke-WarmProbe $punctuation.FullName).Out
    $row = Get-DesktopStatus pwsh
    Assert-Warm ($fallback.Complete -and $fallback.Output[0] -eq 'fallback' -and
        $row.Miss -ceq 'Startup:DOTNET_PUSHPIN_Failed_TEST' -and $row.Worker -eq $first.Worker -and
        $row.State -ceq 'Ready' -and $row.Group -eq '1' -and $row.Purpose -ceq 'Task') "one field per diagnostic (miss=$($row.Miss), state=$($row.State), group=$($row.Group))"
    $repeated = & $script:ctl start pwsh 120 $script:coreExe
    Assert-Warm (!$LASTEXITCODE -and ($repeated | ConvertFrom-Csv).Worker -eq $first.Worker) 'same configuration after a rejection'

    $o = Invoke-WarmProbe $object.FullName
    $d = ConvertFrom-WarmXml (Invoke-WarmProbe $disabled.FullName).Out
    $null = Invoke-Starter $normal.FullName -WhatIf
    $unchanged = Get-DesktopStatus pwsh
    Assert-Warm ($o.Code -eq 0 -and $o.Out.Contains('object') -and $d.Complete -and $d.ProcessId -ne $first.Worker -and
        $unchanged.Hits -eq '0' -and $unchanged.Worker -eq $first.Worker) 'disabled engine, object output and WhatIf do not consume the spare'
    $matched = ConvertFrom-WarmXml (Invoke-WarmProbe $normal.FullName).Out
    $history += $matched.ProcessId
    $second = Assert-DesktopHit $first $matched.ProcessId 37 'Result'
    $dirs = [IO.Directory]::GetDirectories("$Root\temp", 'PwshPushpin-*')
    Assert-Warm ($dirs.Count -eq 1 -and [IO.File]::Exists("$($dirs[0])\Waiting.dat")) 'one idle test directory'
    [IO.File]::WriteAllText("$($dirs[0])\Run.ps1", '# exclusive staging conflict')
    $cold = ConvertFrom-WarmXml (Invoke-WarmProbe $normal.FullName).Out
    $history += $cold.ProcessId
    $third = Wait-DesktopReady pwsh
    Assert-Warm ($cold.ProcessId -ne $second.Worker -and $cold.Complete -and $cold.ExitCode -eq 37 -and
        $third.Worker -ne $second.Worker -and $third.Miss -eq 'Stage' -and $third.Hits -eq $second.Hits) 'staging failure falls back once'

    Assert-Warm ($third.FailureStep -eq 'Materialize' -and $third.FailureReason -match '^IOException/[0-9A-F]{8}$' -and
        [long]$third.FailureStepUs -gt 0 -and [long]$third.FailureTotalUs -ge [long]$third.FailureStepUs) 'safe dispatch diagnostics'

    $worker = [Diagnostics.Process]::GetProcessById([int]$third.Worker)
    try {
        $probe = Get-CimInstance Win32_Process -Filter "ProcessId=$($worker.Id)" -Property ProcessId, ParentProcessId, CommandLine
        Assert-Warm ($probe.ParentProcessId -eq $script:controller.Id -and $worker.ProcessName -eq 'pwsh' -and
            $probe.CommandLine.Contains("$Root\temp\PwshPushpin-") -and $probe.CommandLine.Contains('\Wait.ps1')) 'own idle worker only'
        $worker.Kill()
        Assert-Warm ($worker.WaitForExit(5000)) 'test worker exit'
    } finally {
        $worker.Dispose()
    }

    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $next = Wait-DesktopReady pwsh
    } while ($next.Worker -eq $third.Worker -and $clock.ElapsedMilliseconds -lt 12000)
    Assert-Warm ($next.Worker -ne $third.Worker -and [int]$next.Starts -eq (1 + [int]$third.Starts)) 'dead spare replaced once'
    $restored = Invoke-Starter $normal.FullName -StandardInput ''
    $history += $restored.ProcessId
    $null = Assert-DesktopHit $next $restored.ProcessId 37 'Invoke'
    Assert-Warm ([IO.File]::ReadAllText($env:RUN_LOG) -ceq (($history -join ',') + ',') -and $env:CAPTURE -eq 'caller') 'exact side effects'
} finally {
    Stop-DesktopPool
}

"PASS desktop faults $script:checks"
