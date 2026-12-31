param([Parameter(Mandatory)][string]$Root, [int]$Trials = 12)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

function Save-DesktopFootprint {
    param([string]$Point)

    $rows = @(Get-DesktopStatus)
    $owned = [ordered]@{ Controller = $script:controller.Id }
    foreach ($row in $rows) {
        $owned[$row.Engine] = [int]$row.Worker
    }

    foreach ($name in $owned.Keys) {
        $process = [Diagnostics.Process]::GetProcessById($owned[$name])
        try {
            $process.Refresh()
            [pscustomobject]@{
                Round = $round; Point = $Point; Process = $name; Id = $process.Id
                PrivateMiB = [math]::Round($process.PrivateMemorySize64 / 1MB, 2)
                WorkingMiB = [math]::Round($process.WorkingSet64 / 1MB, 2)
                Handles = $process.HandleCount; CpuMs = [math]::Round($process.TotalProcessorTime.TotalMilliseconds, 1)
            } | Export-Csv "$Root\desktop-memory.csv" -NoTypeInformation -Append
        } finally {
            $process.Dispose()
        }
    }
}

$cases = foreach ($engine in 'pwsh', 'powershell') {
    foreach ($kind in 'Command', 'Result') {
        $file = New-Starter -Prewarm {
            $entered = [Diagnostics.Stopwatch]::GetTimestamp()
            "$PID/$entered"
            exit 37
        } -OutputMode $kind -Snapshot Light -Engine $engine -OutputFile ".\$engine-$kind.exe"
        $standard = Set-Starter $file.FullName -Prewarm:$false -OutputFile ".\$engine-$kind-standard.exe"
        [pscustomobject]@{ Engine = $engine; Kind = $kind; Path = $file.FullName; Plain = $standard.FullName }
    }
}

function Measure-DesktopCase {
    param($Case, [string]$Phase)

    $slot = if ($Phase -eq 'Ready') { Wait-DesktopReady $Case.Engine }
    $path = if ($Phase -eq 'Standard') { $Case.Plain } else { $Case.Path }
    $probe = Start-WarmProbe $path
    $start = $probe.StartTicks
    $outcome = Receive-WarmProbe $probe
    if ($Case.Kind -eq 'Result') {
        $result = ConvertFrom-WarmXml $outcome.Out
        Assert-Warm ($result.Complete -and $result.ExitCode -eq 37) 'structured receipt'
        $answer = [string]$result.Output
    } else {
        $answer = $outcome.Out.Trim()
    }

    $worker, $entered = $answer.Split('/')
    Assert-Warm ($outcome.Code -eq 37 -and !$outcome.Error -and [long]$entered -gt $start) "$Phase $($Case.Engine) $($Case.Kind) status"
    $entry = ([long]$entered - $start) * 1000.0 / [Diagnostics.Stopwatch]::Frequency
    if ($slot) {
        $next = Assert-DesktopHit $slot $worker 37 $Case.Kind
    }

    [pscustomobject]@{
        Round = $round; Phase = $Phase; Engine = $Case.Engine; Kind = $Case.Kind
        Controller = $slot.Controller; Reserved = $slot.Worker; Actual = $worker; Code = $outcome.Code
        EntryMs = [math]::Round($entry, 2); CompleteMs = $outcome.Ms
    } | Export-Csv "$Root\desktop-timing.csv" -Append -NoTypeInformation
}

$orders = @(
    @('Standard', 'Fallback', 'Ready'),
    @('Ready', 'Fallback', 'Standard'),
    @('Fallback', 'Ready', 'Standard'),
    @('Standard', 'Ready', 'Fallback'),
    @('Ready', 'Standard', 'Fallback'),
    @('Fallback', 'Standard', 'Ready')
)

for ($round = 0; $round -le $Trials; $round++) {
    $phases = $orders[$round % $orders.Count]
    foreach ($phase in $phases) {
        try {
            if ($phase -eq 'Ready') {
                $timer = [Diagnostics.Stopwatch]::StartNew()
                Start-DesktopPool
                $timer.Stop()
                [pscustomobject]@{
                    Round = $round; Controller = $script:controller.Id
                    FirstPairMs = [math]::Round($timer.Elapsed.TotalMilliseconds, 2)
                } | Export-Csv "$Root\desktop-start.csv" -Append -NoTypeInformation
                Save-DesktopFootprint 'Initial'
            }

            foreach ($offset in 0..3) {
                Measure-DesktopCase $cases[(($round + $offset) % $cases.Count)] $phase
            }

            if ($phase -eq 'Ready') {
                Save-DesktopFootprint 'Refilled'
            }
        } finally {
            Stop-DesktopPool
        }
    }
}

"PASS desktop timing $Trials matched sets per engine and output policy. Round zero is excluded. $script:checks checks."
