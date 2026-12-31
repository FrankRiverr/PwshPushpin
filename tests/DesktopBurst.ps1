param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

function Save-DesktopProcesses {
    param([string]$Stage)

    $processes = @{}
    $processes[[int]$script:controller.Id] = 'Controller'
    foreach ($row in Get-DesktopStatus) {
        Assert-Warm ($row.State -eq 'Ready' -and $row.Active -eq '0') 'idle footprint sample'
        $processes[[int]$row.Worker] = $row.Engine
    }

    $match = ($processes.Keys | ForEach-Object { "ParentProcessId=$_" }) -join ' OR '
    $children = Get-CimInstance Win32_Process -Filter "Name='conhost.exe' AND ($match)" -Property ProcessId, ParentProcessId
    foreach ($child in $children) {
        $processes[[int]$child.ProcessId] = 'conhost/' + $processes[[int]$child.ParentProcessId]
    }

    $filter = ($processes.Keys | ForEach-Object { "IDProcess=$_" }) -join ' OR '
    $stats = @(Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter $filter -Property IDProcess, PrivateBytes, WorkingSetPrivate)
    Assert-Warm ($stats.Count -eq $processes.Count) 'identified process count'
    foreach ($item in $stats) {
        [pscustomobject]@{
            Stage = $Stage; Process = $processes[[int]$item.IDProcess]; Id = $item.IDProcess
            CommitMiB = [math]::Round($item.PrivateBytes / 1MB, 2)
            ResidentPrivateMiB = [math]::Round($item.WorkingSetPrivate / 1MB, 2)
        } | Export-Csv "$Root\desktop-processes.csv" -NoTypeInformation -Append
    }
}

$env:BURST_EVIDENCE = "$Root\burst-ledger.txt"
$images = @{}
foreach ($engine in 'pwsh', 'powershell') {
    foreach ($tag in 1, 2) {
        $key = "$engine-$tag"
        $env:BURST_MARKER = $key
        $images[$key] = New-Starter -Prewarm {
            $text = "$env:BURST_MARKER/$PID"
            [IO.File]::AppendAllText($env:BURST_EVIDENCE, $text + [Environment]::NewLine)
            $text
            exit 37
        } -Snapshot Light -Engine $engine -OutputFile ".\$key.exe"
    }
}

$expected = [Collections.Generic.List[string]]::new()
try {
    Start-DesktopPool
    Save-DesktopProcesses 'Before'
    foreach ($pattern in 'pwsh', 'powershell', 'alternating') {
        $before = @{}
        foreach ($engine in 'pwsh', 'powershell') {
            $before[$engine] = Wait-DesktopReady $engine
        }

        $order = if ($pattern -eq 'alternating') {
            @('pwsh-1', 'powershell-2', 'pwsh-2', 'powershell-1') * 6
        } else {
            @("$pattern-1", "$pattern-2") * 6
        }

        $runs = foreach ($key in $order) {
            $probe = Start-WarmProbe $images[$key].FullName
            $launcher = $probe.Process.Id
            $result = Receive-WarmProbe $probe
            [pscustomobject]@{
                Pattern = $pattern; Case = $key; Engine = $key.Split('-')[0]; Launcher = $launcher
                Value = $result.Out.Trim(); Code = $result.Code; Ms = $result.Ms; EmptyError = !$result.Error
            }
        }

        foreach ($run in $runs) {
            $label, $worker = $run.Value.Split('/')
            Assert-Warm ($run.Code -eq 37 -and $label -ceq $run.Case -and [int]$worker -gt 0 -and $run.EmptyError) 'unpaced receipt'
            $expected.Add($run.Value)
        }

        $actual = [IO.File]::ReadAllLines($env:BURST_EVIDENCE)
        Assert-Warm (($actual -join ',') -ceq ($expected -join ',')) 'one ordered effect per invocation'
        $runs | Export-Csv "$Root\desktop-sequence.csv" -Append -NoTypeInformation

        foreach ($engine in 'pwsh', 'powershell') {
            $initial = $before[$engine]
            $final = Wait-DesktopReady $engine
            $batch = @($runs | Where-Object Engine -eq $engine)
            $hits = [int]$final.Hits - [int]$initial.Hits
            if (!$batch.Count) {
                Assert-Warm (!$hits -and $initial.Worker -eq $final.Worker) 'unrelated engine keeps its spare'
                continue
            }

            Assert-Warm ($batch[0].Value.Split('/')[1] -eq $initial.Worker -and $hits -ge 1 -and
                $hits -le $batch.Count -and $initial.Controller -eq $final.Controller -and
                [int]$final.Starts - [int]$initial.Starts -eq $hits -and $final.Active -eq '0') 'single-slot counters'

            [pscustomobject]@{
                Pattern = $pattern; Engine = $engine; Controller = $final.Controller; Calls = $batch.Count
                Hits = $hits; Ordinary = $batch.Count - $hits; Initial = $initial.Worker; Next = $final.Worker
                SumMs = [math]::Round(($batch | Measure-Object Ms -Sum).Sum, 2)
            } | Export-Csv "$Root\desktop-burst.csv" -Append -NoTypeInformation
        }
    }

    Save-DesktopProcesses 'After'
} finally {
    Stop-DesktopPool
}

"PASS unpaced sequential starts $script:checks"
