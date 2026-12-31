$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

if ($env:TEMP -ne "$Root\temp" -or !$Root -or !$Root.StartsWith([IO.Path]::GetFullPath("$PSScriptRoot\..\lab\run-"))) {
    throw 'Use the isolated Run.ps1 harness.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$script:checks = 0

function Assert-Warm {
    param([bool]$Condition, [string]$Why)

    if (!$Condition) {
        throw "Failed $Why."
    }

    $script:checks++
}

function New-PublishedTask {
    param([string]$Engine, [string]$Case, [string]$OutputFile, [string]$Mode = 'Result')

    $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputFile)
    & "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -NoLogo -File "$PSScriptRoot\PublishedTask.ps1" `
        -Root $Root -Engine $Engine -Case $Case -OutputFile $path -Mode $Mode
    Assert-Warm (!$LASTEXITCODE -and [IO.File]::Exists($path)) "generate $Case with the published module"
}

function Start-WarmProbe {
    param([string]$Path, [byte[]]$Bytes, [switch]$KeepInput, [switch]$InheritInput, [string[]]$Arguments)

    $info = [Diagnostics.ProcessStartInfo]::new($Path)
    foreach ($argument in $Arguments) {
        $info.ArgumentList.Add($argument)
    }

    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.RedirectStandardInput = !$InheritInput
    $info.WorkingDirectory = $PWD.Path

    $output = [IO.MemoryStream]::new()
    $errors = [IO.MemoryStream]::new()
    $startTicks = [Diagnostics.Stopwatch]::GetTimestamp()
    $child = [Diagnostics.Process]::Start($info)
    $stdout = $child.StandardOutput.BaseStream.CopyToAsync($output)
    $stderr = $child.StandardError.BaseStream.CopyToAsync($errors)
    $stdin = $null
    if (!$InheritInput -and !$KeepInput) {
        if ($Bytes.Length -gt 0) {
            $stdin = $child.StandardInput.BaseStream.WriteAsync($Bytes, 0, $Bytes.Length)
        } else {
            $child.StandardInput.Close()
        }
    }

    [pscustomobject]@{
        Process = $child
        StartTicks = $startTicks
        Output = $output
        Errors = $errors
        Stdout = $stdout
        Stderr = $stderr
        Stdin = $stdin
    }
}

function Receive-WarmProbe {
    param($Probe, [int]$Timeout = 30000)

    $p = $Probe.Process
    try {
        if ($Probe.Stdin) {
            if (!$Probe.Stdin.Wait($Timeout)) {
                throw 'Input timed out.'
            }

            $p.StandardInput.Close()
        }

        if (!$p.WaitForExit($Timeout)) {
            throw "Launcher timeout. PID $($p.Id)."
        }

        if (!$Probe.Stdout.Wait(3000) -or !$Probe.Stderr.Wait(3000)) {
            throw 'Output streams did not close.'
        }

        $elapsed = [Diagnostics.Stopwatch]::GetElapsedTime($Probe.StartTicks)
        $raw = $Probe.Output.ToArray()
        $err = $Probe.Errors.ToArray()
        [pscustomobject]@{
            Code = $p.ExitCode
            Ms = [math]::Round($elapsed.TotalMilliseconds, 2)
            Out = [Text.Encoding]::UTF8.GetString($raw)
            Error = [Text.Encoding]::UTF8.GetString($err)
            OutHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($raw))
            ErrHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($err))
            Length = $raw.Length
        }
    } finally {
        if (!$p.HasExited) {
            $p.Kill($true)
        }

        if ($p.StartInfo.RedirectStandardInput) {
            $p.StandardInput.BaseStream.Dispose()
        }

        $p.StandardOutput.Dispose()
        $p.StandardError.Dispose()
        $p.Dispose()
        $Probe.Output.Dispose()
        $Probe.Errors.Dispose()
    }
}

function Invoke-WarmProbe {
    param([string]$Path, [byte[]]$Bytes)

    Receive-WarmProbe (Start-WarmProbe $Path $Bytes)
}

function ConvertFrom-WarmXml {
    param([string]$Text)

    [Management.Automation.PSSerializer]::Deserialize(($Text -replace '^#< CLIXML\r?\n', ''))
}
