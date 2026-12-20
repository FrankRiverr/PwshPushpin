param([string]$Path)

$ErrorActionPreference = 'Stop'
[Console]::WriteLine('PS Trial> ')
$watch = [Diagnostics.Stopwatch]::StartNew()
& $Path
$code = $LASTEXITCODE
$watch.Stop()
[Console]::WriteLine("RETURNED_$code $($watch.ElapsedMilliseconds)ms")
Start-Sleep -Seconds 2
