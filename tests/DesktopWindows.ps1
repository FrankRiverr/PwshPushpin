param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root
Initialize-DesktopTerminal

$cases = foreach ($engine in 'pwsh', 'powershell') {
    foreach ($kind in 'Command', 'Result', 'Pipe', 'Invoke') {
        $env:TEST_WITNESS = "$Root\$engine-$kind.observed"
        $env:MARK = "$engine-$kind"
        $env:WT_SESSION = "recorded-$kind"
        $env:TEST_KIND = $kind
        $output = if ($kind -in 'Command', 'Invoke') { 'Command' } else { 'Result' }
        $null = New-Starter -Prewarm {
            $surface = "$([Console]::IsInputRedirected)/$([Console]::IsOutputRedirected)/$([Console]::IsErrorRedirected)"
            $encoding = "$([Console]::InputEncoding.CodePage)/$([Console]::OutputEncoding.CodePage)"
            $line = if ($env:TEST_KIND -eq 'Pipe') { [Console]::ReadLine() } else { 'none' }
            $text = "PIN-$env:MARK/$env:WT_SESSION/$surface/$encoding/$line"
            [IO.File]::AppendAllText($env:TEST_WITNESS, "$PID|$text" + [Environment]::NewLine)
            $text
            cmd.exe /d /c 'exit 37'
        } -OutputMode $output -OutputFile ".\$engine-$kind.exe" -Engine $engine -Snapshot Light

        foreach ($origin in 'pwsh', 'powershell') {
            if ($kind -ne 'Invoke' -or $origin -eq 'pwsh') {
                [pscustomobject]@{ Engine = $engine; Kind = $kind; Origin = $origin; File = $env:TEST_WITNESS }
            }
        }
    }
}

$baseline = @{}
$failures = @()
try {
    foreach ($phase in 'cold', 'shared') {
        if ($phase -eq 'shared') {
            Start-DesktopPool
        }

        foreach ($case in $cases) {
            $engine = $case.Engine
            $kind = $case.Kind
            $key = "$($case.Origin)-$engine-$kind"
            $label = "$phase-$key"
            $client = if ($case.Origin -eq 'pwsh') { $script:coreExe } else { $script:desktopExe }
            $argsLine = '-NoProfile -NoLogo -File "' + $PSScriptRoot + '\DesktopClient.ps1" "' + $Root + '" ' + $engine + ' ' + $kind + ' ' + $label
            $plan = [TerminalPlan]::new([string[]]@('DESKTOP_DONE'), [string[]]@(''), 10000)
            $before = if ($script:controller) { Wait-DesktopReady $engine }
            $calls = if ([IO.File]::Exists($case.File)) { [IO.File]::ReadAllLines($case.File).Length } else { 0 }
            $screen = $plan.Start($client, $argsLine, $PWD.Path, $false)
            [IO.File]::WriteAllText("$Root\$label.vt", $screen.Output)
            if ([IO.File]::Exists("$Root\$label.error")) {
                throw "$label $([IO.File]::ReadAllText("$Root\$label.error"))"
            }

            Assert-Warm (!$plan.Failure -and !$screen.Error -and [IO.File]::Exists("$Root\$label.json")) "terminal $label $($screen.Error) $($plan.Failure)"
            $r = [IO.File]::ReadAllText("$Root\$label.json") | ConvertFrom-Json
            $lines = [IO.File]::ReadAllLines($case.File)
            Assert-Warm ($lines.Length -eq $calls + 1) "$label one effect"
            $worker, $value = $lines[-1].Split('|')
            $status = if ($script:controller) { Wait-DesktopReady $engine }
            $hit = $before -and $before.Worker -eq $worker -and $status.LastWorker -eq $worker -and
                [int]$status.Hits -eq [int]$before.Hits + 1 -and $status.Outcome -eq '37' -and
                $status.Controller -eq $before.Controller -and ($kind -eq 'Invoke' -or
                ($status.Origin -eq $case.Origin -and $status.Parent -eq $r.Caller))
            $shown = if ($kind -eq 'Command') {
                $screen.Output.Contains("PIN-$engine-$kind")
            } else {
                $r.Complete -and $r.Worker -eq $worker -and $r.Value -ceq $value
            }

            if ($phase -eq 'cold') {
                $baseline[$key] = $value
                $baseline[$key + '-device'] = $r.Native
            }

            $equal = $baseline[$key] -ceq $value -and $baseline[$key + '-device'] -ceq $r.Native -and $r.Code -eq 37 -and $r.Marker -ceq "client-$($r.Caller)" -and
                $r.Before -eq $r.After -and $shown -and ($kind -ne 'Pipe' -or $value.EndsWith('/pipeline-data'))
            [pscustomobject]@{
                Phase = $phase; Case = $key; Caller = $r.Caller; Reserved = $before.Worker; Worker = $worker
                Controller = $status.Controller; Handles = $status.Handles; Miss = $status.Miss; Hit = $hit
                Outcome = $r.Code; Shown = $shown; Value = $value; Device = $r.Native; Equal = $equal; Ms = $r.Ms
            } | Export-Csv "$Root\windows.csv" -Append -NoTypeInformation
            if (!$equal -or ($phase -eq 'shared' -and !$hit)) {
                $failures += $label
                "Mismatch $label reserved=$($before.Worker) live=$worker hit=$hit shown=$shown code=$($r.Code) $value $($status.Miss)"
            }
        }
    }
} finally {
    Stop-DesktopPool
}

Assert-Warm (!$failures.Count) "terminal checks $($failures -join ', ')"
"PASS independent terminal clients $script:checks"
