param([Parameter(Mandatory)][string]$Root)

. "$PSScriptRoot\DesktopCommon.ps1" $Root

$env:LEVEL_FIXTURE = '保存'
$global:LevelData = @{ Label = 'Δ' }
$global:LinkedData = $global:LevelData
$module = "$Root\LevelSample.psm1"
[IO.File]::WriteAllText($module, @'
$script:Number = 1
function Get-LevelNumber { $script:Number }
function Set-LevelNumber([int]$Value) { $script:Number = $Value }

Export-ModuleMember -Function Get-LevelNumber, Set-LevelNumber
'@, [Text.UTF8Encoding]::new($true))
Import-Module $module -Scope Global
Set-LevelNumber 17

$compiler = "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$assembly = "$Root\LevelSample.dll"
[IO.File]::WriteAllText("$Root\LevelSample.cs", 'namespace LevelSample { public static class Data { public static int Count; } }')
& $compiler /nologo /target:library /optimize+ "/out:$assembly" "$Root\LevelSample.cs"
Assert-Warm (!$LASTEXITCODE) 'build the cross-engine data fixture'
$null = [Reflection.Assembly]::LoadFrom($assembly)
[LevelSample.Data]::Count = 42
function global:Get-LevelExtra { 'extra' }

$commands = [ordered]@{
    Light = {
        [Diagnostics.Stopwatch]::GetTimestamp()
        $env:LEVEL_FIXTURE
        exit 37
    }
    Medium = {
        [Diagnostics.Stopwatch]::GetTimestamp()
        $env:LEVEL_FIXTURE
        $global:LevelData.Label
        [object]::ReferenceEquals($global:LevelData, $global:LinkedData)
        Get-LevelNumber
        exit 37
    }
    Max = {
        [Diagnostics.Stopwatch]::GetTimestamp()
        $env:LEVEL_FIXTURE
        $global:LevelData.Label
        [object]::ReferenceEquals($global:LevelData, $global:LinkedData)
        Get-LevelNumber
        [LevelSample.Data]::Count
        exit 37
    }
    Full = {
        [Diagnostics.Stopwatch]::GetTimestamp()
        $env:LEVEL_FIXTURE
        $global:LevelData.Label
        [object]::ReferenceEquals($global:LevelData, $global:LinkedData)
        Get-LevelNumber
        [LevelSample.Data]::Count
        & ('Get-Level' + 'Extra')
        exit 37
    }
}

$expected = @{ Light = '保存'; Medium = '保存/Δ/True/17'; Max = '保存/Δ/True/17/42'; Full = '保存/Δ/True/17/42/extra' }
$cases = foreach ($level in $commands.Keys) {
    foreach ($engine in 'pwsh', 'powershell') {
        $name = "$engine-$level"
        $warm = New-Starter $commands[$level] -Engine $engine -Snapshot $level -Prewarm -OutputMode Result `
            -OutputFile ".\$name.exe" -WarningAction SilentlyContinue
        $standard = Set-Starter $warm.FullName -Prewarm:$false -OutputFile ".\$name-standard.exe"
        Assert-Warm ((Get-Starter $warm.FullName).Snapshot -eq $level -and
            (Get-Starter $standard.FullName).Snapshot -eq $level) "preserve $name tier"
        [pscustomobject]@{
            Level = $level
            Engine = $engine
            Standard = $standard.FullName
            Ready = $warm.FullName
        }
    }
}

$env:LEVEL_FIXTURE = 'changed'
$global:LevelData.Label = 'caller'
Set-LevelNumber 81
[LevelSample.Data]::Count = 109
function global:Get-LevelExtra { 'changed' }

function Measure-LevelCase {
    param($Case, [string]$Phase, [int]$Round)

    $before = Wait-DesktopReady $Case.Engine
    $probe = Start-WarmProbe $Case.$Phase
    $outcome = Receive-WarmProbe $probe
    $receipt = ConvertFrom-WarmXml $outcome.Out
    $level = $Case.Level
    $answer = ($receipt.Output | Select-Object -Skip 1) -join '/'
    $entered = [long]$receipt.Output[0]
    $name = "$Phase $($Case.Engine) $level"

    Assert-Warm ($outcome.Code -eq 37 -and !$outcome.Error -and $receipt.Complete -and $receipt.ExitCode -eq 37 -and
        $entered -gt $probe.StartTicks -and $answer -ceq $expected[$level]) "$name observed '$answer'. $($receipt.ReportError)"
    if ($Phase -eq 'Ready') {
        $null = Assert-DesktopHit $before $receipt.ProcessId 37 Result
    } else {
        $next = Wait-DesktopReady $Case.Engine
        Assert-Warm ($receipt.ProcessId -ne $before.Worker -and $next.Worker -eq $before.Worker -and
            $next.Hits -eq $before.Hits) "$name left the standby untouched"
    }

    $elapsed = ($entered - $probe.StartTicks) * 1000.0 / [Diagnostics.Stopwatch]::Frequency
    [pscustomobject]@{
        Round = $Round
        Phase = $Phase
        Engine = $Case.Engine
        Level = $level
        Reserved = $before.Worker
        Actual = $receipt.ProcessId
        Code = $outcome.Code
        EntryMs = [math]::Round($elapsed, 2)
        CompleteMs = $outcome.Ms
    } | Export-Csv -LiteralPath "$Root\levels.csv" -Append -NoTypeInformation
}

try {
    Start-DesktopPool
    for ($round = 0; $round -le 6; $round++) {
        for ($n = 0; $n -lt $cases.Count; $n++) {
            $index = ($round + $n) % $cases.Count
            $phases = if (($index + $round) % 2) { 'Ready', 'Standard' } else { 'Standard', 'Ready' }
            foreach ($phase in $phases) {
                Measure-LevelCase $cases[$index] $phase $round
            }
        }
    }
} finally {
    Stop-DesktopPool
}

Assert-Warm ($env:LEVEL_FIXTURE -eq 'changed' -and $global:LevelData.Label -eq 'caller' -and
    (Get-LevelNumber) -eq 81 -and [LevelSample.Data]::Count -eq 109 -and (Get-LevelExtra) -eq 'changed') 'caller stays independent'
"PASS level comparisons $script:checks"
