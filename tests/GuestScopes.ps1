#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedComputer,
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)]
    [ValidateSet('Standard', 'Elevated', 'Demand', 'Boundaries', 'CheckStandard', 'ElevatedOnly', 'StandardMiss', 'Finish', 'Removed')]
    [string]$Phase
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
$raised = $Phase -in 'Elevated','Demand','Boundaries','ElevatedOnly','Finish'
Confirm-GuestEnvironment $ExpectedComputer $raised
$session = [Diagnostics.Process]::GetCurrentProcess().SessionId
Assert-Guest ($session -gt 0) 'Use both halves of one interactive Windows sign-in.'
$scope = if ($raised) { 'Elevated' } else { 'Standard' }
$account = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$engines = 'pwsh','powershell'
$location = Get-Item -LiteralPath $Root
Assert-Guest ($location.PSIsContainer -and !$location.LinkType) 'Choose a dedicated local test directory.'
Set-Location -LiteralPath $location.FullName
if ($Phase -ne 'Removed') {
    $manager = Get-Starter -Manager
    Assert-Guest ($manager.StartsWith("$env:ProgramFiles\PowerShell\Modules\PwshPushpin\", [StringComparison]::OrdinalIgnoreCase)) 'Use the machine MSI.'
}

function Read-Pools {
    param([switch]$Current, [switch]$Absent)

    $options = @(if ($Current) { '--scope','current' })
    $report = & $manager status @options 2>$null
    if ($Absent) {
        Assert-Guest ($LASTEXITCODE -eq 3 -and !$report) "Unexpected $scope controller."
        return
    }

    Assert-Guest ($LASTEXITCODE -eq 0 -and $report) "Expected a visible controller for $scope, received $LASTEXITCODE."
    $report | ConvertFrom-Csv
}

function Wait-Workers {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $rows = @(Read-Pools -Current)
        if ($rows.Count -eq 2 -and !($rows | Where-Object { $_.State -ne 'Ready' -or $_.Scope -ne $scope })) {
            return $rows
        }

        Start-Sleep -Milliseconds 150
    } while ($clock.Elapsed.TotalSeconds -lt 25)

    throw "Not ready in $scope. $($rows | Select-Object Scope,Engine,State,Miss,Starts | ConvertTo-Json -Compress)"
}

function Start-Workers {
    $rows = @(& $manager start both | ConvertFrom-Csv)
    if ($LASTEXITCODE -ne 0) {
        throw "Cannot start $scope. $($rows | Select-Object Scope,Engine,State,Miss | ConvertTo-Json -Compress)"
    }

    Assert-Guest ($rows.Count -eq 2 -and !($rows | Where-Object Scope -ne $scope)) 'Startup returned another scope.'
    if ($raised) {
        Assert-Guest (!($rows | Where-Object { [int]$_.IdleSeconds -le 0 })) 'Elevated idle expiry is missing.'
    }

    $active = @(Wait-Workers)
    $same = @(& $manager start both | ConvertFrom-Csv)
    Assert-Guest (!$LASTEXITCODE -and $same.Count -eq $active.Count -and
        !(Compare-Object $active $same -Property Scope,Engine,Controller,Worker,Hits)) 'Repeated startup changed a ready pool.'

    $null = & $manager start powershell 2>$null
    Assert-Guest ($LASTEXITCODE -eq 1) 'Conflicting startup silently changed the active configuration.'
    $after = @(Read-Pools -Current)
    Assert-Guest (!(Compare-Object $active $after -Property Scope,Engine,Controller,Worker,Hits)) 'Failed startup changed active workers.'
}

function Stop-Workers {
    $rows = @(Read-Pools -Current)
    $id = [int]$rows[0].Controller
    $null = & $manager stop
    Assert-Guest (!$LASTEXITCODE) "Stop refused in $scope."
    $owner = Get-Process -Id $id -ErrorAction SilentlyContinue
    if ($owner) {
        Assert-Guest ($owner.WaitForExit(20000)) 'Controller did not drain.'
    }

    Read-Pools -Absent -Current
}

function Test-Probe {
    param([string]$Engine, [switch]$Hit, [switch]$ForceCold, [switch]$ViaManager, [switch]$ViaModule)

    $path = Join-Path $Root "same-$Engine.exe"
    if ($Hit -or $ForceCold) {
        $before = Wait-Workers | Where-Object Engine -eq $Engine
    }

    $counter = Join-Path $Root "count-$Engine.txt"
    $beforeLog = if ([IO.File]::Exists($counter)) { [IO.File]::ReadAllText($counter) } else { '' }
    if ($ViaModule) {
        $result = Invoke-Starter $path -StandardInput ''
    } elseif ($ViaManager -or $ForceCold) {
        $flags = @(if ($ForceCold) { '--cold' })
        $result = & $manager run $path @flags
    } else {
        $result = & $path
    }

    $code = $LASTEXITCODE
    $edition = if ($Engine -eq 'pwsh') { 'Core' } else { 'Desktop' }
    Assert-Guest ($code -eq 37 -and $result.Complete -and $result.ExitCode -eq 37 -and
        $result.Output.Count -eq 5 -and $result.Output[0] -eq $raised -and $result.Output[1] -eq $session -and
        $result.Output[2] -ceq $account -and $result.Output[3] -ceq $edition -and $result.Output[4] -ceq "路径/$Engine") "Wrong result or token in $scope/$Engine. Exit $code."
    Assert-Guest ([IO.File]::ReadAllText($counter) -ceq "$beforeLog$($result.ProcessId),") 'The saved task did not execute exactly once.'
    if ($Hit -or $ForceCold) {
        $after = Read-Pools -Current | Where-Object Engine -eq $Engine
        if ($Hit) {
            Assert-Guest ($before.Worker -eq $result.ProcessId -and $after.LastWorker -eq $before.Worker -and
                [long]$after.Hits -eq 1 + [long]$before.Hits) "Miss in $scope/$Engine. Expected $($before.Worker), got $($result.ProcessId), $($after.Miss)."
        } else {
            Assert-Guest ($before.Worker -ne $result.ProcessId -and $before.Worker -eq $after.Worker -and
                $after.Hits -eq $before.Hits) 'Forced cold dispatch used a standby.'
        }
    }

    "$scope $Engine pid=$($result.ProcessId) hit=$([bool]$Hit) viaManager=$([bool]$ViaManager) viaModule=$([bool]$ViaModule) cold=$([bool]$ForceCold) code=$code"
}

function Test-StandardVisible {
    $rows = @(Read-Pools)
    Assert-Guest ($rows.Count -eq 2 -and !($rows | Where-Object Scope -ne 'Standard')) 'Only the standard controller should be visible.'
    $rows | Sort-Object Engine | ForEach-Object { "$($_.Engine)|$($_.Controller)|$($_.Worker)|$($_.Hits)" }
}

switch ($Phase) {
    'Standard' {
        Read-Pools -Absent
        $null = & $manager status --scope elevated 2>$null
        Assert-Guest ($LASTEXITCODE -eq 1) 'An explicit elevated scope was accepted.'
        Copy-Item -LiteralPath "$PSHOME\pwsh.exe" -Destination "$Root\pwsh.exe"
        @{ groups = @(@{ id = '1'; pwsh = 1 }) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath "$Root\user.json"
        $null = & $manager on-demand enable 2>$null
        Assert-Guest ($LASTEXITCODE -eq 1) 'An ordinary desktop changed elevated startup.'
        foreach ($engine in $engines) {
            $env:PUSHPIN_SCOPE_FIXTURE = "路径/$engine"
            $env:PUSHPIN_SCOPE_LOG = "$Root\count-$engine.txt"
            $null = New-Starter {
                [IO.File]::AppendAllText($env:PUSHPIN_SCOPE_LOG, "$PID,")
                $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
                try {
                    $caller = [Security.Principal.WindowsPrincipal]::new($identity)
                    $caller.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
                    [Diagnostics.Process]::GetCurrentProcess().SessionId
                    $identity.User.Value
                    $PSVersionTable.PSEdition
                    $env:PUSHPIN_SCOPE_FIXTURE
                } finally {
                    $identity.Dispose()
                }

                exit 37
            } -Prewarm -Engine $engine -Snapshot Light -OutputMode Result -OutputFile ".\same-$engine.exe"
        }

        Start-Workers
        foreach ($engine in $engines) {
            Test-Probe $engine -Hit
        }

        $null = Wait-Workers
    }

    'Elevated' {
        Read-Pools -Current -Absent
        $standard = @(Test-StandardVisible)
        $null = & $manager stop 2>$null
        Assert-Guest ($LASTEXITCODE -eq 3) 'An elevated stop reached the paired controller.'
        foreach ($engine in $engines) {
            Test-Probe $engine
        }

        Start-Workers
        $visible = @(Read-Pools)
        Assert-Guest ($visible.Count -eq 4 -and @($visible | Group-Object Scope).Count -eq 2 -and
            @($visible | Group-Object Controller).Count -eq 2) 'Expected two independent controllers and four pools.'
        foreach ($engine in $engines) {
            Test-Probe $engine -Hit
            Test-Probe $engine -Hit -ViaManager
            Test-Probe $engine -Hit -ViaModule
            Test-Probe $engine -ForceCold
        }

        Stop-Workers
        $after = @(Test-StandardVisible)
        Assert-Guest (!(Compare-Object $standard $after)) 'Viewing or running elevated tasks changed standard workers.'
    }

    'Demand' {
        $standard = @(Test-StandardVisible)
        $config = & $manager config-path
        $parent = Split-Path -Parent $config
        $product = Join-Path $env:ProgramFiles 'PwshPushpin'
        Assert-Guest ($config -eq "$product\$account\prewarm.json" -and !(Test-Path -LiteralPath $product)) 'Use a clean elevated configuration root.'
        $null = New-Item -Path $parent -ItemType Directory -Force
        try {
            $body = @{ idleSeconds = 5; groups = @(@{ id = '1'; pwsh = 1; powershell = 1 }) }
            $body | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $config -Encoding utf8NoBOM
            Assert-Guest ((& $manager on-demand status) -ceq 'Disabled') 'Demand should be disabled by default.'
            Assert-Guest ((& $manager on-demand enable) -ceq 'Enabled') 'Unable to enable demand startup.'
            Read-Pools -Current -Absent
            $cold = Invoke-Starter "$Root\same-pwsh.exe" -Prewarm:$false -StandardInput ''
            Assert-Guest ($LASTEXITCODE -eq 37 -and $cold.Complete -and $cold.Output[0]) 'Explicit module fallback failed.'
            Read-Pools -Current -Absent
            $selected = & $manager run "$Root\same-pwsh.exe" --cold
            Assert-Guest ($LASTEXITCODE -eq 37 -and $selected.Complete -and $selected.Output[0]) 'Forced cold task failed.'
            Read-Pools -Current -Absent

            foreach ($engine in $engines) {
                Test-Probe $engine
                $watch = [Diagnostics.Stopwatch]::StartNew()
                do {
                    $null = & $manager status --scope current 2>$null
                    if (!$LASTEXITCODE) {
                        break
                    }

                    Start-Sleep -Milliseconds 150
                } while ($watch.Elapsed.TotalSeconds -lt 10)

                $initial = @(Wait-Workers)
                Assert-Guest (!($initial | Where-Object { $_.Hits -ne '0' -or $_.IdleSeconds -ne '5' })) 'The first cold task was replayed or used the wrong configuration.'
                $owner = Get-Process -Id ([int]$initial[0].Controller)
                Test-Probe $engine -Hit
                Test-Probe $engine -Hit -ViaModule
                $null = Wait-Workers
                if ($engine -eq 'pwsh') {
                    $clock = [Diagnostics.Stopwatch]::StartNew()
                    while (!$owner.HasExited -and $clock.Elapsed.TotalSeconds -lt 18) {
                        $null = & $manager status --scope current 2>$null
                        Start-Sleep -Milliseconds 250
                    }

                    Assert-Guest ($owner.HasExited -and $clock.Elapsed.TotalSeconds -ge 3) 'Status extended or prematurely ended the idle timeout.'
                    "Idle controller exited after $([math]::Round($clock.Elapsed.TotalSeconds,1))s including polling."
                    Read-Pools -Current -Absent
                } else {
                    Assert-Guest ((& $manager on-demand disable) -ceq 'Disabled') 'Could not disable demand startup.'
                    Stop-Workers
                    Test-Probe $engine
                    Read-Pools -Current -Absent
                }
            }

            Assert-Guest (!(Compare-Object $standard @(Test-StandardVisible))) 'Demand startup affected standard workers.'
        } finally {
            if (Test-Path -LiteralPath $config -PathType Leaf) {
                Remove-Item -LiteralPath $config
            }

            [IO.Directory]::Delete($parent, $false)
            [IO.Directory]::Delete($product, $false)
        }
    }

    'Boundaries' {
        Read-Pools -Current -Absent
        $standard = @(Test-StandardVisible)
        $null = & $manager validate pwsh --fresh 2>$null
        Assert-Guest ($LASTEXITCODE -eq 1) 'Elevated standby accepted a fresh user environment.'
        $null = & $manager start --config "$Root\user.json" 2>$null
        Assert-Guest ($LASTEXITCODE -eq 1) 'Elevated standby accepted a user configuration.'
        $null = & $manager validate pwsh 60 "$Root\pwsh.exe" 2>$null
        Assert-Guest ($LASTEXITCODE -eq 1) 'Elevated standby accepted a user engine.'

        $config = & $manager config-path
        $parent = Split-Path -Parent $config
        $product = Join-Path $env:ProgramFiles 'PwshPushpin'
        Assert-Guest ($config -eq "$product\$account\prewarm.json" -and !(Test-Path -LiteralPath $product)) 'Use a clean configuration root.'
        $null = New-Item -Path $parent -ItemType Directory -Force
        try {
            $group = @{ id = 'editor'; pwsh = 1; terminal = @{} }
            $body = @{ groups = @($group); terminalGroup = 'editor' }
            foreach ($case in @{ prepareInput = $true }, @{ preset = 'example.psd1' }) {
                $group.terminal = $case
                $body | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $config -Encoding utf8NoBOM
                $null = & $manager validate 2>$null
                Assert-Guest ($LASTEXITCODE -eq 1) 'Unexpected elevated preload.'
            }

            $group.terminal = @{}
            $group.environment = 'windows'
            $body | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $config -Encoding utf8NoBOM
            $null = & $manager validate 2>$null
            Assert-Guest ($LASTEXITCODE -eq 1) 'An elevated terminal accepted a fresh user environment.'

            $group.environment = 'inherit'
            $body | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $config -Encoding utf8NoBOM
            $access = Get-Acl -LiteralPath $config
            $access.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                [Security.Principal.SecurityIdentifier]::new($account), 'WriteData', 'Allow'))
            Set-Acl -LiteralPath $config -AclObject $access
            $null = & $manager validate 2>$null
            Assert-Guest ($LASTEXITCODE -eq 1) 'Accepted a user-writable configuration in a protected folder.'
            Remove-Item -LiteralPath $config
            $body | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $config -Encoding utf8NoBOM

            Add-Type -Path "$PSScriptRoot\CleanStartupProbe.cs"
            $ready = & $manager start | ConvertFrom-Csv
            Assert-Guest (!$LASTEXITCODE -and $ready.Scope -eq 'Elevated' -and $ready.Purpose -eq 'Terminal' -and
                $ready.State -eq 'Ready' -and $ready.IdleSeconds -eq '600') 'No elevated terminal slot.'

            $command = '[Console]::WriteLine(("PSCOPE"+$PID+"_"+([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(544))); exit 37' + [char]13
            foreach ($cold in $true,$false) {
                $arguments = if ($cold) { 'terminal --cold --metrics' } else { 'terminal --metrics' }
                $probe = [CleanStartupProbe]::Interactive($manager, $arguments, $Root, $false, 17000, $command, '_True',
                    $null, $null, $null, $null, $null, $null, [IntPtr]::Zero, 9000)
                $screen = $probe.Output -replace '\e\[[0-9;?]*[a-zA-Z]', ''
                $mark = [regex]::Match($screen, 'PSCOPE(\d+)_True')
                $hit = [int](!$cold)
                $after = Read-Pools -Current
                Assert-Guest (!$probe.Error -and $probe.NaturalExit -eq 37 -and $mark.Success -and
                    ([int]$mark.Groups[1].Value -eq [int]$ready.Worker) -eq !$cold -and
                    [int]$after.TerminalHits -eq $hit) "Elevated terminal cold=$cold, exit=$($probe.NaturalExit), hits=$($after.TerminalHits), miss=$($after.Miss), $($probe.Error)"
                "Terminal hit=$hit, worker=$($mark.Groups[1].Value), first prompt $([Math]::Round($probe.FirstPromptReceivedMs, 1)) ms, exit 37."
            }

            Stop-Workers
            Assert-Guest (!(Compare-Object $standard @(Test-StandardVisible))) 'Terminal dispatch consumed a standard slot.'
        } finally {
            if (Test-Path -LiteralPath $config -PathType Leaf) {
                Remove-Item -LiteralPath $config
            }

            [IO.Directory]::Delete($parent, $false)
            [IO.Directory]::Delete($product, $false)
        }
    }

    'CheckStandard' {
        foreach ($engine in $engines) {
            Test-Probe $engine -Hit
        }

        Stop-Workers
    }

    'ElevatedOnly' {
        Read-Pools -Absent
        Start-Workers
    }

    'StandardMiss' {
        Read-Pools -Absent
        $null = & $manager stop 2>$null
        Assert-Guest ($LASTEXITCODE -eq 3) 'A standard stop reached the elevated controller.'
        foreach ($engine in $engines) {
            Test-Probe $engine
        }

        Start-Workers
        $null = Test-StandardVisible
        Stop-Workers
    }

    'Finish' {
        Assert-Guest ((& $manager on-demand enable) -ceq 'Enabled') 'Leave one consent marker for the uninstall test.'
        $rows = @(Wait-Workers)
        Assert-Guest (!($rows | Where-Object Hits -ne '0')) 'A standard caller consumed elevated workers.'
        foreach ($engine in $engines) {
            Test-Probe $engine -Hit
        }
    }

    'Removed' {
        Assert-Guest (!(Get-Process -Name Pushpin.Controller -ErrorAction SilentlyContinue)) 'Removal left a running controller.'
        foreach ($engine in $engines) {
            Test-Probe $engine
        }
    }
}

"PASS $Phase in interactive session $session."
