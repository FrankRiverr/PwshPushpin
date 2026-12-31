param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

function Wait-DesktopMarker {
    param([string]$Path, [int]$Timeout = 12000)

    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (![IO.File]::Exists($Path) -and $timer.ElapsedMilliseconds -lt $Timeout) {
        [Threading.Thread]::Sleep(15)
    }

    Assert-Warm ([IO.File]::Exists($Path)) "missing marker $Path"
}

foreach ($engine in 'pwsh', 'powershell') {
    $env:PIN_BASE = "$Root\$engine"
    $slow = New-Starter -Prewarm {
        [IO.File]::AppendAllText("$env:PIN_BASE.begin", "$PID,")
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while (![IO.File]::Exists("$env:PIN_BASE.release") -and $timer.ElapsedMilliseconds -lt 30000) {
            [Threading.Thread]::Sleep(20)
        }

        [IO.File]::AppendAllText("$env:PIN_BASE.end", "$PID,")
        "slow/$PID"
        exit 21
    } -Engine $engine -OutputMode Result -OutputFile ".\$engine-slow.exe"

    $quick = New-Starter -Prewarm { "quick/$PID"; exit 22 } -Engine $engine -OutputMode Result -OutputFile ".\$engine-quick.exe"
    $abandon = New-Starter -Prewarm {
        [IO.File]::AppendAllText("$env:PIN_BASE.started", "$PID,")
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while (![IO.File]::Exists("$env:PIN_BASE.proceed") -and $timer.ElapsedMilliseconds -lt 30000) {
            [Threading.Thread]::Sleep(20)
        }

        $bytes = [byte[]]::new(524288)
        [Console]::OpenStandardOutput().Write($bytes, 0, $bytes.Length)
        [Console]::OpenStandardError().Write($bytes, 0, $bytes.Length)
        [IO.File]::AppendAllText("$env:PIN_BASE.done", "$PID,")
        exit 23
    } -Engine $engine -OutputFile ".\$engine-monitor.exe"

    $probe = $null
    $active = $null
    try {
        Start-DesktopPool $engine
        $initial = Get-DesktopStatus $engine
        $probe = Start-WarmProbe $abandon.FullName
        Wait-DesktopMarker "$env:PIN_BASE.started"
        $next = Wait-DesktopReady $engine -AllowBusy
        Assert-Warm ($next.Active -eq '1' -and $next.Client -eq $probe.Process.Id -and
            $next.LastWorker -eq $initial.Worker -and $probe.Process.MainModule.FileName -eq $abandon.FullName) 'own committed client only'
        $probe.Process.Kill()
        $null = $probe.Process.WaitForExit(4000)
        [IO.File]::WriteAllText("$env:PIN_BASE.proceed", 'ok')
        $null = Receive-WarmProbe $probe
        $probe = $null
        Wait-DesktopMarker "$env:PIN_BASE.done"
        $clean = Wait-DesktopReady $engine
        Assert-Warm ($clean.Worker -eq $next.Worker -and $clean.Hits -eq '1' -and
            [IO.File]::ReadAllText("$env:PIN_BASE.started") -ceq "$($initial.Worker)," -and
            [IO.File]::ReadAllText("$env:PIN_BASE.done") -ceq "$($initial.Worker),") 'observer loss cannot repeat a committed task'

        $active = Start-WarmProbe $slow.FullName
        Wait-DesktopMarker "$env:PIN_BASE.begin"
        $spare = Wait-DesktopReady $engine -AllowBusy
        Assert-Warm ($spare.Active -eq '1' -and $spare.Worker -ne $clean.Worker -and !$active.Process.HasExited) 'refill while busy'
        $r = ConvertFrom-WarmXml (Invoke-WarmProbe $quick.FullName).Out
        $latest = Wait-DesktopReady $engine -AllowBusy
        Assert-Warm ($r.ProcessId -eq $spare.Worker -and $r.Output[0] -ceq "quick/$($spare.Worker)" -and
            $latest.Active -eq '1' -and $latest.Hits -eq '3' -and $latest.Starts -eq '4') 'out-of-order completion'
        $idle = [Diagnostics.Process]::GetProcessById([int]$latest.Worker)
        try {
            Stop-DesktopPool -NoWait
            Assert-Warm ($idle.WaitForExit(5000) -and !$script:controller.HasExited -and !$active.Process.HasExited) 'stop only cancels the standby'
        } finally {
            $idle.Dispose()
        }

        $ordinary = ConvertFrom-WarmXml (Invoke-WarmProbe $quick.FullName).Out
        Assert-Warm ($ordinary.Complete -and $ordinary.ExitCode -eq 22 -and $ordinary.ProcessId -ne $latest.Worker) 'after stop, a new job launches normally'
        [IO.File]::WriteAllText("$env:PIN_BASE.release", 'ok')
        $out = Receive-WarmProbe $active
        $active = $null
        $delayed = ConvertFrom-WarmXml $out.Out
        Assert-Warm ($out.Code -eq 21 -and $delayed.ExitCode -eq 21 -and $delayed.ProcessId -eq $clean.Worker -and
            $delayed.Output[0] -ceq "slow/$($clean.Worker)" -and $script:controller.WaitForExit(7000)) 'drained call retained the correct receipt'
        Assert-Warm ([IO.File]::ReadAllText("$env:PIN_BASE.begin") -ceq "$($clean.Worker)," -and
            [IO.File]::ReadAllText("$env:PIN_BASE.end") -ceq "$($clean.Worker),") 'one slow task effect'
    } finally {
        [IO.File]::WriteAllText("$env:PIN_BASE.release", 'ok')
        [IO.File]::WriteAllText("$env:PIN_BASE.proceed", 'ok')
        if ($probe) {
            $null = Receive-WarmProbe $probe
        }

        if ($active) {
            $null = Receive-WarmProbe $active
        }

        Stop-DesktopPool
    }
}

Assert-Warm (![IO.Directory]::GetDirectories($env:TEMP, 'PwshPushpin-*').Length) 'no temporary sessions remain'
"PASS post-commit observer loss and graceful drain $script:checks"
