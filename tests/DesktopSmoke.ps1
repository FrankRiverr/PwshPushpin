param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

try {
    Start-DesktopPool
    $start = @(Get-DesktopStatus)
    "Controller $($script:controller.Id), ready $($start.Worker -join ', ')"
    $duplicate = & $script:ctl start both 120 $script:coreExe | ConvertFrom-Csv
    Assert-Warm (($duplicate.Worker -join '/') -eq ($start.Worker -join '/')) 'idempotent start'
    foreach ($engine in 'pwsh', 'powershell') {
        foreach ($kind in 'Command', 'Result', 'Invoke') {
            $other = if ($engine -eq 'pwsh') { 'powershell' } else { 'pwsh' }
            $untouched = Get-DesktopStatus $other
            $slot = Wait-DesktopReady $engine
            $env:MARK = "$engine-$kind"
            $mode = if ($kind -eq 'Command') { 'Command' } else { 'Result' }
            $task = New-Starter -Prewarm {
                "$PID/$env:MARK/你好"
                cmd.exe /d /c 'exit 37'
            } -OutputFile ".\$engine-$kind.exe" -OutputMode $mode -Engine $engine
            $env:MARK = 'caller'

            if ($kind -eq 'Invoke') {
                $result = Invoke-Starter $task.FullName -StandardInput ''
                $value = [string]$result.Output
                $code = $result.ExitCode
            } else {
                $r = Invoke-WarmProbe $task.FullName
                $code = $r.Code
                $value = if ($kind -eq 'Result') {
                    [string](ConvertFrom-WarmXml $r.Out).Output
                } else {
                    $r.Out.Trim()
                }
            }

            "$engine/$kind expected $($slot.Worker) received $value status $code"
            $after = Assert-DesktopHit $slot ([int]($value.Split('/')[0])) 37 $kind
            Assert-Warm ($code -eq 37 -and $value -ceq "$($slot.Worker)/$engine-$kind/你好" -and $env:MARK -eq 'caller') "$engine $kind values"
            Assert-Warm ((Get-DesktopStatus $other).Worker -eq $untouched.Worker) "$other untouched"
            $after | Export-Csv "$Root\desktop-smoke.csv" -Append -NoTypeInformation
        }
    }
} finally {
    Stop-DesktopPool
}

Assert-Warm (@(Get-ChildItem -LiteralPath "$Root\temp" -Directory -Filter 'PwshPushpin-*').Count -eq 0) 'cleanup after stop'
"PASS desktop smoke $script:checks"
