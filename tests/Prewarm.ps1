param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\SlotCommon.ps1" $Root

function Assert-Rejected {
    param([scriptblock]$Operation, [string]$Name)

    $failed = $false
    try {
        $null = & $Operation
    } catch {
        $failed = $true
    }

    Assert-Warm $failed "reject $Name"
}

function Read-Invocation {
    param([string]$Path, [string[]]$Arguments)

    $reply = Receive-WarmProbe (Start-WarmProbe -Path $Path -Arguments $Arguments)
    Assert-Warm ($reply.Code -eq 37 -and !$reply.Error) "exit code and stderr $($reply.Error)"
    $result = ConvertFrom-WarmXml $reply.Out
    Assert-Warm ($result.Complete -and $result.ExitCode -eq 37 -and $result.Output[0] -ceq 'frozen/环境/α' -and
        $env:GROUP_MARK -eq 'caller') 'frozen state, Unicode and independent caller'
    $result
}

function Assert-GroupUse {
    param($Result, $Before, [string]$Kind)

    $after = Wait-SlotCapacity -Engine pwsh -Group $Before.Group
    $message = "$Kind group $($Before.Group). Received $($Result.ProcessId) with $($after.Miss)"
    Assert-Warm ($Result.Complete -and $Result.ExitCode -eq 37 -and $Result.ProcessId -eq $Before.Worker -and
        $after.LastWorker -eq $Result.ProcessId -and $after.Kind -eq $Kind -and
        [int]$after.Hits -eq 1 + [int]$Before.Hits -and
        $Result.ProcessId -notin @(Get-SlotIds $after)) $message
}

$env:GROUP_MARK = 'frozen'
$env:GROUP_LEDGER = "$Root\marks.txt"
$command = {
    [IO.File]::AppendAllText($env:GROUP_LEDGER, "$PID,")
    "$env:GROUP_MARK/环境/α"
    $env:GROUP_MARK = 'inside'
    cmd.exe /d /c 'exit 37'
}

$plain = New-Starter $command -Snapshot Light -OutputMode Result -OutputFile .\ordinary.exe
$warm = New-Starter $command -Snapshot Light -OutputMode Result -Prewarm -OutputFile .\warm.exe
$named = Set-Starter $warm.FullName -Group 'Lab-A' -OutputFile .\named.exe
$disabled = Set-Starter $named.FullName -Prewarm:$false -OutputFile .\disabled.exe
$enabled = Set-Starter $plain.FullName -Prewarm -OutputFile .\enabled.exe
$absent = Set-Starter $warm.FullName -Group missing -OutputFile .\missing.exe
$env:GROUP_MARK = 'caller'

Assert-Warm ((Get-Starter -Manager) -eq $script:ctl) 'manager belongs to this module'
Assert-Warm (!(Get-Starter $plain).Prewarm -and !(Get-Starter $disabled).Prewarm) 'standalone is the default'
Assert-Warm ((Get-Starter $warm).Group -ceq '1' -and (Get-Starter $enabled).Group -ceq '1' -and
    (Get-Starter $named).Group -ceq 'lab-a' -and (Get-Starter $named).TaskId -ceq (Get-Starter $warm).TaskId) 'policy switches'
Assert-Warm ((Get-Starter $plain -Command) -ceq (Get-Starter $enabled -Command)) 'conversion preserves source'
Assert-Rejected { New-Starter {} -Prewarm -RunAsAdministrator -OutputFile .\bad.exe } 'elevated prewarm'
Assert-Rejected { Set-Starter $warm.FullName -Prewarm:$false -Group other -OutputFile .\bad.exe } 'contradictory policy'
Assert-Rejected { Set-Starter $warm.FullName -Group '../none' -OutputFile .\bad.exe } 'invalid group'
Assert-Rejected { Invoke-Starter $plain.FullName -InSession -Prewarm -WhatIf } 'overlapping execution policies'
$null = Set-Starter $named.FullName -InPlace -Prewarm:$false -WhatIf
Assert-Warm ((Get-Starter $named).Prewarm -and ![IO.File]::Exists($env:GROUP_LEDGER)) 'no execution or write during inspection'

$invalid = "$Root\invalid.json"
foreach ($text in @(
    '{"groups":[]}'
    '{"groups":[{"id":"a","pwsh":1},{"id":"A","pwsh":1}]}'
    '{"groups":[{"id":1,"pwsh":-1}]}'
    '{"groups":[{"id":"a","pwsh":1,"pwsh":2}]}'
    '{"groups":[{"id":1,"pwsh":1,"unknown":false}]}'
    '{"groups":[{"id":1,"powershell":1,"terminal":{}}]}'
    '{"terminalGroup":1,"groups":[{"id":1,"pwsh":1}]}'
)) {
    [IO.File]::WriteAllText($invalid, $text)
    $null = & $script:ctl validate --config $invalid 2>$null
    Assert-Warm ($LASTEXITCODE -eq 1) "reject invalid configuration $text"
}

