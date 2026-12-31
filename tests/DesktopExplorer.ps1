param([Parameter(Mandatory)][string]$Root, [switch]$Repeat)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

. "$PSScriptRoot\DesktopShell.ps1"

$cases = foreach ($engine in 'pwsh', 'powershell') {
    foreach ($mode in 'Hidden', 'Auto') {
        $name = "pin-$engine-$mode"
        $env:PIN_WITNESS = "$Root\$name.txt"
        $env:PIN_VALUE = "recorded-$engine-$mode"
        $output = if ($mode -eq 'Hidden') { 'Result' } else { 'Command' }
        $task = New-Starter -Prewarm {
            $io = "$([Console]::IsInputRedirected)/$([Console]::IsOutputRedirected)/$([Console]::IsErrorRedirected)"
            $mark = "$env:PIN_VALUE/$($PSVersionTable.PSEdition)/$io/$([IO.Path]::GetFileName($PWD.Path))"
            [IO.File]::AppendAllText($env:PIN_WITNESS, "$PID|$mark" + [Environment]::NewLine)
            [Threading.Thread]::Sleep(120)
            exit 37
        } -Engine $engine -WindowMode $mode -OutputMode $output -Snapshot Light -OutputFile ".\$name.exe"

        [pscustomobject]@{ Name = $name; Engine = $engine; File = $env:PIN_WITNESS; Path = $task.FullName; Mode = $mode }
    }
}

$baseline = @{}
$table = if ($Repeat) { "$Root\explorer-repeat.csv" } else { "$Root\explorer.csv" }
$env:PIN_VALUE = 'not-the-recording'
try {
    foreach ($phase in 'cold', 'shared') {
        if ($phase -eq 'shared') {
            Start-DesktopPool
        }

        $sequence = if ($Repeat -and $phase -eq 'shared') { $cases * 6 } else { $cases }
        $order = 0
        foreach ($case in $sequence) {
            $order++
            $slot = if ($script:controller) { Wait-DesktopReady $case.Engine }
            $expected = if ($slot) { 2 + [int][math]::Floor(($order - 1) / $cases.Count) } else { 1 }
            $run = Invoke-ExplorerFile $case.Path $case.File $expected
            "$phase $($case.Name) recorded $($slot.Worker) observed $($run.Worker) $($run.Value)"
            if ($slot) {
                $after = Assert-DesktopHit $slot $run.Worker 37 'Command' 'explorer'
                Assert-Warm ([int]$after.Parent -in $existing -and [int]$after.Client -eq $run.Launcher) "desktop Explorer parent $($after.Parent)"
            } else {
                $baseline[$case.Name] = $run.Value
            }

            $same = $baseline[$case.Name] -ceq $run.Value
            [pscustomobject]@{
                Phase = $phase; Order = $order; Case = $case.Name; Engine = $case.Engine; Controller = $slot.Controller
                Reserved = $slot.Worker; Worker = $run.Worker; Parent = $after.Parent; Origin = $after.Origin
                Handles = $after.Handles; Outcome = $after.Outcome; Value = $run.Value; Same = $same
                WitnessMs = $run.WitnessMs; Launcher = $run.Launcher; ExitCode = $run.ExitCode
                DispatchMs = $run.DispatchMs; SeenMs = $run.SeenMs
            } | Export-Csv $table -Append -NoTypeInformation
            Assert-Warm ($run.Value -clike "recorded-$($case.Engine)-$($case.Mode)/*/任务 dir") 'recorded Explorer environment'
        }
    }
} finally {
    Stop-DesktopPool
}

$diff = @(Import-Csv $table | Where-Object Same -ne True)
Assert-Warm (!$diff.Count) "Explorer standard streams $($diff.Case -join ',')"
"PASS Explorer $script:checks"
