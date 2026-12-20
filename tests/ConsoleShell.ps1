param([string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$compiled = New-Starter {
    $answer = Read-Host 'ConsoleInput'
    "replied $answer"
    exit 23
} -WindowMode Current -OutputMode Result -OutputFile .\current.exe
[Console]::WriteLine('PS Shell>')
$viaModule = Invoke-Starter $compiled.FullName
if ($viaModule.ExitCode -ne 23 -or !$viaModule.Interactive -or $viaModule.Output.Count) {
    throw "Current failed $($viaModule.ReportError)"
}

[Console]::WriteLine('FIRST_OK')
$direct = & $compiled.FullName
[Console]::WriteLine("Direct count=$(@($direct).Count) code=$LASTEXITCODE, first type=$($direct[0].GetType().Name), text=$(([string]$direct[0]).Substring(0,[Math]::Min(60,([string]$direct[0]).Length)))")
if ($direct.ExitCode -ne 23 -or !$direct.Interactive -or $direct.Output.Count) {
    throw "Direct Current failed $($direct.ReportError)"
}

[Console]::WriteLine('SECOND_OK')
Start-Sleep -Seconds 3
