param(
    [Parameter(Mandatory)][string]$Root,
    [string]$PythonPrefix
)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"

function Get-BindingFixture {
    param([string]$Label)

    "$Label/$env:PUSHPIN_TEST_VALUE"
}

$env:PUSHPIN_TEST_VALUE = 'captured'
Set-Alias -Name python -Value Get-BindingFixture -Scope Script
$named = New-Starter { python local } -OutputFile "$Root\alias.exe"
Remove-Alias -Name python -Scope Script
$env:PUSHPIN_TEST_VALUE = 'caller'

if ((& $named.FullName) -cne 'local/captured' -or $LASTEXITCODE -ne 0) {
    throw 'A saved alias must still resolve to the captured function.'
}

if ($env:PUSHPIN_TEST_VALUE -cne 'caller') {
    throw 'The child changed the caller environment.'
}

'PASS ordinary alias, function parameters and environment isolation.'

& "$PSScriptRoot\CommandResolution.ps1" $Root

if (!$PythonPrefix) {
    return
}

$expected = [IO.Path]::Combine($PythonPrefix, 'python.exe')
if (![IO.File]::Exists($expected)) {
    throw 'Python prefix must contain python.exe.'
}

$original = $env:Path
$env:CONDA_PREFIX = $PythonPrefix
$env:Path = "$PythonPrefix;$PythonPrefix\Library\bin;$PythonPrefix\Scripts;$original"
$probe = {
    python -B -S -c 'import os, sys; print(sys.executable); print(os.environ["CONDA_PREFIX"])'
}

$direct = & $probe
if ($LASTEXITCODE -ne 0 -or $direct[0] -ne $expected -or $direct[1] -ne $PythonPrefix) {
    throw 'The reference Python invocation failed.'
}

$task = New-Starter -ScriptBlock $probe -OutputFile "$Root\python-task.exe"
$explicit = New-Starter { python.exe -V } -Snapshot Light -OutputFile "$Root\explicit.exe"
if ((Get-Starter $task).Snapshot -ne 'Light' -or (Get-Starter $explicit).Snapshot -ne 'Light') {
    throw 'Both interpreter spellings should qualify for Light.'
}

$env:Path = $original
$env:CONDA_PREFIX = 'caller'
$actual = & $task.FullName
if ($LASTEXITCODE -ne 0 -or $actual.Count -ne 2 -or ($actual -join '|') -cne ($direct -join '|')) {
    throw 'The recorded Python invocation differs from the reference.'
}

if ($env:Path -cne $original -or $env:CONDA_PREFIX -cne 'caller') {
    throw 'The task modified the caller environment.'
}

"PASS frozen python.exe and CONDA_PREFIX for $([IO.Path]::GetFileName($PythonPrefix))."

$inPlace = Invoke-Starter $task.FullName -InSession
if (($inPlace -join '|') -cne ($direct -join '|') -or $env:CONDA_PREFIX -cne $PythonPrefix) {
    throw 'The activated interpreter was not restored in the calling session.'
}

'PASS InSession interpreter selection.'
