param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root
$null = [Reflection.Assembly]::LoadFrom("$Root\模块\PwshPushpin\Private\Launcher\Pushpin.Runtime.dll")

foreach ($engine in 'pwsh', 'powershell') {
    foreach ($kind in 'Command', 'Result') {
        $env:LOSS_FILE = "$Root\$engine-$kind"
        $task = New-Starter -Prewarm {
            [IO.File]::AppendAllText("$env:LOSS_FILE.begin", "$PID,")
            $timer = [Diagnostics.Stopwatch]::StartNew()
            while (![IO.File]::Exists("$env:LOSS_FILE.allow") -and $timer.ElapsedMilliseconds -lt 20000) {
                [Threading.Thread]::Sleep(10)
            }

            [IO.File]::AppendAllText("$env:LOSS_FILE.end", "$PID,")
            exit 37
        } -Engine $engine -OutputMode $kind -Snapshot Light -OutputFile ".\$engine-$kind.exe"

        $probe = $worker = $standby = $null
        try {
            Start-DesktopPool $engine
            $initial = Get-DesktopStatus $engine
            $worker = [Diagnostics.Process]::GetProcessById([int]$initial.Worker)
            $null = $worker.Handle
            $probe = Start-WarmProbe $task.FullName
            $timer = [Diagnostics.Stopwatch]::StartNew()
            while (![IO.File]::Exists("$env:LOSS_FILE.begin") -and $timer.ElapsedMilliseconds -lt 10000) {
                [Threading.Thread]::Sleep(15)
            }

            $after = Wait-DesktopReady $engine -AllowBusy
            Assert-Warm ($after.Active -eq '1' -and $after.LastWorker -eq $worker.Id -and
                $after.Client -eq $probe.Process.Id -and [IO.File]::ReadAllText("$env:LOSS_FILE.begin") -ceq "$($worker.Id),") 'active task at commit'
            $standby = [Diagnostics.Process]::GetProcessById([int]$after.Worker)
            $null = $standby.Handle
            $lease = @(Get-ChildItem -LiteralPath $env:TEMP -Directory -Filter 'PwshPushpin-*' |
                Where-Object { [IO.File]::Exists("$($_.FullName)\Waiting.dat") })
            Assert-Warm ($lease.Count -eq 2) 'one committed worker and one idle replacement'

            $owner = $script:controller
            $details = Get-CimInstance Win32_Process -Filter "ProcessId=$($owner.Id)" -Property ProcessId, CommandLine
            Assert-Warm ($owner.MainModule.FileName -eq $script:ctl -and $details.CommandLine.Contains($Root) -and
                $details.CommandLine.Contains(" serve $engine ") -and $owner.Id -eq $initial.Controller) 'only the isolated controller can be interrupted'
            $originalController = $owner.Id
            $owner.Kill()
            Assert-Warm ($owner.WaitForExit(5000)) 'controller exited'
            [IO.File]::WriteAllText("$env:LOSS_FILE.allow", 'go')

            $reply = Receive-WarmProbe $probe 10000
            $probe = $null
            if ($kind -eq 'Result') {
                $receipt = ConvertFrom-WarmXml $reply.Out
                Assert-Warm (!$receipt.Complete -and $null -eq $receipt.ExitCode -and $receipt.LauncherExitCode -eq 1) 'receipt acknowledges a lost result'
                $message = $receipt.ReportError
            } else {
                $message = $reply.Error
            }

            Assert-Warm ($reply.Code -eq 1 -and $message.Contains('after commit') -and $message.Contains('not retried')) 'launcher reports uncertain completion'
            Assert-Warm ($worker.WaitForExit(10000) -and $standby.WaitForExit(5000) -and $standby.ExitCode -eq 125) 'idle and assigned workers settled'
            $begin = [IO.File]::ReadAllText("$env:LOSS_FILE.begin")
            $end = [IO.File]::ReadAllText("$env:LOSS_FILE.end")
            Assert-Warm ($begin -ceq "$($worker.Id)," -and $begin -ceq $end) 'non-idempotent task executed once'
            Stop-DesktopPool
            Start-DesktopPool $engine
            foreach ($ticket in $lease) {
                Assert-Warm (![IO.Directory]::Exists($ticket.FullName)) 'manager restart recovers both reservations'
            }

            [pscustomobject]@{
                Engine = $engine; Mode = $kind; Controller = $originalController; Worker = $worker.Id; Launcher = $after.Client
                WorkerExit = $worker.ExitCode; LauncherExit = $reply.Code; SpareExit = $standby.ExitCode
                Starts = 1; Ends = 1; Uncertain = $true
            } | Export-Csv "$Root\desktop-loss.csv" -NoTypeInformation -Append
        } finally {
            [IO.File]::WriteAllText("$env:LOSS_FILE.allow", 'go')
            if ($probe) {
                $null = Receive-WarmProbe $probe
            }

            if ($worker) {
                $worker.Dispose()
            }

            if ($standby) {
                $standby.Dispose()
            }

            Stop-DesktopPool
        }
    }
}

"PASS interrupted desktop controller after commit $script:checks"
