param([Parameter(Mandatory)][string]$Root, [int]$Size = 1)
. "$PSScriptRoot\SlotCommon.ps1" $Root
. "$PSScriptRoot\DesktopShell.ps1"

Initialize-DesktopTerminal

try {
    if ($Size -eq 1) {
        Start-DesktopPool
        $table = 'unified'
    } else {
        Start-SlotPool "$Size"
        $table = "slot-entry$Size"
    }

    $announced = @{}
    $jobs = @{}
    $count = @{}
    foreach ($engine in 'pwsh', 'powershell') {
        $announced[$engine] = Get-DesktopStatus $engine
        $count[$engine] = 0
        $env:PIN_WITNESS = "$Root\$engine.log"
        $env:MARK = "$engine-frozen"
        $jobs[$engine] = New-Starter -Prewarm {
            $text = "PIN-$env:MARK/$($PSVersionTable.PSEdition)/$([Console]::IsOutputRedirected)"
            [IO.File]::AppendAllText($env:PIN_WITNESS, "$PID|$text" + [Environment]::NewLine)
            [Threading.Thread]::Sleep(220)
            $text
            cmd.exe /d /c 'exit 37'
        } -Snapshot Light -Engine $engine -OutputFile ".\$engine-Command.exe"
    }

    foreach ($origin in 'pwsh', 'explorer', 'powershell', 'pwsh', 'powershell', 'explorer') {
        foreach ($engine in 'pwsh', 'powershell') {
            $other = if ($engine -eq 'pwsh') { 'powershell' } else { 'pwsh' }
            $before = Get-DesktopStatus $engine
            Assert-Warm ($before.Worker -eq $announced[$engine].Worker -and $before.Controller -eq $script:controller.Id) 'pool lineage'
            $file = "$Root\$engine.log"
            $count[$engine]++
            $label = "mixed-$origin-$engine-$($count[$engine])"
            if ($origin -eq 'explorer') {
                $witness = Invoke-ExplorerFile $jobs[$engine].FullName $file $count[$engine]
            } else {
                $shell = if ($origin -eq 'pwsh') { $script:coreExe } else { $script:desktopExe }
                $argsLine = '-NoProfile -NoLogo -File "' + $PSScriptRoot + '\DesktopClient.ps1" "' + $Root + '" ' + $engine + ' Command ' + $label
                $plan = [TerminalPlan]::new([string[]]@('DESKTOP_DONE'), [string[]]@(''), 13000)
                $screen = $plan.Start($shell, $argsLine, $PWD.Path, $false)
                Assert-Warm (!$plan.Failure -and !$screen.Error -and $screen.Output.Contains("PIN-$engine-frozen/")) "display $label"
                $client = [IO.File]::ReadAllText("$Root\$label.json") | ConvertFrom-Json
                Assert-Warm ($client.Code -eq 37 -and $client.Controller -eq $before.Controller -and $client.Expected -eq $before.Worker) 'cross-window lookup'
            }

            $ledger = [IO.File]::ReadAllLines($file)
            $worker, $text = $ledger[-1].Split('|')
            Assert-Warm ($ledger.Count -eq $count[$engine] -and $text -clike "PIN-$engine-frozen/*/False") "exactly one run $label"
            $after = Assert-DesktopHit $before $worker 37 'Command' $origin
            if ($origin -eq 'explorer') {
                Assert-Warm ([int]$after.Parent -in $existing -and $witness.Worker -eq $worker -and
                    $witness.Launcher -eq $after.Client) 'existing desktop Explorer'
            } else {
                Assert-Warm ($after.Parent -eq $client.Caller) "caller PID $label"
            }

            if ($Size -gt 1) {
                $after = Wait-SlotCapacity $engine
                $first = @(Get-SlotIds $before)
                $next = @(Get-SlotIds $after)
                Assert-Warm ($first.Count -eq $Size -and $next.Count -eq $Size -and $next[-1] -notin $first -and
                    ($first[1..($Size - 1)] -join '|') -ceq ($next[0..($Size - 2)] -join '|')) 'mixed-origin FIFO'
            }

            $announced[$engine] = $after
            $otherSlot = Get-DesktopStatus $other
            Assert-Warm ($otherSlot.ReadyPids -eq $announced[$other].ReadyPids) 'unrelated engine is unaffected'
            [pscustomobject]@{
                Size = $Size; BeforeQueue = $before.ReadyPids; AfterQueue = $after.ReadyPids
                Controller = $before.Controller; Target = $engine; Source = $origin; Parent = $after.Parent
                Exe = $after.Client; Before = $before.Worker; Ran = $worker; Next = $after.Worker
                Exit = $after.Outcome; Hits = $after.Hits; OtherWorker = $otherSlot.Worker; Task = $after.TaskId
            } | Export-Csv "$Root\$table.csv" -NoTypeInformation -Append
        }
    }
} finally {
    Stop-DesktopPool
}

"PASS unified desktop $script:checks"
