param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

function Start-SlotPool {
    param([string]$Size, [string]$Selection = 'both', [switch]$Fresh, [int]$Timeout = 90)

    if ($script:controller) {
        throw 'An isolated pool is already running.'
    }

    $extra = @()
    if ($Fresh) {
        $extra += '--fresh'
    }

    $timer = [Diagnostics.Stopwatch]::StartNew()
    $lines = & $script:ctl start $Selection $Timeout $script:coreExe --slots $Size @extra
    if ($LASTEXITCODE) {
        throw "Slot controller start failed with $LASTEXITCODE."
    }

    $list = @($lines | ConvertFrom-Csv)
    $owner = [Diagnostics.Process]::GetProcessById([int]$list[0].Controller)
    if ($owner.MainModule.FileName -ne $script:ctl) {
        throw 'Another controller owns this desktop. The fixture will leave it alone.'
    }

    $script:controller = $owner
    $script:initMs = [math]::Round($timer.Elapsed.TotalMilliseconds, 2)
    $script:full = @(Wait-SlotCapacity)
    $script:readyMs = [math]::Round($timer.Elapsed.TotalMilliseconds, 2)
}

function Start-ConfiguredPool {
    param([string]$File)

    if ($script:controller) {
        throw 'An isolated pool is already running.'
    }

    $rows = @(& $script:ctl start --config $File | ConvertFrom-Csv)
    if ($LASTEXITCODE -or !$rows.Count) {
        throw "Failed to start the configured manager. Exit $LASTEXITCODE."
    }

    $owner = [Diagnostics.Process]::GetProcessById([int]$rows[0].Controller)
    if ($owner.MainModule.FileName -ne $script:ctl) {
        throw 'Another controller owns this desktop. The fixture will leave it alone.'
    }

    $script:controller = $owner
}

function Assert-SlotAccounting {
    param($Row)

    $counts = @([int]$Row.ReadyCount, [int]$Row.Preparing, [int]$Row.Leased, [int]$Row.Deferred)
    $reserved = 0
    foreach ($count in $counts) {
        if ($count -lt 0) {
            throw "Negative worker count for $($Row.Engine), group $($Row.Group)."
        }

        $reserved += $count
    }

    if ($reserved -gt [int]$Row.Capacity) {
        throw "Standby capacity exceeded for $($Row.Engine), group $($Row.Group). Counts $($counts -join '/')."
    }
}

function Wait-SlotCapacity {
    param([string]$Engine, [switch]$AllowBusy, [int]$Timeout = 20000, [string]$Group)

    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        $rows = @(Get-DesktopStatus $Engine | Where-Object { !$Group -or $_.Group -eq $Group })
        foreach ($entry in $rows) {
            Assert-SlotAccounting $entry
        }

        $pending = @($rows | Where-Object {
            $_.ReadyCount -ne $_.Capacity -or $_.Preparing -ne '0' -or $_.Leased -ne '0' -or
                (!$AllowBusy -and $_.Active -ne '0')
        })
        if ($rows.Count -gt 0 -and !$pending.Count) {
            return $rows
        }

        [Threading.Thread]::Sleep(20)
    } while ($timer.ElapsedMilliseconds -lt $Timeout)

    throw "Pool did not settle. $($rows | ConvertTo-Json -Compress)"
}

function Get-SlotIds {
    param($Row)

    if ($Row.ReadyPids) {
        $Row.ReadyPids.Split('|') | ForEach-Object { [int]$_ }
    }
}

function Initialize-SlotProbe {
    $sources = @(
        "$PSScriptRoot\CleanStartupProbe.cs"
        "$PSScriptRoot\SlotTerminalProbe.cs"
        "$PSScriptRoot\..\src\Controller\TerminalEnvironment.cs"
    )
    Add-Type -Path $sources
}

function Save-SlotProcesses {
    param([string]$Point, [string]$Size)

    $rows = @(Wait-SlotCapacity)
    $names = @{}
    $names[$script:controller.Id] = 'Controller'
    $children = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($script:controller.Id)" -Property ProcessId, CommandLine |
        Where-Object { $_.CommandLine -and $_.CommandLine.Contains("$Root\temp\PwshPushpin-") -and $_.CommandLine.Contains('\Wait.ps1') })
    foreach ($row in $rows) {
        foreach ($id in Get-SlotIds $row) {
            Assert-Warm ($id -in $children.ProcessId -and !$names.ContainsKey($id)) "distinct $($row.Engine) PID"
            $names[$id] = $row.Engine
        }
    }

    Assert-Warm ($children.Count -eq $names.Count - 1) 'all private standbys accounted for'
    $filter = ($names.Keys | ForEach-Object { "ParentProcessId=$_" }) -join ' OR '
    $hosts = Get-CimInstance Win32_Process -Filter "Name='conhost.exe' AND ($filter)" -Property ProcessId, ParentProcessId
    foreach ($h in $hosts) {
        $names[[int]$h.ProcessId] = 'conhost/' + $names[[int]$h.ParentProcessId]
    }

    $filter = ($names.Keys | ForEach-Object { "IDProcess=$_" }) -join ' OR '
    $values = @(Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter $filter -Property IDProcess, WorkingSetPrivate, PrivateBytes)
    Assert-Warm ($values.Count -eq $names.Count) 'separate process counters'
    foreach ($v in $values) {
        [pscustomobject]@{
            Size = $Size; Point = $Point; Process = $names[[int]$v.IDProcess]; Id = $v.IDProcess
            PrivateMiB = [math]::Round($v.PrivateBytes / 1MB, 2)
            ResidentMiB = [math]::Round($v.WorkingSetPrivate / 1MB, 2)
        } | Export-Csv "$Root\slot-memory.csv" -NoTypeInformation -Append
    }
}
