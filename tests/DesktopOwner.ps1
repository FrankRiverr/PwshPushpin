param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

foreach ($shell in $script:coreExe, $script:desktopExe) {
    $start = [Diagnostics.ProcessStartInfo]::new($shell)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $start.RedirectStandardError = $true
    foreach ($word in '-NoLogo', '-NoProfile', '-NonInteractive', '-File', "$PSScriptRoot\DesktopStartClient.ps1", $Root, $script:coreExe) {
        $start.ArgumentList.Add($word)
    }

    $creator = [Diagnostics.Process]::Start($start)
    $exit = $creator.StandardOutput.ReadToEndAsync()
    $err = $creator.StandardError.ReadToEndAsync()
    try {
        Assert-Warm ($creator.WaitForExit(15000) -and $exit.Wait(2500) -and $err.Wait(2500)) 'unrelated output handles not retained'
        Assert-Warm (!$creator.ExitCode -and !$err.Result) "original shell exited $($err.Result)"
        $initial = @(Import-Csv "$Root\from-$($creator.Id).csv")
        $candidate = [Diagnostics.Process]::GetProcessById([int]$initial[0].Controller)
        Assert-Warm ($candidate.MainModule.FileName -eq $script:ctl) 'test controller identity'
        $script:controller = $candidate
        $current = @(Get-DesktopStatus)
        Assert-Warm ($initial.Count -eq 2 -and ($current.Worker -join '/') -eq ($initial.Worker -join '/')) 'creator exit keeps both slots'

        foreach ($row in $initial) {
            $task = New-Starter -Prewarm { $PID; exit 37 } -Engine $row.Engine -OutputMode Result -OutputFile ".\$($row.Engine)-$($creator.Id).exe"
            $r = ConvertFrom-WarmXml (Invoke-WarmProbe $task.FullName).Out
            $after = Assert-DesktopHit $row $r.ProcessId 37 'Result' 'pwsh'
            Assert-Warm ($r.Output[0] -eq [int]$row.Worker) 'surviving worker'
            [pscustomobject]@{
                Creator = [IO.Path]::GetFileNameWithoutExtension($shell); Ended = $creator.Id; Controller = $row.Controller
                Engine = $row.Engine; BeforeExit = $row.Worker; Reported = $r.ProcessId; Replacement = $after.Worker
            } | Export-Csv "$Root\lifetime.csv" -Append -NoTypeInformation
        }
    } finally {
        $creator.Dispose()
        Stop-DesktopPool
    }
}

try {
    Start-DesktopPool both 2
    $spares = @(Get-DesktopStatus | ForEach-Object { [Diagnostics.Process]::GetProcessById([int]$_.Worker) })
    Assert-Warm ($script:controller.WaitForExit(8500)) 'idle shutdown'
    foreach ($p in $spares) {
        Assert-Warm ($p.HasExited) 'expired engine'
        $p.Dispose()
    }
} finally {
    Stop-DesktopPool
}

Assert-Warm (@(Get-ChildItem -LiteralPath "$Root\temp" -Directory -Filter 'PwshPushpin-*').Count -eq 0) 'no leases left'
"PASS desktop owner $script:checks"
