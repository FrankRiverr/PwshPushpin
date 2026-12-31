param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\SlotCommon.ps1" $Root

foreach ($value in '0', '-1', '0,3', '2,3,4', 'two', '2147483648') {
    $null = & $script:ctl start both 4 $script:coreExe --slots $value 2>$null
    Assert-Warm ($LASTEXITCODE -eq 1) 'invalid capacity rejected before starting any workers'
}

try {
    Start-SlotPool '2,3'
    $fixed = @(& $script:ctl start both 90 $script:coreExe --slots '2,3' | ConvertFrom-Csv)
    Assert-Warm ($LASTEXITCODE -eq 0 -and ($fixed.ReadyPids -join '-') -ceq
        ($script:full.ReadyPids -join '-')) 'idempotent start reuses both queues'
    $null = & $script:ctl start both 90 $script:coreExe --slots 2 2>$null
    Assert-Warm ($LASTEXITCODE -eq 1) 'a capacity conflict requires explicit reconfiguration'

    foreach ($engine in 'pwsh', 'powershell') {
        $row = Wait-SlotCapacity $engine
        $before = @(Get-SlotIds $row)
        $process = [Diagnostics.Process]::GetProcessById($before[1])
        try {
            $owned = Get-CimInstance Win32_Process -Filter "ProcessId=$($process.Id)" -Property ParentProcessId, CommandLine
            Assert-Warm ($process.ProcessName -eq $engine -and $owned.ParentProcessId -eq $script:controller.Id -and
                $owned.CommandLine.Contains("$Root\temp\PwshPushpin-") -and $owned.CommandLine.EndsWith('\Wait.ps1"')) 'owned spare only'
            $process.Kill()
            Assert-Warm ($process.WaitForExit(5000)) 'worker interruption'
        } finally {
            $process.Dispose()
        }

        $timer = [Diagnostics.Stopwatch]::StartNew()
        do {
            $after = Wait-SlotCapacity $engine
        } while ($after.ReadyPids -eq $row.ReadyPids -and $timer.ElapsedMilliseconds -lt 12000)
        $next = @(Get-SlotIds $after)
        $expected = @($before | Where-Object { $_ -ne $before[1] })
        Assert-Warm ($after.Lost -eq '1' -and $after.Hits -eq '0' -and $after.Starts -eq (1 + [int]$row.Capacity) -and
            $next.Count -eq $before.Count -and $next[-1] -notin $before -and
            ($next[0..($next.Count - 2)] -join '|') -eq ($expected -join '|')) 'one replacement preserves the surviving queue'
        [pscustomobject]@{
            Engine = $engine; Controller = $row.Controller; Before = $row.ReadyPids
            Lost = $before[1]; After = $after.ReadyPids; Starts = $after.Starts; Hits = $after.Hits
        } | Export-Csv "$Root\slot-lifecycle.csv" -NoTypeInformation -Append
    }
} finally {
    Stop-DesktopPool
}

try {
    Start-SlotPool '3,2' both -Timeout 3
    $children = @($script:full | ForEach-Object { Get-SlotIds $_ } | ForEach-Object { [Diagnostics.Process]::GetProcessById($_) })
    Assert-Warm ($children.Count -eq 5 -and $script:controller.WaitForExit(9500)) 'idle owner retires both queues'
    foreach ($p in $children) {
        Assert-Warm $p.HasExited 'retired standby'
        $p.Dispose()
    }
} finally {
    Stop-DesktopPool
}

$preset = Join-Path $Root 'delayed.psd1'
$hook = Join-Path $Root 'delayed.ps1'
$config = Join-Path $Root 'delayed.json'
[IO.File]::WriteAllText($preset, "@{ Preload = 'delayed.ps1' }")
[IO.File]::WriteAllText($hook, '[Threading.Thread]::Sleep(3000)')
$setup = @{
    idleSeconds = 2
    pwshPath = $script:coreExe
    groups = @(@{ id = 'delayed'; pwsh = 1; terminal = @{ preset = $preset } })
}
[IO.File]::WriteAllText($config, ($setup | ConvertTo-Json -Depth 8))

try {
    Start-ConfiguredPool $config
    $slot = Wait-SlotCapacity pwsh -Group delayed
    Assert-Warm ($slot.State -eq 'Ready' -and !$script:controller.WaitForExit(750)) 'initial preparation does not count as idle time'
    Assert-Warm ($script:controller.WaitForExit(9000)) 'the idle countdown starts when preparation finishes'
} finally {
    Stop-DesktopPool
}

Assert-Warm (![IO.Directory]::GetDirectories($env:TEMP, 'PwshPushpin-*').Length) 'idle cleanup'
"PASS mixed capacities, interruption and idle stop $script:checks"
