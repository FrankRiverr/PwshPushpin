# Run only in the disposable process created by Test-Packages.ps1.
param([string]$Root, [string]$Manifest, [string]$ModulePath, [string]$Entry)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp" -or $PWD.Path -ne $Root) {
    throw 'Use the isolated package test.'
}

$env:PSModulePath = "$ModulePath;$PSHOME\Modules"
if (Get-Module PwshPushpin) {
    throw 'Module already loaded.'
}

$doc = & $Entry -Help
if ($doc -isnot [string] -or !$doc.StartsWith($Entry)) {
    throw "Help failed for $Entry."
}

$module = Get-Module PwshPushpin
if ($module.ModuleBase -ne [IO.Path]::GetDirectoryName($Manifest) -or $module.ExportedCommands.Count -ne 4) {
    throw 'Wrong module or export set.'
}

if (Get-Module PSReadLine) {
    throw 'Help caused an unexpected editor import.'
}

"PASS MSI $Entry loaded from the expected location."
if ($Entry -ne 'New-Starter') {
    exit 0
}

$env:PUSHPIN_PACKAGING_CHECK = 'frozen'
$task = New-Starter {
    "installer-$env:PUSHPIN_PACKAGING_CHECK"
    exit 37
} -OutputFile .\fixture.exe
$env:PUSHPIN_PACKAGING_CHECK = 'parent'
$copy = Set-Starter $task.FullName -OutputFile .\fixture-copy.exe -WindowMode Hidden
if ((Get-Starter $copy).WindowMode -ne 'Hidden') {
    throw 'Window policy mismatch.'
}

$result = Invoke-Starter $copy
if (!$result.Complete -or $result.ExitCode -ne 37 -or $LASTEXITCODE -ne 37 -or $result.Output[0] -cne 'installer-frozen' -or
    $env:PUSHPIN_PACKAGING_CHECK -cne 'parent') {
    throw 'Installed task failed.'
}

"PASS MSI snapshot, window change and exit 37."
exit 0
