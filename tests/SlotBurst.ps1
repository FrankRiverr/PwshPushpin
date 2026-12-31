param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\SlotCommon.ps1" $Root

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
foreach ($size in 2, 3) {
    try {
        Start-SlotPool "$size" -Timeout 150
        foreach ($round in 1..2) {
            foreach ($pattern in 'pwsh', 'powershell', 'alternating') {
                $before = @{}
                foreach ($engine in 'pwsh', 'powershell') {
                    $before[$engine] = Wait-SlotCapacity $engine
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
                        Size = $size; Round = $round; Pattern = $pattern; Case = $key; Engine = $key.Split('-')[0]; Launcher = $launcher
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
                $runs | Export-Csv "$Root\slot-burst-calls.csv" -Append -NoTypeInformation

                foreach ($engine in 'pwsh', 'powershell') {
                    $initial = $before[$engine]
                    $final = Wait-SlotCapacity $engine
                    $batch = @($runs | Where-Object Engine -eq $engine)
                    $hits = [int]$final.Hits - [int]$initial.Hits
                    if (!$batch.Count) {
                        Assert-Warm (!$hits -and $initial.ReadyPids -eq $final.ReadyPids) 'unrelated engine keeps its spare'
                        continue
                    }

                    Assert-Warm ($batch[0].Value.Split('/')[1] -eq $initial.Worker -and [int]$final.Lost -eq 0 -and [int]$final.Failures -eq 0 -and $hits -ge $size -and
                        $hits -le $batch.Count -and $initial.Controller -eq $final.Controller -and
                        [int]$final.Starts - [int]$initial.Starts -eq $hits -and $final.Active -eq '0') 'one refill per committed task'

                    $observed = @($batch[0..($size - 1)] | ForEach-Object { $_.Value.Split('/')[1] })
                    Assert-Warm (($observed -join '|') -ceq $initial.ReadyPids) 'initial sequence matches ready FIFO'

                    [pscustomobject]@{
                        Size = $size; Round = $round; Pattern = $pattern; Engine = $engine; Controller = $final.Controller; Calls = $batch.Count
                        Hits = $hits; Ordinary = $batch.Count - $hits; Initial = $initial.Worker; Next = $final.Worker
                        SumMs = [math]::Round(($batch | Measure-Object Ms -Sum).Sum, 2)
                    } | Export-Csv "$Root\slot-burst.csv" -Append -NoTypeInformation
                }
            }
        }
    } finally {
        Stop-DesktopPool
    }
}

"PASS unpaced sequential starts $script:checks"
