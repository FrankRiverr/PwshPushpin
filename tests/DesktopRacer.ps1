param([string]$Root, [string]$Id, [int]$Round)
$ErrorActionPreference = 'Stop'
$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$exe = "$Root\任务 dir\$Id.exe"
$gate = "$Root\round-$Round"
$info = [Diagnostics.ProcessStartInfo]::new($exe)
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
$info.RedirectStandardInput = $info.RedirectStandardOutput = $info.RedirectStandardError = $true
[IO.File]::WriteAllText("$gate.$Id", [string]$PID)
$deadline = [DateTime]::UtcNow.AddSeconds(20)
while (![IO.File]::Exists($gate)) {
    if ([DateTime]::UtcNow -gt $deadline) {
        throw 'Race gate timed out.'
    }

    [Threading.Thread]::Sleep(2)
}

$p = [Diagnostics.Process]::Start($info)
try {
    $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (!$p.WaitForExit(15000) -or !$out.Wait(3000) -or !$err.Wait(3000) -or $err.Result) {
        throw 'Contestant failed.'
    }

    $result = [Management.Automation.PSSerializer]::Deserialize(($out.Result -replace '^#< CLIXML\r?\n', ''))
    $line = "$PID,$($p.Id),$($result.ProcessId),$($result.Output[0]),$($p.ExitCode),$($result.ExitCode),$($result.Complete)"
    [IO.File]::WriteAllText("$gate.$Id.out", $line)
} finally {
    $p.Dispose()
}
