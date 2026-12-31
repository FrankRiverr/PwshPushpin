$location = [object]0
$base = [object]$null
$desktopHandle = 0
$windows = (New-Object -ComObject Shell.Application).Windows()
$desktop = $windows.FindWindowSW([ref]$location, [ref]$base, 8, [ref]$desktopHandle, 1)
$dispatch = $desktop.Document.Application
Assert-Warm ($null -ne $dispatch -and $desktopHandle -ne 0) 'desktop shell dispatch'
$existing = @([Diagnostics.Process]::GetProcessesByName('explorer').Id)

function Invoke-ExplorerFile {
    param([string]$Path, [string]$File, [int]$Expected)

    $name = [IO.Path]::GetFileNameWithoutExtension($Path)
    $observed = $null
    $calls = @()
    $firstWrite = $null
    $witness = [IO.FileInfo]::new($File)
    $startBytes = if ($witness.Exists) { $witness.Length } else { 0 }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $dispatch.ShellExecute($Path)
    $dispatched = [math]::Round($timer.Elapsed.TotalMilliseconds, 1)

    try {
        do {
            if (!$observed) {
                foreach ($p in [Diagnostics.Process]::GetProcessesByName($name)) {
                    try {
                        if ($p.MainModule.FileName -eq $Path) {
                            $null = $p.Handle
                            Assert-Warm (!$observed) 'one Explorer launcher'
                            $observed = $p
                            $opened = [math]::Round($timer.Elapsed.TotalMilliseconds, 1)
                        }
                    } catch [InvalidOperationException] {
                        continue
                    } finally {
                        if ($p -ne $observed) {
                            $p.Dispose()
                        }
                    }
                }
            }

            # A live reader can block the task's append. Observe only metadata until it exits.
            $witness.Refresh()
            if ($observed -and $witness.Exists -and $witness.Length -gt $startBytes) {
                $firstWrite = [math]::Round($timer.Elapsed.TotalMilliseconds, 1)
                break
            }

            if ($observed -and $observed.HasExited) {
                break
            }

            [Threading.Thread]::Sleep(10)
        } while ($timer.ElapsedMilliseconds -lt 15000)

        if (!$observed) {
            throw "No launcher observed for $name after a single Explorer Open. Dispatch took $dispatched ms."
        }

        $ended = $observed.WaitForExit(10000)
        $code = if ($ended) { $observed.ExitCode }
        if ($ended -and [IO.File]::Exists($File)) {
            $calls = [IO.File]::ReadAllLines($File)
            if ($null -eq $firstWrite -and $calls.Length -ge $Expected) {
                $firstWrite = [math]::Round($timer.Elapsed.TotalMilliseconds, 1)
            }
        }

        [Console]::WriteLine("Explorer job $($observed.Id) dispatch=$dispatched observed=$opened write=$firstWrite ended=$ended code=$code")
        if (!$ended -or $code -ne 37 -or $null -eq $firstWrite) {
            if ($script:controller) {
                Get-DesktopStatus | ForEach-Object { [Console]::WriteLine(($_ | ConvertTo-Json -Compress)) }
            }

            throw "Explorer launch of $name failed. PID $($observed.Id) exit $code. Observed $($calls.Count) of $Expected entries."
        }

        Assert-Warm ($calls.Length -eq $Expected) 'Explorer wrote exactly one result'
        $worker, $text = $calls[-1].Split('|')
        [pscustomobject]@{
            Worker = $worker; Value = $text; WitnessMs = $firstWrite; Launcher = $observed.Id
            DispatchMs = $dispatched; SeenMs = $opened; ExitCode = $code
        }
    } finally {
        if ($observed) {
            $observed.Dispose()
        }
    }
}
