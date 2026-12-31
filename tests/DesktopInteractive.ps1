param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root
Initialize-DesktopTerminal

$cases = foreach ($engine in 'pwsh', 'powershell') {
    foreach ($kind in 'Prompt', 'Current', 'Text', 'TextPipe', 'Hidden') {
        $name = "$engine-$kind"
        $env:LIVE_RECORD = "$Root\$name.log"
        $env:LIVE_KIND = $kind
        $mode = if ($kind -in 'Current', 'Hidden') { $kind } else { 'Auto' }
        $null = New-Starter -Prewarm {
            $response = switch ($env:LIVE_KIND) {
                'Prompt' { Read-Host 'PIN-LIVE' }
                'Current' { Read-Host 'PIN-LIVE' }
                'TextPipe' { [Console]::In.ReadLine() }
                default { 'marker' }
            }
            $shape = "$([Console]::IsInputRedirected)/$([Console]::IsOutputRedirected)/$([Console]::IsErrorRedirected)"
            $value = "REPLY-$response-$shape"
            [IO.File]::AppendAllText($env:LIVE_RECORD, "$PID|$value" + [Environment]::NewLine)
            $value
            cmd.exe /d /c 'exit 37'
        } -WindowMode $mode -OutputFile ".\$name.exe" -OutputMode Command -Snapshot Light -Engine $engine
        [pscustomobject]@{ Kind = $kind; Engine = $engine; Name = $name; File = $env:LIVE_RECORD }
    }
}

$reference = @{}
$failed = @()
try {
    foreach ($phase in 'ordinary', 'ready') {
        if ($phase -eq 'ready') {
            Start-DesktopPool
        }

        foreach ($case in $cases) {
            $kind = $case.Kind
            $engine = $case.Engine
            $shell = if ($engine -eq 'pwsh') { $script:desktopExe } else { $script:coreExe }
            $label = "$phase-$($case.Name)"
            $argsLine = '-NoProfile -NoLogo -File "' + $PSScriptRoot + '\DesktopClient.ps1" "' + $Root + '" ' + $engine + ' ' + $kind + ' ' + $label
            $live = $kind -in 'Prompt', 'Current'
            $waits = @('DESKTOP_DONE')
            $keys = @('')
            if ($live) {
                $waits = @('PIN-LIVE', 'DESKTOP_DONE')
                $keys = @(("alpha" + [char]13), '')
            }

            $plan = [TerminalPlan]::new([string[]]$waits, [string[]]$keys, 11000)
            $before = if ($script:controller) { Wait-DesktopReady $engine }
            $screen = $plan.Start($shell, $argsLine, $PWD.Path, $false)
            [IO.File]::WriteAllText("$Root\$label.vt", $screen.Output)
            Assert-Warm (!$plan.Failure -and !$screen.Error -and [IO.File]::Exists("$Root\$label.json")) "terminal $label $($plan.Failure)"
            $client = [IO.File]::ReadAllText("$Root\$label.json") | ConvertFrom-Json
            $rows = [IO.File]::ReadAllLines($case.File)
            Assert-Warm ($rows.Length -eq $(if ($before) { 2 } else { 1 })) "one interactive invocation $label"
            $worker, $value = $rows[-1].Split('|')
            $after = if ($script:controller) { Wait-DesktopReady $engine }
            $hit = $before -and $before.Worker -eq $worker -and $after.LastWorker -eq $worker -and
                $after.Outcome -eq '37' -and $after.Parent -eq $client.Caller
            $valid = $client.Code -eq 37 -and $client.Before -eq $client.After
            if ($live) {
                $valid = $valid -and $screen.Output.Contains('REPLY-alpha') -and $value.Contains('REPLY-alpha')
            } elseif ($kind -eq 'Hidden') {
                $valid = $valid -and !$screen.Output.Contains('REPLY-')
            } else {
                $valid = $valid -and $client.Raw -ceq $value -and ($kind -ne 'TextPipe' -or $value.Contains('hello-through-pipe'))
            }

            $terminal = $screen.Output -replace '\x1b\][^\x07]*\x07', '' -replace '\x1b\[[0-?]*[ -/]*[@-~]', ''
            $lines = ($terminal.Trim() -split '\r?\n' | ForEach-Object { $_.TrimEnd() }) -join '|'
            if ($phase -eq 'ordinary') {
                $reference[$case.Name] = $value
                $reference[$case.Name + '-display'] = $lines
                $reference[$case.Name + '-device'] = $client.Native
            } else {
                $valid = $valid -and $reference[$case.Name] -ceq $value -and $reference[$case.Name + '-display'] -ceq $lines -and
                    $reference[$case.Name + '-device'] -ceq $client.Native
                if ($kind -eq 'Current') {
                    $valid = $valid -and !$hit -and $before.Worker -eq $after.Worker
                } else {
                    $valid = $valid -and $hit
                }
            }

            [pscustomobject]@{
                Phase = $phase; Case = $case.Name; Code = $client.Code; Reserved = $before.Worker; Worker = $worker
                Hit = $hit; Value = $value; Display = $lines; Device = $client.Native; Raw = $client.Raw; Before = $client.Before; After = $client.After; Valid = $valid
            } | Export-Csv "$Root\interactive.csv" -Append -NoTypeInformation
            if (!$valid) {
                $failed += $label
            }
        }
    }
} finally {
    Stop-DesktopPool
}

Assert-Warm (!$failed.Count) "interactive cases $($failed -join ', ')"
"PASS live input, raw text and explicit current $script:checks"
