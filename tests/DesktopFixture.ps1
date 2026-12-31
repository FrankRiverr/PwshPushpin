param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

function Get-DesktopTestSlot {
    param([string]$Engine, [double]$PrepareMs)

    $row = Wait-DesktopReady $Engine
    $reserved = [IO.Directory]::GetDirectories($env:TEMP, 'PwshPushpin-*') |
        Where-Object { [IO.File]::Exists("$_\Waiting.dat") }
    Assert-Warm (@($reserved).Count -eq 1) 'unassigned test worker'
    $slot = [pscustomobject]@{
        Before = $row; WorkerId = [int]$row.Worker; Engine = $Engine
        PrepareMs = $PrepareMs; DirectoryName = [string]$reserved; AssignedTaskId = $null
    }
    Add-Member -InputObject $slot -MemberType ScriptProperty -Name State -Value {
        (Get-DesktopStatus $this.Engine).State
    }
    Add-Member -InputObject $slot -MemberType ScriptProperty -Name Committed -Value {
        (Get-DesktopStatus $this.Engine).Hits -ne $this.Before.Hits
    }
    Add-Member -InputObject $slot -MemberType ScriptMethod -Name Dispose -Value { Stop-DesktopPool }
    $slot
}

function New-SharedSlot {
    param([string]$Engine)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    Start-DesktopPool $Engine
    $timer.Stop()
    Get-DesktopTestSlot $Engine ([math]::Round($timer.Elapsed.TotalMilliseconds, 2))
}

function Wait-WarmComplete {
    param($Slot)
    $after = Wait-DesktopReady $Slot.Engine
    Assert-Warm ($after.LastWorker -eq $Slot.WorkerId -and $after.Controller -eq $Slot.Before.Controller -and
        [int]$after.Hits -eq 1 + [int]$Slot.Before.Hits -and $after.Worker -ne $Slot.WorkerId -and
        ![IO.Directory]::Exists($Slot.DirectoryName)) "desktop transfer $($after | ConvertTo-Json -Compress)"
    $Slot.AssignedTaskId = $after.TaskId
}

function New-DesktopSeries {
    param([string]$Engine)
    Start-DesktopPool $Engine
    $series = [pscustomobject]@{ Engine = $Engine }
    Add-Member -InputObject $series -MemberType ScriptProperty -Name Hits -Value { [int](Get-DesktopStatus $this.Engine).Hits }
    Add-Member -InputObject $series -MemberType ScriptProperty -Name Starts -Value { [int](Get-DesktopStatus $this.Engine).Starts }
    Add-Member -InputObject $series -MemberType ScriptMethod -Name WaitReady -Value { Get-DesktopTestSlot $this.Engine 0 }
    Add-Member -InputObject $series -MemberType ScriptMethod -Name Dispose -Value { Stop-DesktopPool }
    $series
}