$first = Read-Invocation $warm.FullName
$config = "$Root\groups.json"
$spec = @{
    idleSeconds = 90
    pwshPath = $script:coreExe
    groups = @(
        @{ id = 1; pwsh = 1; powershell = 1; environment = 'inherit' }
        @{ id = 'Lab-A'; pwsh = 2; environment = 'inherit' }
    )
}
[IO.File]::WriteAllText($config, ($spec | ConvertTo-Json -Depth 6))
$null = & $script:ctl validate --config $config
Assert-Warm ($LASTEXITCODE -eq 0) 'valid mixed configuration'

try {
    Start-ConfiguredPool $config
    $table = @(Wait-SlotCapacity)
    Assert-Warm ($table.Count -eq 3 -and ($table.Capacity | Measure-Object -Sum).Sum -eq 4) 'three independent pools'
    $default = Wait-SlotCapacity pwsh -Group 1
    $secondary = Wait-SlotCapacity pwsh -Group lab-a
    $legacy = Wait-SlotCapacity powershell -Group 1
    $allIds = @($table | ForEach-Object { Get-SlotIds $_ })
    Assert-Warm (($allIds | Sort-Object -Unique).Count -eq 4) 'unique worker processes'
    $again = @(& $script:ctl start --config $config | ConvertFrom-Csv)
    Assert-Warm ($LASTEXITCODE -eq 0 -and ($again.ReadyPids -join '/') -eq ($table.ReadyPids -join '/')) 'idempotent start'
    $null = & $script:ctl start pwsh 90 $script:coreExe 2>$null
    Assert-Warm ($LASTEXITCODE -eq 1) 'detect conflicting configuration'

    foreach ($image in $plain, $disabled, $absent) {
        $run = Read-Invocation $image.FullName
        Assert-Warm ($run.ProcessId -notin $allIds) 'unmanaged, disabled and missing groups stay cold'
    }

    $cold = Invoke-Starter $warm.FullName -Prewarm:$false -StandardInput ''
    $forced = Read-Invocation $script:ctl @('run', $named.FullName, '--cold')
    Assert-Warm ($cold.Complete -and $cold.ExitCode -eq 37 -and $cold.ProcessId -notin $allIds -and
        $forced.ProcessId -notin $allIds -and ((Get-DesktopStatus).ReadyPids -join '/') -eq ($table.ReadyPids -join '/')) 'explicit cold requests'

    Assert-GroupUse (Read-Invocation $named.FullName) $secondary Result
    Assert-GroupUse (Read-Invocation $warm.FullName) $default Result
    $secondary = Wait-SlotCapacity pwsh -Group lab-a
    Assert-GroupUse (Invoke-Starter $warm.FullName -Group lab-a -StandardInput '') $secondary Invoke
    $default = Wait-SlotCapacity pwsh -Group 1
    Assert-GroupUse (Invoke-Starter $plain.FullName -Prewarm -StandardInput '') $default Invoke
    $secondary = Wait-SlotCapacity pwsh -Group lab-a
    Assert-GroupUse (Read-Invocation $script:ctl @('run', $plain.FullName, '--group', 'lab-a')) $secondary Manager
    $default = Wait-SlotCapacity pwsh -Group 1
    Assert-GroupUse (Read-Invocation $enabled.FullName) $default Result
    Assert-Warm ((Wait-SlotCapacity powershell -Group 1).ReadyPids -eq $legacy.ReadyPids) 'unrelated engine unchanged'
    Assert-Warm ((Get-Starter $warm).Group -eq '1' -and !(Get-Starter $plain).Prewarm) 'per-invocation choices unchanged on disk'
} finally {
    Stop-DesktopPool
}

$last = Read-Invocation $named.FullName
$calls = [IO.File]::ReadAllText($env:GROUP_LEDGER).Split(',', [StringSplitOptions]::RemoveEmptyEntries)
Assert-Warm ($calls.Count -eq 13 -and $calls[0] -eq $first.ProcessId -and $calls[-1] -eq $last.ProcessId) 'each requested operation ran exactly once'
Assert-Warm (![IO.Directory]::GetDirectories($env:TEMP, 'PwshPushpin-*').Length) 'session cleanup'
"PASS group policy, fallback and explicit manager dispatch $script:checks"
