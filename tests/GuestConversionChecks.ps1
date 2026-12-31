$policies = [ordered]@{
    Admin = @{ RunAsAdministrator = $true }
    Profile = @{ LoadProfile = $true }
    Current = @{ WindowMode = 'Current' }
    Console = @{ CreateWindow = $true }
    Retained = @{ CreateWindow = $true; KeepOpen = $true }
    Window = @{ WindowMode = 'NewWindow' }
    Objects = @{ OutputMode = 'Object' }
}

function Test-Policies {
    foreach ($key in $policies.Keys) {
        $inputFile = "$data\$key.exe"
        $outputFile = "$data\$key-test.exe"
        $info = Get-Starter $inputFile
        Assert-Guest ($info.PrewarmRestriction -and !$info.Prewarm) "Missing $key restriction."
        if ($key -eq 'Admin') {
            Assert-Refusal { Set-Starter $inputFile -Prewarm -OutputFile $outputFile } 'administrator prewarm'
            Assert-Guest (![IO.File]::Exists($outputFile)) 'Elevation error left a file.'
            continue
        }

        $alerts = $null
        $saved = Set-Starter $inputFile -Prewarm -OutputFile $outputFile -WarningVariable alerts -WarningAction SilentlyContinue
        $after = Get-Starter $saved
        Assert-Guest ($alerts.Count -gt 0 -and $after.Prewarm -and $after.PrewarmRestriction -ceq $info.PrewarmRestriction -and
            $after.WindowMode -eq $info.WindowMode -and $after.KeepOpen -eq $info.KeepOpen -and
            $after.OutputMode -eq $info.OutputMode -and $after.LoadProfile -eq $info.LoadProfile) "Lost $key policy."
    }

    'PASS all seven original policy restrictions were diagnosed without running a task.'
}

function Test-Copy {
    param($Case)

    $inputFile = "$data\$($Case.Name).exe"
    $warm = "$data\$($Case.Name)-warm.exe"
    $start = Get-Starter $inputFile
    Assert-Guest ($start.RuntimeCatalog -eq 'Published' -and $start.RuntimeId -ceq $Case.Image -and
        $start.TaskId -ceq $Case.ScriptId -and $start.BaseDigest -ceq $Case.Hash -and
        !$start.Prewarm -and !$start.DecoratorId -and !$start.PrewarmRestriction) "Unexpected source $inputFile."

    foreach ($variant in 'warm', 'plain', 'current') {
        $next = "$data\$($Case.Name)-$variant.exe"
        $watch = [Diagnostics.Stopwatch]::StartNew()
        if ($variant -eq 'warm') {
            $saved = Set-Starter $inputFile -Prewarm -OutputFile $next
        } elseif ($variant -eq 'plain') {
            $saved = Set-Starter $warm -Prewarm:$false -OutputFile $next
        } else {
            $saved = Set-Starter $warm -Prewarm:$false -UpdateRuntime -OutputFile $next
        }

        $watch.Stop()
        $state = Get-Starter $saved
        $decorated = $variant -eq 'warm'
        $updated = $variant -eq 'current'
        Assert-Guest ($state.Prewarm -eq $decorated -and [bool]$state.DecoratorId -eq $decorated -and
            [bool]$state.DecoratorTemplate -eq $decorated -and ($state.TaskId -cne $Case.ScriptId) -eq $updated -and
            ($state.RuntimeId -cne $Case.Image) -eq $updated -and
            ($state.RuntimeCatalog -eq 'Current') -eq $updated) "Incorrect launcher $next."

        if ($decorated) {
            Assert-Guest ($state.Group -ceq '1' -and $state.BaseDigest -ceq $Case.Hash -and
                $state.LauncherTemplate -ceq $start.LauncherTemplate) "Base changed during decoration $next."
        } elseif ($updated) {
            Assert-Guest ($state.BaseDigest -cne $Case.Hash -and $state.BaseDigest -ceq
                (Get-FileHash -LiteralPath $saved.FullName).Hash) "Runtime was not updated $next."
        } else {
            Assert-Guest ($state.BaseDigest -ceq $Case.Hash -and (Get-FileHash -LiteralPath $saved.FullName).Hash -ceq
                $Case.Hash) "Byte-for-byte restoration failed $next."
        }

        $expectedStorage = if ($updated) { 'Container' } else { $Case.Storage }
        Assert-Guest ($state.TaskStorage -ceq $expectedStorage) "Expected $expectedStorage in $next, got $($state.TaskStorage)."
        Assert-Guest ($state.Engine -ceq $Case.Engine -and $state.WorkingDirectory -ceq $Case.Work -and
            $state.OutputMode -eq $Case.Mode -and $state.SnapshotRequest -eq $Case.Tier -and
            $state.WindowMode -eq $start.WindowMode -and $state.VariableCount -eq $start.VariableCount -and
            (Get-Starter $saved -Command) -ceq $Case.Script) "Changed content $next."

        [pscustomobject]@{
            Phase = $Phase
            Task = $Case.Name
            Storage = $Case.Storage
            Action = 'Convert'
            Variant = $variant
            Bytes = $saved.Length
            TimeMs = [Math]::Round($watch.Elapsed.TotalMilliseconds, 2)
            Worker = $null
            ReadyWorker = $null
            Hit = $null
            Code = $null
        } | Export-Csv -LiteralPath $results -Append -NoTypeInformation
    }

    Assert-Guest ((Get-FileHash -LiteralPath $inputFile).Hash -ceq $Case.Hash) 'The source changed.'
}

