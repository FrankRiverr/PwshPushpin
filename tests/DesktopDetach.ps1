param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root
. "$PSScriptRoot\DesktopShell.ps1"
Initialize-DesktopTerminal

$jobs = @{}
foreach ($engine in 'pwsh', 'powershell') {
    $env:DETACH_LOG = "$Root\$engine.log"
    $env:DETACH_MARK = $engine
    $jobs[$engine] = New-Starter -Prewarm {
        [IO.File]::AppendAllText($env:DETACH_LOG, "$PID|$env:DETACH_MARK" + [Environment]::NewLine)
        [Threading.Thread]::Sleep(180)
        "PIN-$env:DETACH_MARK"
        exit 37
    } -Engine $engine -Snapshot Light -OutputFile ".\$engine-Command.exe"
}

$run = 0
foreach ($shell in $script:coreExe, $script:desktopExe) {
    try {
        $run++
        $creator = [IO.Path]::GetFileNameWithoutExtension($shell)
        $other = if ($creator -eq 'pwsh') { $script:desktopExe } else { $script:coreExe }
        $source = [IO.Path]::GetFileNameWithoutExtension($other)
        $arguments = '-NoLogo -NoProfile -File "' + $PSScriptRoot + '\DesktopStartClient.ps1" "' + $Root + '" "' + $script:coreExe + '" -Hold'
        $opening = [TerminalPlan]::new([string[]]@('CLOSE_CREATOR'), [string[]]@(''), 15000)
        $screen = $opening.Start($shell, $arguments, $PWD.Path, $false)
        Assert-Warm (!$opening.Failure -and !$screen.Error -and $screen.Output -match 'CLOSE_CREATOR-(\d+)') 'controller started in a real pseudoconsole'
        $closed = [int]$Matches[1]
        $initial = @(Import-Csv "$Root\from-$closed.csv")
        $owner = [Diagnostics.Process]::GetProcessById([int]$initial[0].Controller)
        Assert-Warm ($owner.MainModule.FileName -eq $script:ctl) 'test controller identity'
        $script:controller = $owner
        Assert-Warm (!(Get-Process -Id $closed -ErrorAction SilentlyContinue) -and
            ![IO.File]::Exists("$Root\ended-$closed")) 'creator closed before normal exit'

        foreach ($row in $initial) {
            $engine = $row.Engine
            $log = "$Root\$engine.log"
            $witness = Invoke-ExplorerFile $jobs[$engine].FullName $log (2 * $run - 1)
            $first = Assert-DesktopHit $row $witness.Worker 37 'Command' 'explorer'
            Assert-Warm ($first.Parent -in $existing -and $first.Client -eq $witness.Launcher) 'Explorer used the surviving worker'
            $label = "mixed-closed-$creator-$engine"
            $arguments = '-NoLogo -NoProfile -File "' + $PSScriptRoot + '\DesktopClient.ps1" "' + $Root + '" ' + $engine + ' Command ' + $label
            $second = [TerminalPlan]::new([string[]]@('DESKTOP_DONE'), [string[]]@(''), 15000)
            $screen = $second.Start($other, $arguments, $PWD.Path, $false)
            Assert-Warm (!$second.Failure -and !$screen.Error -and $screen.Output.Contains("PIN-$engine")) 'second window produced output'
            $client = [IO.File]::ReadAllText("$Root\$label.json") | ConvertFrom-Json
            $lines = [IO.File]::ReadAllLines($log)
            $actual, $marker = $lines[-1].Split('|')
            $next = Assert-DesktopHit $first $actual 37 'Command' $source
            Assert-Warm ($lines.Count -eq 2 * $run -and $marker -ceq $engine -and $client.Expected -eq $first.Worker -and
                $client.Caller -eq $next.Parent -and $client.Controller -eq $owner.Id -and $client.Code -eq 37) 'one effect from each new entry'
            [pscustomobject]@{
                Creator = $creator; Closed = $closed; Controller = $owner.Id; Target = $engine
                BeforeClose = $row.Worker; ExplorerWorker = $witness.Worker; ExplorerParent = $first.Parent
                Next = $first.Worker; NewShell = $source; Caller = $client.Caller; Actual = $actual; Status = $client.Code
            } | Export-Csv "$Root\desktop-detach.csv" -NoTypeInformation -Append
        }
    } finally {
        if (!$script:controller) {
            $response = & $script:ctl status 2>$null
            if (!$LASTEXITCODE) {
                $entry = $response | ConvertFrom-Csv | Select-Object -First 1
                $candidate = [Diagnostics.Process]::GetProcessById([int]$entry.Controller)
                if ($candidate.MainModule.FileName -eq $script:ctl) {
                    $script:controller = $candidate
                } else {
                    $candidate.Dispose()
                }
            }
        }

        Stop-DesktopPool
    }
}

"PASS controller survives pseudoconsole teardown $script:checks"
