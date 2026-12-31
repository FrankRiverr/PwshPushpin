param([Parameter(Mandatory)][string]$Root, [int]$Size = 100)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

function Save-DesktopCensus {
    param([string]$Stage)

    $ownerId = $script:controller.Id
    $slots = @(Get-DesktopStatus)
    $children = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$ownerId" -Property Name, ProcessId, CommandLine |
        Where-Object { $_.CommandLine.Contains("$Root\temp\PwshPushpin-") -and $_.CommandLine.Contains('\Wait.ps1') })
    Assert-Warm ($slots.Count -eq 2 -and $children.Count -eq 2) "one idle worker per engine at $Stage"
    $group = [ordered]@{ Controller = $ownerId }
    foreach ($slot in $slots) {
        Assert-Warm ($slot.State -eq 'Ready' -and $slot.Active -eq '0' -and
            $slot.Worker -in $children.ProcessId -and [int]$slot.Starts -eq [int]$slot.Hits + 1) "capacity $Stage $($slot.Engine)"
        $group[$slot.Engine] = [int]$slot.Worker
    }

    $filter = ($group.Values | ForEach-Object { "IDProcess=$_" }) -join ' OR '
    $counters = Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter $filter -Property IDProcess, WorkingSetPrivate, PrivateBytes, WorkingSet
    foreach ($key in $group.Keys) {
        $p = [Diagnostics.Process]::GetProcessById($group[$key])
        try {
            $stats = $counters | Where-Object IDProcess -eq $p.Id
            Assert-Warm ($stats.WorkingSetPrivate -gt 0) "private working set $key"
            [pscustomobject]@{
                Stage = $Stage; Process = $key; Id = $p.Id
                CommitMiB = [math]::Round($stats.PrivateBytes / 1MB, 2)
                ResidentPrivateMiB = [math]::Round($stats.WorkingSetPrivate / 1MB, 2)
                WorkingMiB = [math]::Round($stats.WorkingSet / 1MB, 2)
                Handles = $p.HandleCount; Threads = $p.Threads.Count
                CpuMs = [math]::Round($p.TotalProcessorTime.TotalMilliseconds, 1)
            } | Export-Csv "$Root\desktop-census.csv" -NoTypeInformation -Append
        } finally {
            $p.Dispose()
        }
    }

    "$Stage has $($slots.Worker -join ', ') with $($slots.Hits -join ', ') hits"
}

$markers = [IO.Directory]::CreateDirectory("$Root\effects").FullName
$original = $env:Path
$expected = @{}
try {
    Start-DesktopPool both 300
    foreach ($row in Get-DesktopStatus) {
        $expected[$row.Engine] = $row
    }

    Save-DesktopCensus 'BeforeCreation'
    $files = foreach ($index in 0..($Size - 1)) {
        $engine = if ($index % 2) { 'powershell' } else { 'pwsh' }
        $env:CASE_LABEL = "$engine-$index"
        $env:PIN_LEDGER = "$markers\$index.txt"
        $env:Path = "$Root\工具-$index;$original"
        $env:WT_SESSION = "window-$index"
        $env:CASE_CODE = [string](1 + $index % 60)
        $app = New-Starter -Prewarm {
            [IO.File]::AppendAllText($env:PIN_LEDGER, "$PID,")
            $env:CASE_LABEL
            $env:Path.Split(';')[0]
            $env:WT_SESSION
            if ($env:ONLY_IN_THIS_JOB) {
                throw 'State survived a task.'
            }

            $env:ONLY_IN_THIS_JOB = $env:CASE_LABEL
            exit ([int]$env:CASE_CODE)
        } -Engine $engine -Snapshot Light -OutputMode Result -OutputFile ".\$env:CASE_LABEL.exe"

        [pscustomobject]@{ Path = $app.FullName; Index = $index; Engine = $engine; Code = [int]$env:CASE_CODE }
    }

    $env:Path = $original
    Save-DesktopCensus 'AfterCreation'
    $random = [Random]::new(501)
    $order = $files | Sort-Object { $random.Next() }
    $count = 0
    foreach ($item in $order) {
        $before = $expected[$item.Engine]
        $r = ConvertFrom-WarmXml (Invoke-WarmProbe $item.Path).Out
        $next = Assert-DesktopHit $before $r.ProcessId $item.Code 'Result'
        $expected[$item.Engine] = $next
        $i = $item.Index
        Assert-Warm ($r.Complete -and $r.ExitCode -eq $item.Code -and
            ($r.Output -join '/') -ceq "$($item.Engine)-$i/$Root\工具-$i/window-$i" -and
            [IO.File]::ReadAllText("$markers\$i.txt") -ceq "$($r.ProcessId),") "state, output and effect $i"
        $count++
        [pscustomobject]@{
            Order = $count; Case = $i; Engine = $item.Engine; Controller = $before.Controller
            Reserved = $before.Worker; Reported = $r.ProcessId; Next = $next.Worker
            Code = $r.ExitCode; Hits = $next.Hits; Starts = $next.Starts; Task = $r.TaskId
        } | Export-Csv "$Root\desktop-hundred.csv" -NoTypeInformation -Append
        if ($count -in 1, 2, 5, 10, 25, 50, 75, $Size) {
            Save-DesktopCensus "After$count"
        }
    }

    $ledger = @(Import-Csv "$Root\desktop-hundred.csv")
    Assert-Warm (@($ledger.Task | Sort-Object -Unique).Count -eq $Size -and [IO.Directory]::GetFiles($markers).Length -eq $Size) 'distinct assignments'
    [Threading.Thread]::Sleep(2500)
    Save-DesktopCensus 'IdleStart'
    [Threading.Thread]::Sleep(15000)
    Save-DesktopCensus 'Idle15s'
} finally {
    Stop-DesktopPool
}

Assert-Warm (![IO.Directory]::GetDirectories("$Root\temp", 'PwshPushpin-*').Length) 'all worker directories released'
"PASS desktop census $script:checks"