function Test-Replacement {
    param($Case)

    $file = "$data\replace.exe"
    $backup = "$data\original.exe"
    $warm = "$data\$($Case.Name)-warm.exe"
    $bad = "$data\bad.exe"
    Copy-Item -LiteralPath "$data\$($Case.Name).exe" -Destination $file
    $null = Set-Starter $file -Prewarm -InPlace -BackupFile $backup -WhatIf
    Assert-Guest (![IO.File]::Exists($backup) -and (Get-FileHash $file).Hash -ceq $Case.Hash) 'WhatIf wrote files.'

    $null = Set-Starter $file -Prewarm -InPlace -BackupFile $backup
    $initial = Get-Starter $file
    Assert-Guest ($initial.Prewarm -and $initial.Group -ceq '1' -and $initial.TaskId -ceq $Case.ScriptId -and
        $initial.BaseDigest -ceq $Case.Hash -and
        (Get-FileHash $backup).Hash -ceq $Case.Hash -and (Get-Starter $backup).TaskId -ceq $Case.ScriptId) 'Invalid backup.'
    $sum = (Get-FileHash $file).Hash
    $null = Set-Starter $file -InPlace -Prewarm
    Assert-Guest ((Get-FileHash $file).Hash -ceq $sum) 'Repeated in-place selection changed the image.'

    Assert-Refusal { Set-Starter $file -InPlace -Prewarm:$false -BackupFile $backup } 'a used backup'
    Assert-Refusal { Set-Starter $file -InPlace -Prewarm:$false -BackupFile $file } 'a self backup'
    Assert-Refusal { Set-Starter $file -OutputFile $backup -Prewarm:$false } 'a used destination'
    Assert-Refusal { Set-Starter $file -OutputFile $bad -Prewarm:$false -Group other } 'a disabled group'
    Assert-Refusal { Set-Starter $file -OutputFile $bad -Group '../none' } 'an invalid group'
    Assert-Refusal { Set-Starter $file -OutputFile $bad -RuntimeFrom $reference -UpdateRuntime } 'two template sources'
    Assert-Refusal { Set-Starter $file -OutputFile $bad -RuntimeFrom "$data\Admin.exe" } 'different elevation'
    Assert-Refusal { Set-Starter $file -OutputFile $bad -RuntimeFrom "$PSHOME\pwsh.exe" } 'a non-Pushpin EXE'
    $held = [IO.File]::OpenRead($file)
    try {
        Assert-Refusal { Set-Starter $file -InPlace -Prewarm:$false } 'a locked destination'
    } finally {
        $held.Dispose()
    }

    Assert-Guest ((Get-FileHash $file).Hash -ceq $sum -and (Get-FileHash $backup).Hash -ceq $Case.Hash -and
        ![IO.File]::Exists($bad)) 'A rejected update changed files.'

    $null = Set-Starter $file -InPlace -Group Lab
    $named = Get-Starter $file
    Assert-Guest ($named.TaskId -ceq $initial.TaskId -and $named.Group -ceq 'lab') 'Changing the group reissued the task.'
    $null = Set-Starter $file -InPlace -RuntimeFrom $warm
    Assert-Guest ((Get-Starter $file).Group -ceq 'lab') 'A donor changed the existing group.'
    $copy = Set-Starter $backup -OutputFile "$data\from-warm.exe" -RuntimeFrom $file
    Assert-Guest (!(Get-Starter $copy).Prewarm -and (Get-FileHash $copy).Hash -ceq $Case.Hash) 'A donor leaked its policy.'

    $null = Set-Starter $file -InPlace -Prewarm:$false
    $restored = Get-Starter $file
    Assert-Guest (!$restored.Prewarm -and $restored.RuntimeId -ceq $Case.Image -and $restored.TaskId -ceq $Case.ScriptId -and
        (Get-FileHash $file).Hash -ceq $Case.Hash -and (Get-Starter $file -Command) -ceq $Case.Script) 'Incorrect base recovery.'

    $upgrade = Set-Starter $warm -Group trial -UpdateRuntime -OutputFile "$data\upgraded.exe"
    $current = Get-Starter $upgrade
    Assert-Guest ($current.RuntimeCatalog -eq 'Current' -and $current.TaskId -cne $Case.ScriptId -and
        $current.Group -ceq 'trial' -and $current.DecoratorId -cne $initial.DecoratorId -and $current.DecoratorTemplate -like '*-Shared-Prewarm') 'Explicit base upgrade failed.'

    $i = 0
    foreach ($donor in "$data\powershell-Medium-Result.exe", $reference) {
        $target = "$data\reference-$i.exe"
        Assert-Refusal { Set-Starter $upgrade.FullName -RuntimeFrom $donor -OutputFile $target } 'a published runtime target'
        Assert-Guest (![IO.File]::Exists($target)) 'A refused downgrade created a file.'
        $i++
    }

    Assert-Guest (!(Get-ChildItem -LiteralPath $data -Force -Filter '.pushpin-*.tmp')) 'A temporary file remained.'
    'PASS exact backup and recovery, group identity, idempotence, explicit upgrade, downgrade rejection and cleanup.'
}

