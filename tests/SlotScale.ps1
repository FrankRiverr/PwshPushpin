param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\SlotCommon.ps1" $Root

$files = @{}
foreach ($engine in 'pwsh', 'powershell') {
    $env:POOL_MARK = "frozen-$engine"
    $files[$engine] = New-Starter -Prewarm {
        "$PID/$env:POOL_MARK"
        $env:POOL_MARK = 'inside'
        exit 37
    } -Engine $engine -Snapshot Light -OutputMode Result -OutputFile ".\$engine.exe"
}

$env:POOL_MARK = 'caller'
foreach ($size in 2, 3) {
    try {
        Start-SlotPool "$size"
        Save-SlotProcesses 'Initial' "$size"
        $expected = @{}
        foreach ($row in $script:full) {
            $expected[$row.Engine] = $row
        }

        foreach ($round in 1..6) {
            foreach ($engine in 'pwsh', 'powershell') {
                $other = if ($engine -eq 'pwsh') { 'powershell' } else { 'pwsh' }
                $before = $expected[$engine]
                $initial = @(Get-SlotIds $before)
                $timer = [Diagnostics.Stopwatch]::StartNew()
                $reply = Invoke-WarmProbe $files[$engine].FullName
                $after = Wait-SlotCapacity $engine
                $timer.Stop()
                $result = ConvertFrom-WarmXml $reply.Out
                $next = @(Get-SlotIds $after)
                $peer = Get-DesktopStatus $other
                Assert-Warm ($reply.Code -eq 37 -and !$reply.Error -and $result.Complete -and
                    $result.ProcessId -eq $initial[0] -and $result.Output[0] -ceq "$($initial[0])/frozen-$engine" -and
                    $result.EnvironmentChanges.Where({$_.Name -eq 'POOL_MARK'}).After -eq 'inside' -and
                    $env:POOL_MARK -eq 'caller') 'saved task state and observed PID'
                Assert-Warm ($peer.ReadyPids -eq $expected[$other].ReadyPids -and
                    $after.LastWorker -eq $initial[0] -and $after.Hits -eq $round -and $after.Starts -eq ($size + $round) -and
                    $after.Lost -eq '0' -and $after.Failures -eq '0') 'one replacement and untouched peer engine'
                Assert-Warm ($next.Count -eq $size -and $initial.Count -eq $size -and $next[-1] -notin $initial -and
                    ($initial[1..($size - 1)] -join ',') -ceq ($next[0..($size - 2)] -join ',')) 'FIFO and exact capacity'
                $expected[$engine] = $after
                [pscustomobject]@{
                    Size = $size; Engine = $engine; Round = $round; Controller = $after.Controller
                    Before = $before.ReadyPids; Worker = $result.ProcessId; After = $after.ReadyPids
                    Hits = $after.Hits; Starts = $after.Starts; Code = $result.ExitCode
                    ReadyMs = $script:readyMs; InitMs = $script:initMs; CompleteMs = $reply.Ms
                    FullAgainMs = [math]::Round($timer.Elapsed.TotalMilliseconds, 1)
                } | Export-Csv "$Root\slot-scale.csv" -Append -NoTypeInformation
            }
        }

        Save-SlotProcesses 'After12' "$size"
    } finally {
        Stop-DesktopPool
    }

    Assert-Warm (![IO.Directory]::GetDirectories($env:TEMP, 'PwshPushpin-*').Length) 'all leases released'
}

"PASS variable slot capacity $script:checks"
