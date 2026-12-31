param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp" -or $PWD.Path -ne "$Root\任务 dir") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$source = @{ Base = 40 }

$shared = $source

function Get-Answer {
    param([int]$Add) $source.Base + $Add
}

$task = {
    $shared.Base++
    $env:PUSHPIN_PLAN_MARK = 'child'
    Get-Answer 1
    exit 17
}

foreach ($engine in 'pwsh', 'powershell') {
    $direct = New-Starter $task -Engine $engine -OutputFile ".\$engine-direct.exe"
    $meta = Get-Starter $direct
    if (!$meta.CompactDirect -or $meta.TaskStorage -ne 'Container') {
        throw "No direct plan for $engine"
    }

    $answer = & $direct.FullName
    if ($LASTEXITCODE -ne 17 -or $answer -ne '42' -or $env:PUSHPIN_PLAN_MARK -or $source.Base -ne 40) {
        throw 'Direct scope or exit mismatch.'
    }

    $r = Invoke-Starter $direct.FullName
    if (!$r.Complete -or $r.ExitCode -ne 17 -or $r.Output[0] -ne 42 -or
        $r.EnvironmentChanges[0].Name -ne 'PUSHPIN_PLAN_MARK' -or $r.EnvironmentChanges[0].After -ne 'child') {
        throw 'Batch scope or exit mismatch.'
    }

    "PASS $engine compact references, explicit exit 17 and environment changes"
}

Set-Alias -Name Get-SecondAnswer -Value Get-Answer
$wide = New-Starter { Get-SecondAnswer 2 } -OutputFile .\expanded.exe
$wideInfo = Get-Starter $wide
if ($wideInfo.CompactDirect -or (& $wide.FullName) -ne '42') {
    throw 'Alias fallback mismatch.'
}

'PASS alias restore uses the full plan'
$largeSample = 'An independent test value. ' * 12000
$large = New-Starter { $largeSample.Length } -OutputFile .\large.exe
$info = Get-Starter $large
if ($info.TaskStorage -ne 'Container' -or $info.FormatVersion -ne 3) {
    throw 'Large snapshot was not preserved.'
}

$text = & $large.FullName
if ($LASTEXITCODE -or [int]$text -ne $largeSample.Length) {
    throw 'Large direct result mismatch.'
}

$copy = Set-Starter $large.FullName -WindowMode Hidden -OutputFile .\large-copy.exe
$moved = Get-Starter $copy
$result = Invoke-Starter $copy.FullName
if (!$result.Complete -or $result.Output[0] -ne $largeSample.Length -or $moved.TaskId -ne $info.TaskId) {
    throw 'Large updated task mismatch.'
}

"PASS $($largeSample.Length)-character snapshot, window policy update, stable task ID"
if (Get-ChildItem -LiteralPath $env:TEMP -Filter 'PwshPushpin-*') {
    throw 'Unreleased session.'
}

exit 0
