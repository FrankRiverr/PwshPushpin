param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

$cases = foreach ($engine in 'pwsh', 'powershell') {
    foreach ($index in 0..2) {
        $id = "$engine-race-$index"
        $env:ENTRY = $id
        $env:EXITS = [string](21 + $index)
        $env:LEDGER = "$Root\$id.txt"
        $null = New-Starter -Prewarm {
            [IO.File]::AppendAllText($env:LEDGER, "$PID,")
            "$env:ENTRY/$PID"
            exit ([int]$env:EXITS)
        } -Engine $engine -OutputMode Result -Snapshot Light -OutputFile ".\$id.exe"

        [pscustomobject]@{ Engine = $engine; Id = $id; Index = $index; Exit = [int]$env:EXITS }
    }
}

try {
    Start-DesktopPool
    foreach ($round in 1..4) {
        $slots = @{}
        foreach ($engine in 'pwsh', 'powershell') {
            $slots[$engine] = Wait-DesktopReady $engine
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
                $calls = [IO.File]::ReadAllText("$Root\$($case.Id).txt").Split(',', [StringSplitOptions]::RemoveEmptyEntries)
                Assert-Warm ($calls.Length -eq $round -and $calls[-1] -eq $worker) "side effect $($case.Id)"
                [pscustomobject]@{
                    Round = $round; Engine = $case.Engine; Entry = $case.Id; Caller = $creator
                    Shell = [IO.Path]::GetFileNameWithoutExtension($p.StartInfo.FileName); Launcher = $launcher
                    Reserved = $slot.Worker; Worker = $worker; Won = $slot.Worker -eq $worker; Exit = $code
                }
            } finally {
                $p.Dispose()
            }
        }

        $results | Export-Csv "$Root\desktop-race.csv" -Append -NoTypeInformation
        foreach ($engine in 'pwsh', 'powershell') {
            $wins = @($results | Where-Object { $_.Engine -eq $engine -and $_.Won })
            if ($wins.Count -ne 1) {
                $state = Get-DesktopStatus $engine
                throw "Expected one winner. $(Format-DesktopRace $slots[$engine] $state $results)"
            }

            $winner = $wins[0]
            $after = Assert-DesktopHit $slots[$engine] $winner.Worker $winner.Exit 'Result' $winner.Shell
            Save-DesktopHandoff $slots[$engine] $after $round
            Assert-Warm ($after.Client -eq $winner.Launcher -and $after.Parent -eq $winner.Caller) 'kernel peer and origin'
        }
    }
} finally {
    Stop-DesktopPool
}

"PASS cross-process race $script:checks"
