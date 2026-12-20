param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$basePath = $env:Path
$originalLocation = $PWD.Path
$first = "$Root\first"
$second = "$Root\second"
foreach ($dir in $first, $second) {
    $null = [IO.Directory]::CreateDirectory($dir)
    $label = [IO.Path]::GetFileName($dir)
    foreach ($name in 'pick-tool', 'protected-tool', 'python') {
        [IO.File]::WriteAllLines("$dir\$name.cmd", ('@echo off', "echo $label-$name", 'exit /b 37'), [Text.Encoding]::ASCII)
    }
}

$env:Path = "$first;$second;$basePath"
$env:PUSHPIN_NEXT_PATH = "$second;$basePath"
$env:PUSHPIN_CAPTURE_ONLY = 'one'
$env:PUSHPIN_TEST_VALUE = 'recorded'
$task = New-Starter { pick-tool } -OutputFile "$Root\pick.exe" -Snapshot Light -StrictSnapshot
$short = New-Starter { python } -OutputFile "$Root\short.exe" -StrictSnapshot
$switchPath = New-Starter {
    pick-tool
    $env:Path = $env:PUSHPIN_NEXT_PATH
    pick-tool
} -OutputFile "$Root\switch.exe" -Snapshot Light

$env:Path = "$second;$first;$basePath"
$env:PUSHPIN_CAPTURE_ONLY = $null
$env:PUSHPIN_TEST_VALUE = 'caller'
$callerPath = $env:Path
Set-Location -LiteralPath $second

if ((Get-Starter $short).Snapshot -ne 'Light' -or (& $short.FullName) -cne 'first-python' -or $LASTEXITCODE -ne 37) {
    throw 'Native command spelling changed the snapshot or exit code.'
}

if (((& $switchPath.FullName) -join '|') -cne 'first-pick-tool|second-pick-tool' -or $env:Path -cne $callerPath) {
    throw 'Task statements must resolve commands using the current PATH.'
}

function Assert-CommandConflict([string]$Kind) {
    try {
        $null = Invoke-Starter $task.FullName -InSession
        throw 'Expected a conflicting binding.'
    } catch {
        if ($_.Exception.Message -notlike "Command binding conflict for 'pick-tool'*") {
            throw
        }
    }

    if ($global:FixtureWasCalled -or (Get-Command pick-tool).CommandType -ne $Kind -or
        $PWD.Path -ne $second -or $env:Path -cne $callerPath -or $env:PUSHPIN_TEST_VALUE -cne 'caller' -or
        [Environment]::GetEnvironmentVariables().Contains('PUSHPIN_CAPTURE_ONLY')) {
        throw "InSession failed to preserve caller state after a $Kind conflict."
    }
}

$global:FixtureWasCalled = $false
function global:pick-tool {
    $global:FixtureWasCalled = $true
}

Assert-CommandConflict 'Function'
Set-Alias -Name pick-tool -Value Get-Location -Scope Global
Assert-CommandConflict 'Alias'
Remove-Alias -Name pick-tool -Scope Global
Remove-Item -LiteralPath Function:pick-tool
Remove-Variable -Name FixtureWasCalled -Scope Global

$inPlace = Invoke-Starter $task.FullName -InSession
if ($inPlace -cne 'first-pick-tool' -or $env:Path -cne "$first;$second;$basePath" -or $PWD.Path -ne $originalLocation) {
    throw 'InSession checked the caller PATH before restoring the saved PATH.'
}

'PASS external resolution, in-task PATH changes and InSession conflict rollback.'

$source = @'
function Get-FixtureOrigin {
    'module'
}

Set-Alias -Name pick-tool -Value Get-FixtureOrigin
Set-Alias -Name protected-tool -Value Get-FixtureOrigin -Option ReadOnly
Export-ModuleMember -Function Get-FixtureOrigin -Alias pick-tool, protected-tool
'@
$file = "$Root\FixtureExports.psm1"
[IO.File]::WriteAllText($file, $source, [Text.UTF8Encoding]::new($true))
Import-Module -Name $file -Scope Global
Remove-Alias -Name pick-tool -Scope Global
Remove-Alias -Name protected-tool -Scope Global -Force

$probe = {
    Get-FixtureOrigin
    pick-tool
}

$reference = (& $probe) -join '|'
if ($reference -cne 'module|first-pick-tool') {
    throw 'Unexpected reference command.'
}

foreach ($engine in 'pwsh', 'powershell') {
    $imported = New-Starter $probe -Engine $engine -OutputFile "$Root\import-$engine.exe" -StrictSnapshot
    $result = Invoke-Starter $imported.FullName
    if (!$result.Complete -or ($result.Output -join '|') -cne $reference -or $result.ExitCode -ne 37) {
        throw "Import collision in $engine. $($result.Output) $($result.Errors) $($result.ReportError)"
    }
}

$protected = New-Starter {
    'should never execute'
    Get-FixtureOrigin
    protected-tool
} -OutputFile "$Root\protected.exe"
$blocked = Invoke-Starter $protected.FullName
if ($blocked.ExitCode -eq 0 -or $blocked.Output.Count -or
    ($blocked.Errors -join ' ') -notlike '*Command binding conflict*protected-tool*') {
    throw "Protected alias handling failed. $($blocked.Output) $($blocked.Errors) $($blocked.ReportError)"
}

Remove-Module -Name FixtureExports
$env:Path = $basePath
'PASS recovered a reimported alias on both engines and rejected a protected alias.'
