param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root
$null = [Reflection.Assembly]::LoadFrom("$Root\模块\PwshPushpin\Private\Launcher\Pushpin.Runtime.dll")

$env:CRASH_LEDGER = "$Root\ledger.txt"
$file = New-Starter -Prewarm {
    [IO.File]::AppendAllText($env:CRASH_LEDGER, "$PID,")
    $PID
    exit 37
} -OutputMode Result -OutputFile .\after-loss.exe

$expectedColumns = @(
    'Engine,Controller,Worker,State,Active,Starts,Hits,LastWorker,Client,Parent,Origin,Kind,Handles'
    'Outcome,Miss,TaskId,Capacity,ReadyCount,Preparing,Leased,ReadyPids,TerminalHits,Busy,Lost'
    'Failures,SourceUs,StageUs,ApplyUs,ConsoleUs,Deferred,TerminalWorker,TerminalReady,LastEditor'
    'Changes,Removals,Methods,Preset,PrepareInput,EditorSlots,Source,Group,Purpose,Spec,IdleSeconds'
    'FailureStep,FailureReason,FailureStepUs,FailureTotalUs,BindUs,DecodeUs,RestoreUs,ReadUs,UnprotectUs'
    'ParseUs,Scope'
) -join ','

foreach ($arguments in @(
    @('validate', 'both', '--slots', '0'),
    @('validate', 'both', '--config', 'unused.json'),
    @('validate', 'pwsh', '--group', 'ok', '--group', 'again'),
    @('validate', 'both', '--slots', '1,1,1'),
    @('validate', 'both', '--group', '-bad'),
    @('status', '--cold'),
    @('status', '--scope', 'elevated'),
    @('stop', '--scope', 'current'),
    @('start', '--scope', 'standard'),
    @('on-demand', 'enable'),
    @('run', $file.FullName, '--cold', '--group', '1'),
    @('terminal', '--refill-ms', '2001')
)) {
    $reply = & $script:ctl @arguments 2>&1
    Assert-Warm ($LASTEXITCODE -eq 1 -and $reply) "invalid CLI combination: $arguments"
}

$clients = foreach ($i in 1..4) {
    $start = [Diagnostics.ProcessStartInfo]::new($script:ctl)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $start.RedirectStandardError = $true
    foreach ($word in 'start', 'both', '90', $script:coreExe) {
        $start.ArgumentList.Add($word)
    }

    $process = [Diagnostics.Process]::Start($start)
    [pscustomobject]@{ Process = $process; Reply = $process.StandardOutput.ReadToEndAsync(); Details = $process.StandardError.ReadToEndAsync() }
}

$spares = @()
try {
    $first = @()
    foreach ($client in $clients) {
        $p = $client.Process
        try {
            Assert-Warm ($p.WaitForExit(16000) -and $client.Reply.Wait(1000) -and $client.Details.Wait(1000)) 'concurrent start is bounded'
            Assert-Warm (!$p.ExitCode) "start $($client.Details.Result)"
            $table = $client.Reply.Result
            $slots = @($table | ConvertFrom-Csv)
            if (!$script:controller) {
                $process = [Diagnostics.Process]::GetProcessById([int]$slots[0].Controller)
                Assert-Warm ($process.MainModule.FileName -eq $script:ctl) 'only the fixture controller can be stopped'
                $script:controller = $process
                $first = $slots
            }

            Assert-Warm (($table -split '\r?\n')[0] -ceq $expectedColumns) 'status column order'
            foreach ($slot in $slots) {
                Assert-Warm ($slot.Scope -ceq 'Standard' -and $slot.State -ceq 'Ready' -and $slot.ReadyCount -eq '1' -and
                    $slot.Worker -ceq $slot.ReadyPids -and $slot.IdleSeconds -eq '90' -and
                    $slot.Spec -cmatch '^[A-F0-9]{64}$') 'status column alignment'
            }

            Assert-Warm ($slots.Count -eq 2 -and ($slots.Worker -join '/') -eq ($first.Worker -join '/') -and
                ($slots.Controller -join '/') -eq ($first.Controller -join '/')) 'one owner and identical slots'
        } finally {
            $p.Dispose()
        }
    }

    $leases = [IO.Directory]::GetDirectories($env:TEMP, 'PwshPushpin-*')
    Assert-Warm ($leases.Count -eq 2 -and ![IO.File]::Exists($env:CRASH_LEDGER)) 'two unused standbys'
    foreach ($dir in $leases) {
        Assert-Warm ([IO.File]::Exists("$dir\Waiting.dat")) 'live lease cannot be scavenged'
    }

    foreach ($row in $first) {
        $spare = [Diagnostics.Process]::GetProcessById([int]$row.Worker)
        $null = $spare.Handle
        $spares += $spare
    }

    $own = $script:controller
    $info = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$($own.Id)" -Property ProcessId, CommandLine
    Assert-Warm ($own.MainModule.FileName -eq $script:ctl -and $info.CommandLine.Contains(' serve both ') -and
        $info.CommandLine.Contains($Root)) 'hard exit is restricted to this newly created test controller'
    $own.Kill()
    Assert-Warm ($own.WaitForExit(4000)) 'unexpected controller exit'
    foreach ($spare in $spares) {
        Assert-Warm ($spare.WaitForExit(6000) -and $spare.ExitCode -eq 125) 'idle worker exits when the private gate closes'
    }

    foreach ($dir in $leases) {
        Assert-Warm ([IO.File]::Exists("$dir\Waiting.dat")) 'abandoned slot remains until recovery'
    }

    Assert-Warm (![IO.File]::Exists($env:CRASH_LEDGER)) 'no pre-commit side effects'
    $ordinary = ConvertFrom-WarmXml (Invoke-WarmProbe $file.FullName).Out
    Assert-Warm ($ordinary.Complete -and $ordinary.ExitCode -eq 37 -and $ordinary.ProcessId -notin $first.Worker) 'no owner required'
} finally {
    foreach ($spare in $spares) {
        $spare.Dispose()
    }

    Stop-DesktopPool
}

$unrelated = [IO.Directory]::CreateDirectory((Join-Path $env:TEMP ('PwshPushpin-' + [guid]::NewGuid().ToString('N'))))
$proof = Join-Path $unrelated.FullName 'Waiting.dat'
[IO.File]::WriteAllText($proof, 'other')
try {
    Start-DesktopPool
    Assert-Warm ([IO.File]::ReadAllText($proof) -ceq 'other') 'a similar name is not evidence of ownership'
    foreach ($dir in $leases) {
        Assert-Warm (![IO.Directory]::Exists($dir)) 'restart recovers a matching abandoned reservation'
    }

    $ready = Get-DesktopStatus pwsh
    $resumed = ConvertFrom-WarmXml (Invoke-WarmProbe $file.FullName).Out
    $null = Assert-DesktopHit $ready $resumed.ProcessId 37 'Result'
    Assert-Warm ([IO.File]::ReadAllText($env:CRASH_LEDGER) -ceq "$($ordinary.ProcessId),$($resumed.ProcessId),") 'normal and resumed calls each execute once'
} finally {
    Stop-DesktopPool
}

Assert-Warm (![IO.Directory]::Exists("$env:TEMP\PwshPushpin.Reservations")) 'no separate reservation directory survives'
Assert-Warm ([IO.File]::ReadAllText($proof) -ceq 'other') 'unrelated content was preserved'
"PASS concurrent startup, controller loss and recovery $script:checks"
