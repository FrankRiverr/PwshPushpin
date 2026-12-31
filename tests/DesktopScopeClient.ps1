param([Parameter(Mandatory)][string]$File)
$ErrorActionPreference = 'Stop'

if ((Get-Module -Name PwshPushpin) -or !$env:FOREIGN_CLIENT) {
    throw 'An unrelated test caller is required.'
}

$result = & $File
$code = $LASTEXITCODE
$own = [IO.Path]::GetFileName($PWD.Path)
if (!$result.Complete -or $result.ExitCode -ne 37 -or $code -ne 37 -or
        $env:WT_SESSION -ne $env:FOREIGN_CLIENT -or $env:TERM_PROGRAM -ne $env:FOREIGN_CLIENT -or
        $env:SCOPE_ORIGIN -ne $env:FOREIGN_CLIENT -or (Get-Module -Name PwshPushpin)) {
    throw 'Unexpected result or caller state.'
}

[Console]::WriteLine("$PID/$($result.ProcessId)/$($result.Output[0])/$code/$own")
exit $code
