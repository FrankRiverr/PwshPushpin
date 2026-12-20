param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"

function global:Get-TrialSuffix {
    param($v)"suffix/$v"
}

function global:Get-TrialFunction {
    param($v) Get-TrialSuffix $v
}

Set-Alias -Name TrialAlias -Value Get-TrialFunction -Scope Global
$moduleFolder = [IO.Directory]::CreateDirectory("$Root\模块\TrialSupport")
[IO.File]::WriteAllText("$moduleFolder\TrialSupport.psm1", "function Get-TrialValue {'from-module'}")
Import-Module TrialSupport -Global
$fixture = New-Starter {
    TrialAlias 'inner'
    Get-TrialValue
    Write-Warning 'trial-warning'
    Write-Host 'trial-host'
    Write-Verbose 'trial-verbose' -Verbose
    [Console]::Out.Write('native-text')
    [Console]::Error.Write('error-text')
} -OutputMode Result -OutputFile .\functions.exe
$result = Invoke-Starter $fixture.FullName
if (!$result.Succeeded -or $result.Output[0] -ne 'suffix/inner' -or $result.Output[1] -ne 'from-module' -or
    !$result.Warnings.Count -or !$result.Information.Count -or !$result.Verbose.Count -or
    $result.StandardOutput -notmatch 'native-text' -or $result.StandardError -notmatch 'error-text') {
    $result | Select-Object ExitCode, Output, Errors, Warnings, Information, Verbose, StandardOutput, StandardError, ReportError | Format-List
    throw 'Command binding or stream failure.'
}

'Alias, functions, module binding and streams passed.'
[IO.File]::WriteAllText("$PWD\nested.ps1", "cmd.exe /d /c 'exit 37'`n'finished'")
$nested = New-Starter { & .\nested.ps1 } -OutputMode Result -OutputFile .\nested.exe
$result = & $nested.FullName
if ($LASTEXITCODE -ne 37 -or $result.Output[0] -ne 'finished') {
    throw 'Nested status failure.'
}

$bad = New-Starter {
    cmd.exe /d /c 'exit 21'
    throw 'expected-test-error'
} -OutputMode Result -OutputFile .\failed.exe
$result = & $bad.FullName
if ($result.ExitCode -ne 1 -or !$result.Errors.Count -or $result.Succeeded) {
    throw 'Unhandled failure status.'
}

$failure = New-Starter {
    Write-Error 'last command failed' -ErrorAction Continue
} -OutputMode Result -OutputFile .\failure.exe
$result = & $failure.FullName
if ($result.ExitCode -ne 1 -or !$result.Errors.Count -or $result.Succeeded) {
    throw "Last command error status $($result.ExitCode)."
}

$normal = New-Starter {
    Write-Error 'recoverable' -ErrorAction Continue
    'ok'
} -OutputMode Result -OutputFile .\normal.exe
$result = & $normal.FullName
if ($result.ExitCode -ne 0 -or !$result.Errors.Count -or $result.Output[0] -ne 'ok') {
    throw 'Recovered command status.'
}

'Nested native status, throws and recoverable errors passed.'
$env:CONDA_PREFIX = "$Root\fake-env"
$env:Path = "$env:CONDA_PREFIX;$env:Path"
$null = [IO.Directory]::CreateDirectory($env:CONDA_PREFIX)
[IO.File]::WriteAllText("$env:CONDA_PREFIX\python.cmd", "@echo off`r`necho fixture-13`r`n")
$py = New-Starter { python -V } -OutputMode Result -OutputFile .\python.exe
$env:Path = $env:Path.Substring($env:CONDA_PREFIX.Length + 1)
$env:CONDA_PREFIX = $null
$result = Invoke-Starter $py.FullName
if ($result.Output[0] -ne 'fixture-13' -or $env:CONDA_PREFIX) {
    throw "Active PATH binding failed. $($result.Errors)"
}

'Active environment PATH fixture passed.'
$desktop = New-Starter {
    'desktop'
    exit 16
} -Engine powershell -OutputMode Result -OutputFile .\desktop.exe
$result = & $desktop.FullName
"Desktop exit=$($result.ExitCode) complete=$($result.Complete) message=$($result.ReportError)"
if (!$result.Complete -or $result.ExitCode -ne 16 -or $result.Output[0] -ne 'desktop') {
    $result | Select-Object Errors, StandardError, ReportError | Format-List
    throw 'Desktop target failed.'
}

exit 0
