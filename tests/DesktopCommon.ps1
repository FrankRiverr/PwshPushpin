param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\WarmCommon.ps1"

$script:ctl = "$Root\模块\PwshPushpin\Private\Launcher\Pushpin.Controller.exe"
$script:coreExe = "$PSHOME\pwsh.exe"
$script:desktopExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$script:controller = $null

function Initialize-DesktopTerminal {
    $compiler = "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
    & $compiler /nologo /target:library /optimize+ "/out:$Root\DesktopConsoleProbe.dll" "$PSScriptRoot\DesktopConsoleProbe.cs"
    if ($LASTEXITCODE) {
        throw 'Unable to compile the console observer.'
    }

    Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\CleanStartupProbe.cs") + [Environment]::NewLine + [IO.File]::ReadAllText("$PSScriptRoot\TerminalPlan.cs"))
}

function Get-DesktopStatus {
    param([string]$Engine)

    $lines = & $script:ctl status
    if ($LASTEXITCODE) {
        throw "Desktop controller status failed with $LASTEXITCODE."
    }

    $lines | ConvertFrom-Csv | Where-Object { !$Engine -or $_.Engine -eq $Engine }
}

function Start-DesktopPool {
    param([string]$Selection = 'both', [int]$Seconds = 120)

    if ($script:controller) {
        throw 'Dispose the previous test controller first.'
    }

    $lines = & $script:ctl start $Selection $Seconds $script:coreExe
    if ($LASTEXITCODE) {
        throw "Desktop controller failed with $LASTEXITCODE."
    }

    $rows = @($lines | ConvertFrom-Csv)
    $owner = [Diagnostics.Process]::GetProcessById([int]$rows[0].Controller)
    if ($owner.MainModule.FileName -ne $script:ctl) {
        throw 'Another controller is running. Stop that session before running isolated tests.'
    }

    $script:controller = $owner
    Assert-Warm ($rows.Count -eq $(if ($Selection -eq 'both') { 2 } else { 1 })) 'selected engine count'
    foreach ($row in $rows) {
        Assert-Warm ($row.State -eq 'Ready' -and $row.Worker -gt 0 -and $row.Starts -eq 1 -and $row.Hits -eq 0) "initial status $($row.Engine)"
    }
}

function Stop-DesktopPool {
    param([switch]$NoWait)

    if (!$script:controller) {
        return
    }

    if (!$script:controller.HasExited) {
        $null = & $script:ctl stop
        if ($LASTEXITCODE -and !$script:controller.WaitForExit(2000)) {
            throw 'The control endpoint did not accept stop.'
        }
    }

    if (!$NoWait) {
        Assert-Warm ($script:controller.WaitForExit(18000)) 'controller did not drain in time'
        $script:controller.Dispose()
        $script:controller = $null
    }
}

function Wait-DesktopReady {
    param([string]$Engine, [int]$Timeout = 15000, [switch]$AllowBusy)

    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $row = Get-DesktopStatus $Engine
        if ($row.State -eq 'Ready' -and ($AllowBusy -or !$row.Active -or $row.Active -eq '0')) {
            return $row
        }

        [Threading.Thread]::Sleep(25)
    } while ($clock.ElapsedMilliseconds -lt $Timeout)

    throw "Engine failed to become ready $Engine $($row | ConvertTo-Json -Compress)"
}

function Save-DesktopHandoff {
    param($Before, $After, [int]$Round)

    $decode = [long]$After.ReadUs + [long]$After.UnprotectUs + [long]$After.ParseUs
    Assert-Warm ($decode -eq [long]$After.DecodeUs) 'snapshot timing intervals'
    $stages = [long]$After.BindUs + [long]$After.DecodeUs + [long]$After.RestoreUs
    Assert-Warm ($stages -gt 0 -and [long]$After.StageUs -ge $stages) 'preparation timing intervals'
    [pscustomobject]@{
        Capacity = $Before.Capacity
        Round = $Round
        Engine = $Before.Engine
        Hits = [int]$After.Hits - [int]$Before.Hits
        Busy = [int]$After.Busy - [int]$Before.Busy
        Lost = [int]$After.Lost - [int]$Before.Lost
        LastWorker = $After.LastWorker
        FirstReady = $Before.Worker
        StageUs = $After.StageUs
        BindUs = $After.BindUs
        DecodeUs = $After.DecodeUs
        RestoreUs = $After.RestoreUs
        ReadUs = $After.ReadUs
        UnprotectUs = $After.UnprotectUs
        ParseUs = $After.ParseUs
    } | Export-Csv -LiteralPath "$Root\handoff-$($Before.Capacity).csv" -NoTypeInformation -Append
}

function Format-DesktopRace {
    param($Before, $After, $Results)

    $workers = ($Results | Where-Object Engine -eq $Before.Engine).Worker -join '|'
    "$($Before.Engine) ready=$($Before.ReadyPids) used=$workers hits=$($After.Hits) starts=$($After.Starts) " +
        "remaining=$($After.ReadyPids) lost=$($After.Lost) busy=$($After.Busy) failures=$($After.Failures) miss=$($After.Miss) " +
        "$($After.FailureStep)/$($After.FailureReason) stepUs=$($After.FailureStepUs) totalUs=$($After.FailureTotalUs)"
}

function Assert-DesktopHit {
    param($Before, [int]$Worker, [int]$Code = 37, [string]$Kind, [string]$Origin)
    $after = Wait-DesktopReady $Before.Engine
    $details = "$($Before.Engine) wanted $($Before.Worker) received $Worker. $($after | ConvertTo-Json -Compress)"
    Assert-Warm ($Before.Controller -eq $after.Controller -and $Before.Worker -eq $Worker -and
        $after.LastWorker -eq $Worker -and [int]$after.Hits -eq (1 + [int]$Before.Hits) -and
        [int]$after.Starts -eq (1 + [int]$Before.Starts) -and $after.Worker -ne $Before.Worker -and
        $after.Outcome -eq "$Code" -and (!$Kind -or $after.Kind -eq $Kind) -and
        (!$Origin -or $Origin -eq $after.Origin)) $details
    $after
}
