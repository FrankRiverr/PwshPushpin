param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"

$tree = [IO.Directory]::CreateDirectory("$Root\fixture").FullName
$null = [IO.Directory]::CreateDirectory("$tree\tests")

foreach ($i in 1..80) {
    [IO.File]::WriteAllBytes(("$tree\item-{0:D3}.dat" -f $i), [byte[]]::new(1024 + $i))
}

[IO.File]::WriteAllBytes("$tree\boundary.txt", [byte[]]::new(1024))
[IO.File]::WriteAllBytes("$tree\small.txt", [byte[]]::new(1))
[IO.File]::WriteAllBytes("$tree\tests\TerminalPlan.cs", [byte[]]::new(1636))
Set-Location -LiteralPath $tree
# Reproduce both filters, retaining their PowerShell aliases.
$kb = New-Starter { ls -r | ? { $_.Length -gt 1kb } } -OutputFile "$Root\kilobyte.exe"
$byte = New-Starter { ls -r | ? { $_.Length -gt 1 } } -OutputMode Result -OutputFile "$Root\byte.exe"

function Test-ListingResult($Report, [int]$Count, [int]$Minimum) {
    if (!$Report.Complete -or !$Report.Succeeded -or $Report.ExitCode -ne 0 -or $Report.Errors.Count -or
        $Report.Output.Count -ne $Count -or $Report.Output[-1].FullName -cne "$tree\tests\TerminalPlan.cs") {
        throw "Listing failed. $($Report.ReportError) count $($Report.Output.Count) exit $($Report.ExitCode)"
    }

    $names = [Collections.Generic.HashSet[string]]::new()

    foreach ($item in $Report.Output) {
        if ($item.Length -le $Minimum -or !$names.Add($item.Name) -or
            $item.PSObject.TypeNames[0] -ne 'Deserialized.System.IO.FileInfo' -or
            ([IO.FileInfo]::new($item.FullName)).Length -ne $item.Length) {
            throw 'Invalid file output.'
        }
    }
}

$timer = [Diagnostics.Stopwatch]::StartNew()
$report = Invoke-Starter $kb.FullName
Test-ListingResult $report 81 1024
"Invoke-Starter returned 81 files in $($timer.ElapsedMilliseconds)ms"
$timer.Restart()
$report = & $byte.FullName
if ($LASTEXITCODE -ne 0) {
    throw 'Assigned EXE returned a nonzero status.'
}

Test-ListingResult $report 82 1
"Direct assignment returned 82 files in $($timer.ElapsedMilliseconds)ms"
Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\CleanStartupProbe.cs") + "`n" + [IO.File]::ReadAllText("$PSScriptRoot\TerminalPlan.cs"))
$cli = '-NoProfile -NoLogo -File "' + $PSScriptRoot + '\ListingShell.ps1" "' + $kb.FullName + '"'
$plan = [TerminalPlan]::new([string[]]@('Trial>', 'TerminalPlan.cs', 'RETURNED_0'), [string[]]@('', '', ''), 15000)
$res = $plan.Start("$PSHOME\pwsh.exe", $cli, $tree, $false)
[IO.File]::WriteAllText("$Root\listing.vt", $res.Output)
if ($res.Error -or $plan.Failure) {
    throw "$($plan.Failure) $($res.Error)"
}

$plain = $res.Output -replace '\x1b\[[0-?]*[ -/]*[@-~]', ''
$rows = [regex]::Matches($plain, 'item-\d{3}\.dat').Count
if ($rows -ne 80 -or $plain -match 'boundary\.txt|small\.txt' -or
    [regex]::Matches($plain, 'LastWriteTime').Count -ne 2) {
    throw "Unexpected table rendering. Rows $rows."
}

"Console output grouped into two directories. $([regex]::Match($plain,'RETURNED_0 \d+ms').Value)"
if (Get-ChildItem -LiteralPath $env:TEMP -Filter 'PwshPushpin-*') {
    throw 'Session directory not removed.'
}

exit 0
