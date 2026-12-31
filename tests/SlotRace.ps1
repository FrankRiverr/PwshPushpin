param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\SlotCommon.ps1" $Root

foreach ($size in 2, 3) {
    $cases = foreach ($engine in 'pwsh', 'powershell') {
        foreach ($index in 0..$size) {
            $id = "$engine-race-$index"
            $env:ENTRY = $id
            $env:EXITS = [string](21 + $index)
            $env:LEDGER = "$Root\$size-$id.txt"
            $null = New-Starter -Prewarm {
                [IO.File]::AppendAllText($env:LEDGER, "$PID,")
                "$env:ENTRY/$PID"
                exit ([int]$env:EXITS)
            } -Engine $engine -OutputMode Result -Snapshot Light -OutputFile ".\$id.exe"

            [pscustomobject]@{ Engine = $engine; Id = $id; Index = $index; Exit = [int]$env:EXITS }
        }
    }

    try {
        Start-SlotPool "$size"
        foreach ($wave in 1..3) {
            $round = $size * 10 + $wave
            $slots = @{}
            foreach ($engine in 'pwsh', 'powershell') {
                $slots[$engine] = Wait-SlotCapacity $engine
            }

            $gate = "$Root\round-$round"
            $clients = foreach ($case in $cases) {
                $shell = if (($case.Index + $round) % 2) { $script:desktopExe } else { $script:coreExe }
                $info = [Diagnostics.ProcessStartInfo]::new($shell)
                $info.UseShellExecute = $false
                $info.CreateNoWindow = $true
                $info.RedirectStandardOutput = $info.RedirectStandardError = $true
                foreach ($arg in '-NoProfile', '-NoLogo', '-NonInteractive', '-File', "$PSScriptRoot\DesktopRacer.ps1", $Root, $case.Id, $round) {
                    $info.ArgumentList.Add([string]$arg)
                }

                $p = [Diagnostics.Process]::Start($info)
                [pscustomobject]@{ Process = $p; Case = $case; Error = $p.StandardError.ReadToEndAsync() }
            }

            $clock = [Diagnostics.Stopwatch]::StartNew()
            while (@(Get-ChildItem -LiteralPath $Root -File -Filter "round-$round.*").Count -lt $cases.Count -and $clock.ElapsedMilliseconds -lt 12000) {
                [Threading.Thread]::Sleep(20)
            }

            Assert-Warm (@(Get-ChildItem -LiteralPath $Root -File -Filter "round-$round.*").Count -eq $cases.Count) 'all launchers ready'
            [IO.File]::WriteAllText($gate, 'go')
            $results = foreach ($client in $clients) {
                $p = $client.Process
                $case = $client.Case
                $slot = $slots[$case.Engine]
                try {
                    Assert-Warm ($p.WaitForExit(22000)) 'race process timeout'
                    Assert-Warm ($p.ExitCode -eq 0) "race process $($client.Error.Result)"
                    $creator, $launcher, $worker, $text, $code, $taskCode, $ok = [IO.File]::ReadAllText("$gate.$($case.Id).out").Split(',')
                    Assert-Warm ($ok -eq 'True' -and $code -eq $case.Exit -and $taskCode -eq $code -and $creator -eq $p.Id -and
                        $text -ceq "$($case.Id)/$worker") "receipt $($case.Id)"
                    $calls = [IO.File]::ReadAllText("$Root\$size-$($case.Id).txt").Split(',', [StringSplitOptions]::RemoveEmptyEntries)
                    Assert-Warm ($calls.Length -eq $wave -and $calls[-1] -eq $worker) "side effect $($case.Id)"
                    [pscustomobject]@{
                        Size = $size; Round = $wave; Engine = $case.Engine; Entry = $case.Id; Caller = $creator
                        Shell = [IO.Path]::GetFileNameWithoutExtension($p.StartInfo.FileName); Launcher = $launcher
                        Reserved = $slot.ReadyPids; Worker = $worker
                        Won = [int]$worker -in @(Get-SlotIds $slot); Exit = $code
                    }
                } finally {
                    $p.Dispose()
                }
            }

            $results | Export-Csv "$Root\slot-race.csv" -Append -NoTypeInformation
            foreach ($engine in 'pwsh', 'powershell') {
                $wins = @($results | Where-Object { $_.Engine -eq $engine -and $_.Won })
                $before = $slots[$engine]
                $after = Wait-SlotCapacity $engine
                $summary = Format-DesktopRace $before $after $results
                Assert-Warm ($wins.Count -eq $size -and @($wins.Worker | Sort-Object -Unique).Count -eq $size) "each original standby claimed once. $summary"
                Assert-Warm ($after.Active -eq '0' -and $after.Failures -eq '0' -and $after.Lost -eq '0' -and
                    [int]$after.Hits -eq ([int]$before.Hits + $size) -and [int]$after.Starts -eq ([int]$after.Hits + $size)) "one ordinary overflow and one refill per commit. $summary"
                Save-DesktopHandoff $before $after $wave
                Assert-Warm ($after.Client -in $wins.Launcher -and $after.Parent -in $wins.Caller) 'correct requesting process'
            }
        }
    } finally {
        Stop-DesktopPool
    }
}

"PASS races with cold overflow $script:checks"