function Test-HiddenCommand {
    param($Case, [string]$Path)

    $prior = [IO.File]::ReadAllText($ledger)
    $lines = @(& $Path)
    $exitCode = $LASTEXITCODE
    $current = [IO.File]::ReadAllText($ledger)
    Assert-Guest ($exitCode -eq 37 -and $current.StartsWith($prior) -and
        $current.Substring($prior.Length) -match '^\d+,$') "Hidden $($Case.Name) did not execute exactly once."
    $worker = $current.Substring($prior.Length).TrimEnd(',')
    $witness = [IO.File]::ReadAllLines("$data\$($Case.Name).trace")[-1]
    Assert-Guest ($witness -ceq "$worker|$($Case.Name)") 'Hidden task did not restore the original environment.'
    Assert-Guest ($lines.Count -eq 0 -or ($lines.Count -eq 1 -and $lines[0] -ceq "$worker|$($Case.Expected)")) 'Unexpected hidden output.'
    return $lines.Count
}

function Test-ExplorerConversion {
    param($Case)

    Set-Alias -Scope Local -Name Assert-Warm -Value Assert-Guest
    . "$PSScriptRoot\DesktopShell.ps1"
    $traceFile = "$data\$($Case.Name).trace"
    if ($Case.Target -eq 'pwsh') {
        # Hold the same kind of reader used by the former live log poller.
        $file = "$data\$($Case.Name)-warm.exe"
        $previous = [IO.File]::ReadAllText($ledger)
        $before = Read-Slot $Case.Target
        $reader = [IO.File]::OpenText($traceFile)
        try {
            $dispatch.ShellExecute($file)
            $timer = [Diagnostics.Stopwatch]::StartNew()
            do {
                [Threading.Thread]::Sleep(80)
                $after = Read-Slot $Case.Target
            } while ($after.Hits -eq $before.Hits -and $timer.Elapsed.TotalSeconds -lt 15)
        } finally {
            $reader.Dispose()
        }

        Assert-Guest ($after.Origin -eq 'explorer' -and $after.LastWorker -eq $before.Worker -and
            [int]$after.Hits -eq [int]$before.Hits + 1 -and $after.Outcome -eq '1' -and
            [IO.File]::ReadAllText($ledger) -ceq $previous) 'Expected a single failed write with the witness locked.'
        'PASS deliberate reader conflict reproduced exit 1 and no append after a confirmed Explorer handoff.'
    }

    foreach ($variant in 'warm', 'plain') {
        $previous = [IO.File]::ReadAllText($ledger)
        $count = [IO.File]::ReadAllLines($traceFile).Length
        $before = Read-Slot $Case.Target
        $run = Invoke-ExplorerFile "$data\$($Case.Name)-$variant.exe" $traceFile ($count + 1)
        $after = Read-Slot $Case.Target
        Assert-Guest ($run.Value -ceq $Case.Name -and [IO.File]::ReadAllText($ledger) -ceq "$previous$($run.Worker),") 'Unexpected Explorer task.'

        if ($variant -eq 'warm') {
            Assert-Guest ($run.Worker -eq $before.Worker -and $after.LastWorker -eq $run.Worker -and
                $after.Client -eq $run.Launcher -and $after.Origin -eq 'explorer' -and $after.Parent -in $existing -and
                [int]$after.Hits -eq [int]$before.Hits + 1) 'Explorer did not use the same standby.'
        } else {
            Assert-Guest ($run.Worker -ne $before.Worker -and $after.Worker -eq $before.Worker -and
                $after.Hits -eq $before.Hits) 'Explorer used a slot after rollback.'
        }

        "PASS Explorer $($Case.Target) $variant worker $($run.Worker), ready $($before.Worker), exit $($run.ExitCode)."
    }
}
