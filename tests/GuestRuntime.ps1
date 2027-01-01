#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedComputer,
    [Parameter(Mandatory)][string]$Msi,
    [string]$ReferenceModule,
    [string[]]$Suites,
    [switch]$WithExplorer,
    [string]$CompactModule
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
Confirm-GuestEnvironment $ExpectedComputer $false
if ($CompactModule -and !$ReferenceModule) {
    throw 'Decorator refresh requires both -ReferenceModule and -CompactModule.'
}

$repo = Split-Path -Parent $PSScriptRoot
$moduleRoot = Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin'
Confirm-CleanGuest $moduleRoot
$log = [IO.Directory]::CreateDirectory("$repo\lab\runtime-$([guid]::NewGuid().ToString('N').Substring(0,8))").FullName
"Guest results $log"

$tested = & "$repo\installer\Test-Packages.ps1" -Msi $Msi -PassThru
& "$PSScriptRoot\Test-PrewarmImages.ps1" -ModuleDirectory $tested.Directory
if (!$Suites) {
    $Suites = @(
        'Help', 'Smoke', 'Isolation', 'Snapshots', 'Full', 'Batch', 'Scripts', 'Plans',
        'Decorator', 'DesktopEncoding', 'Prewarm', 'PrewarmPayload', 'PrewarmAttach', 'DesktopSmoke', 'DesktopScope', 'DesktopFault', 'DesktopParity', 'DesktopState',
        'DesktopSurface', 'DesktopStreams', 'DesktopProtection', 'DesktopRecovery', 'DesktopCommittedLoss',
        'DesktopWatch', 'DesktopRace', 'SlotScale', 'SlotLifecycle', 'SlotRace', 'DesktopCensus', 'PrewarmTerminal',
        'DesktopWindows', 'DesktopInteractive', 'DesktopBurst', 'SlotBurst', 'DesktopTiming'
    )
    if ($ReferenceModule) {
        $Suites += 'LauncherCatalog', 'PrewarmLegacy', 'DesktopCompression', 'DesktopRunnerFiles', 'DesktopStorage'
    }

    if ($CompactModule) {
        $Suites += 'DecoratorRefresh'
    }

    if ($WithExplorer) {
        $Suites += 'DesktopUnified', 'DesktopExplorer', 'DesktopOwner', 'DesktopDetach'
    }
}

function Wait-TimingBaseline {
    $stable = 0
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Seconds 2
        $load = (Get-CimInstance -ClassName Win32_Processor -Property LoadPercentage -ErrorAction SilentlyContinue |
            Measure-Object -Property LoadPercentage -Average).Average
        if ($null -eq $load) {
            Write-Warning 'Processor load is unavailable. Review the timing baseline separately.'
            return
        }

        [pscustomobject]@{
            Seconds = [Math]::Round($timer.Elapsed.TotalSeconds, 1)
            ProcessorPercent = $load
        } | Export-Csv "$log\baseline.csv" -NoTypeInformation -Append
        if ($load -le 20) {
            $stable++
        } else {
            $stable = 0
        }
    } while ($stable -lt 4 -and $timer.Elapsed.TotalSeconds -lt 150)

    if ($stable -lt 4) {
        Write-Warning 'The guest was still busy before the timing run. Rerun the timing suite on an idle guest.'
    } else {
        'PASS timing baseline, four consecutive samples at or below 20 percent processor load.'
    }
}

$results = [Collections.Generic.List[object]]::new()
foreach ($suite in $Suites) {
    if ($suite -notmatch '^[A-Za-z0-9]+$') {
        throw 'Invalid suite name.'
    }

    if (!$WithExplorer -and $suite -in 'DesktopUnified','DesktopExplorer','DesktopDetach','DesktopOwner') {
        throw 'Reserve an idle guest desktop before running interactive Explorer checks.'
    }

    Assert-Guest (!(Get-Process -Name Pushpin.Controller -ErrorAction SilentlyContinue)) 'Another controller remains active. Check the previous suite.'
    $options = @('-ModuleDirectory', $tested.Directory, '-ExpectedDigest', $tested.Digest, '-Suite', $suite)
    if ($ReferenceModule) {
        $options += @('-ReferenceModule', $ReferenceModule)
    }

    if ($suite -eq 'DecoratorRefresh' -and $CompactModule) {
        $options += @('-CompactModule', $CompactModule)
    }

    if ($suite -in 'DesktopTiming', 'DesktopVariant') {
        Wait-TimingBaseline
    }

    $timer = [Diagnostics.Stopwatch]::StartNew()
    & "$PSHOME\pwsh.exe" -NoProfile -NoLogo -NonInteractive -File "$PSScriptRoot\Run.ps1" @options *> "$log\$suite.log"
    $status = $LASTEXITCODE
    $record = [pscustomobject]@{
        Suite = $suite
        Code = $status
        Seconds = [math]::Round($timer.Elapsed.TotalSeconds, 2)
    }
    $results.Add($record)
    $record | Export-Csv "$log\results.csv" -NoTypeInformation -Append
    Get-Content -LiteralPath "$log\$suite.log" | Where-Object { $_ -like 'Checks *' }
    if ($status) {
        "FAIL $suite"
        Get-Content -LiteralPath "$log\$suite.log" -Tail 18
    } else {
        "PASS $suite"
    }
}

$failed = @($results | Where-Object Code -ne 0)
if ($failed.Count) {
    throw "Failed guest suites. $($failed.Suite -join ', ')"
}

"PASS $($results.Count) runtime suites against the packaged files."
