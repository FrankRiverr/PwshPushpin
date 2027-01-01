#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedComputer,
    [Parameter(Mandatory)][ValidateSet('RecordOld', 'Migrate', 'WithoutModule', 'ReinstallOld', 'RecordCompact', 'VerifyCompact')][string]$Phase
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
Confirm-GuestEnvironment $ExpectedComputer $false
$repo = Split-Path -Parent $PSScriptRoot
$base = Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin'
$servicing = $Phase -in 'RecordCompact', 'VerifyCompact'
$data = if ($servicing) {
    Join-Path $repo 'lab\servicing'
} else {
    Join-Path $repo 'lab\conversion'
}

$catalog = Join-Path $data 'examples.json'
$ledger = Join-Path $data 'runs.txt'
$results = Join-Path $data 'conversion.csv'
$reference = "$repo\reference\PwshPushpin.psd1"

function Assert-Refusal {
    param([scriptblock]$Action, [string]$Reason)

    $failed = $false
    try {
        $null = & $Action
    } catch {
        $failed = $true
    }

    Assert-Guest $failed "Expected rejection of $Reason."
}

function Read-Slot {
    param([string]$Engine)

    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        $row = & $ctl status | ConvertFrom-Csv | Where-Object Engine -eq $Engine
        if (!$LASTEXITCODE -and $row.State -eq 'Ready' -and $row.Active -eq '0') {
            return $row
        }

        [Threading.Thread]::Sleep(50)
    } while ($watch.Elapsed.TotalSeconds -lt 20)

    throw "No ready worker for $Engine."
}

function Test-SavedRun {
    param($Case, [string]$Variant, [switch]$Pool, [switch]$Hit, [switch]$Timed)

    $file = "$data\$($Case.Name)$Variant.exe"
    $prior = [IO.File]::ReadAllText($ledger)
    if ($Pool) {
        $before = Read-Slot $Case.Target
    }

    $watch = [Diagnostics.Stopwatch]::StartNew()
    $value = & $file
    $code = $LASTEXITCODE
    $watch.Stop()
    $context = "$Phase $($Case.Name)$Variant"
    Assert-Guest ($code -eq 37) "Wrong exit code $code on $context."
    if ($Case.Mode -eq 'Result') {
        Assert-Guest ($value.Complete -and $value.ExitCode -eq 37 -and $value.Output.Count -eq 1) "Bad receipt on $context."
        $line = $value.Output[0]
    } else {
        Assert-Guest ($value -is [string]) "Expected a single output line on $context."
        $line = $value
    }

    $parts = $line.Split('|', 2)
    Assert-Guest ($parts[0] -match '^[0-9]+$' -and $parts[1] -ceq $Case.Expected) "Unmatched execution on $context. Received $line."
    $worker = [int]$parts[0]
    if ($Case.Mode -eq 'Result') {
        Assert-Guest ($value.ProcessId -eq $worker) "Mismatched receipt PID on $context."
        Assert-Guest (($value.TaskId -cne $Case.ScriptId) -eq ($Variant -eq '-current')) "Wrong receipt ID on $context."
    }

    Assert-Guest ([IO.File]::ReadAllText($ledger) -ceq "$prior$worker,") "Expected exactly one execution on $context."
    if ($Pool) {
        $after = Read-Slot $Case.Target
        if ($Hit) {
            Assert-Guest ($worker -eq [int]$before.Worker -and $worker -eq [int]$after.LastWorker -and
                [int]$after.Hits -eq 1 + [int]$before.Hits -and $after.Worker -ne $before.Worker) "No hit on $context. $($after.Miss)"
        } else {
            Assert-Guest ($worker -ne [int]$before.Worker -and $after.Worker -eq $before.Worker -and
                $after.Hits -eq $before.Hits) "Unwanted hit on $context."
        }
    }

    [pscustomobject]@{
        Phase = $Phase
        Task = $Case.Name
        Storage = $Case.Storage
        Action = if ($Timed) { 'Timed' } else { 'Run' }
        Variant = $Variant.TrimStart('-')
        Bytes = (Get-Item -LiteralPath $file).Length
        TimeMs = [Math]::Round($watch.Elapsed.TotalMilliseconds, 2)
        Worker = $worker
        ReadyWorker = if ($Pool) { $before.Worker }
        Hit = [int][bool]$Hit
        Code = $code
    } | Export-Csv -LiteralPath $results -Append -NoTypeInformation
}

function New-Example {
    param([string]$Target, [string]$Tier, [string]$Mode, [scriptblock]$Script, [string]$Suffix)

    $name = "$Target-$Tier-$Mode"
    $env:PUSHPIN_CONVERSION_TAG = $name
    $env:PUSHPIN_CONVERSION_TRACE = "$data\$name.trace"
    $edition = if ($Target -eq 'pwsh') { 'Core' } else { 'Desktop' }
    $file = New-Starter $Script -Engine $Target -Snapshot $Tier -OutputMode $Mode -OutputFile "$data\$name.exe"
    $info = Get-Starter $file
    $package = [PwshPushpin.Runtime.Package]::Open($file.FullName)
    Assert-Guest ($info.SnapshotRequest -eq $Tier -and $info.WorkingDirectory -eq $env:PUSHPIN_CONVERSION_ROOT) "Invalid baseline $name."

    [pscustomobject]@{
        Name = $name
        Target = $Target
        Tier = $Tier
        Mode = $Mode
        Engine = $info.Engine
        Work = $info.WorkingDirectory
        Script = Get-Starter $file -Command
        ScriptId = $info.TaskId
        Image = $package.RuntimeId
        Hash = (Get-FileHash -LiteralPath $file.FullName).Hash
        Storage = $info.TaskStorage
        Expected = "$name|$edition|True|True|$Suffix"
    }
}

function New-ReleaseExamples {
    $env:PUSHPIN_CONVERSION_ROOT = [IO.Directory]::CreateDirectory("$data\保存 work").FullName
    $env:PUSHPIN_CONVERSION_LEDGER = $ledger
    $env:Path = "$env:PUSHPIN_CONVERSION_ROOT;$env:Path"
    Set-Location -LiteralPath $env:PUSHPIN_CONVERSION_ROOT

    $global:ConversionLeft = @{ Count = 36 }
    $global:ConversionRight = $global:ConversionLeft
    function global:Get-ConversionNumber {
        param([int]$Value)
        $Value + 5
    }

    $global:ConversionPayload = '简体-Δ/abcdef' * 131073
    $digest = [Convert]::ToBase64String([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($global:ConversionPayload)))
    $small = {
        # Preserve punctuation, line endings and Unicode. Δ / 中文
        [IO.File]::AppendAllText($env:PUSHPIN_CONVERSION_TRACE, "$PID|$env:PUSHPIN_CONVERSION_TAG" + [Environment]::NewLine)
        [IO.File]::AppendAllText($env:PUSHPIN_CONVERSION_LEDGER, "$PID,")
        $dir = $PWD.Path -ceq $env:PUSHPIN_CONVERSION_ROOT
        $first = $env:Path.Split(';')[0] -ceq $env:PUSHPIN_CONVERSION_ROOT
        "$PID|$env:PUSHPIN_CONVERSION_TAG|$($PSVersionTable.PSEdition)|$dir|$first|native"
        cmd.exe /d /c 'exit 37'
    }

    foreach ($target in 'pwsh', 'powershell') {
        New-Example $target Light Command $small 'native'
        New-Example $target Light Result $small 'native'
        New-Example $target Medium Result {
            $global:ConversionLeft.Count++
            $v = Get-ConversionNumber $global:ConversionRight.Count
            [IO.File]::AppendAllText($env:PUSHPIN_CONVERSION_LEDGER, "$PID,")
            $dir = $PWD.Path -ceq $env:PUSHPIN_CONVERSION_ROOT
            $first = $env:Path.Split(';')[0] -ceq $env:PUSHPIN_CONVERSION_ROOT
            "$PID|$env:PUSHPIN_CONVERSION_TAG|$($PSVersionTable.PSEdition)|$dir|$first|$v"
            exit 37
        } '42'

        New-Example $target Max Result {
            $hash = [Security.Cryptography.SHA256]::Create()
            try {
                $i = [Convert]::ToBase64String($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($global:ConversionPayload)))
            } finally {
                $hash.Dispose()
            }

            [IO.File]::AppendAllText($env:PUSHPIN_CONVERSION_LEDGER, "$PID,")
            $dir = $PWD.Path -ceq $env:PUSHPIN_CONVERSION_ROOT
            $first = $env:Path.Split(';')[0] -ceq $env:PUSHPIN_CONVERSION_ROOT
            "$PID|$env:PUSHPIN_CONVERSION_TAG|$($PSVersionTable.PSEdition)|$dir|$first|$i"
            exit 37
        } $digest
    }
}

function Test-ClientPool {
    param([switch]$Legacy)

    $owner = $null
    try {
        $rows = & $ctl start both 300 "$PSHOME\pwsh.exe" | ConvertFrom-Csv
        Assert-Guest (!$LASTEXITCODE -and $rows.Count -eq 2) 'Failed to start the default pool.'
        $owner = [Diagnostics.Process]::GetProcessById([int]$rows[0].Controller)
        Assert-Guest ($owner.MainModule.FileName -eq $ctl) 'The manager belongs to another installation.'
        foreach ($case in $cases) {
            Test-SavedRun $case '' -Pool
            if ($Phase -eq 'VerifyCompact') {
                Test-SavedRun $case '-previous' -Pool
            }

            Test-SavedRun $case '-warm' -Pool -Hit
            if ($Legacy) {
                Test-SavedRun $case '-plain' -Pool
                Test-SavedRun $case '-current' -Pool
            }
        }

        'PASS all eight prewarm clients used the advertised worker. Ordinary launches left it available.'
        if ($Legacy) {
            foreach ($case in $cases | Where-Object Mode -eq 'Command') {
                Test-ExplorerConversion $case
            }
        }

        foreach ($case in $cases | Where-Object Name -like '*-Light-Result') {
            foreach ($round in 1..8) {
                if ($round % 2) {
                    Test-SavedRun $case '' -Pool -Timed
                }

                Test-SavedRun $case '-warm' -Pool -Hit -Timed
                if (!($round % 2)) {
                    Test-SavedRun $case '' -Pool -Timed
                }
            }
        }
    } finally {
        if ($owner) {
            $null = & $ctl stop
            Assert-Guest ($owner.WaitForExit(18000)) 'The test manager did not drain.'
            $owner.Dispose()
        }
    }

    'PASS eight paired completion samples per engine, including PID, payload and exit-code checks.'
}

. "$PSScriptRoot\GuestConversionChecks.ps1"

if ($Phase -eq 'WithoutModule') {
    Confirm-CleanGuest $base
} else {
    if ($Phase -eq 'RecordCompact') {
        $layout = Import-PowerShellDataFile -LiteralPath "$repo\src\Build\LauncherLayout.psd1"
        $expected = (Get-Module -ListAvailable PwshPushpin | Sort-Object Version -Descending | Select-Object -First 1).Version
        Assert-Guest ($expected -and $expected.ToString() -in $layout.Release.CompatibleModules) 'Use a published Compact module.'
        $launcher = Join-Path $base "$expected\Private\Launcher"
        Assert-Guest ((Get-FileHash -LiteralPath "$launcher\Templates.json").Hash -ceq $layout.Release.Catalog -and
            (Get-FileHash -LiteralPath "$launcher\Pushpin.Controller.exe").Hash -ceq $layout.Release.Controller) 'Unexpected Compact release.'
    } else {
        $manifest = if ($Phase -in 'Migrate', 'VerifyCompact') { 'PwshPushpin' } else { 'reference' }
        $release = Import-PowerShellDataFile -LiteralPath "$repo\$manifest\PwshPushpin.psd1"
        $expected = [version]$release.ModuleVersion
    }

    $null = Get-Starter -Help
    $module = Get-Module PwshPushpin
    Assert-Guest ($module.Version -eq $expected -and $module.ModuleBase -eq "$base\$expected") "Wrong module for $Phase. $($module.ModuleBase)"
    Assert-Guest (@(Get-GuestRegistrations).Count -eq 0) 'Unexpected registration.'
}

if ($Phase -in 'RecordOld', 'RecordCompact') {
    Assert-Guest (![IO.Directory]::Exists($data)) 'Use a new fixture.'
    $null = [IO.Directory]::CreateDirectory($data)
    [IO.File]::WriteAllText($ledger, '')
    $cases = @(New-ReleaseExamples)
    if ($servicing) {
        Assert-Guest ($cases.Count -eq 8) 'Missing servicing examples.'
        foreach ($case in $cases) {
            $path = "$data\$($case.Name)"
            $warm = Set-Starter "$path.exe" -Prewarm -OutputFile "$path-warm.exe"
            $hash = (Get-FileHash -LiteralPath $warm.FullName).Hash
            $case | Add-Member -NotePropertyName PrewarmHash -NotePropertyValue $hash
        }

        $cases | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $catalog -Encoding utf8
    } else {
        Assert-Guest ($cases.Count -eq 8 -and 'Container' -in $cases.Storage -and 'Resource' -in $cases.Storage) 'Missing storage coverage.'
        foreach ($key in $policies.Keys) {
            $options = $policies[$key]
            $null = New-Starter {
                [IO.File]::AppendAllText($env:PUSHPIN_CONVERSION_LEDGER, 'unexpected')
            } -Snapshot Light -OutputFile "$data\$key.exe" @options
        }
    }

    Assert-Guest (![IO.File]::ReadAllText($ledger)) 'Recording ran a command.'
} else {
    $cases = Get-Content -LiteralPath $catalog -Raw | ConvertFrom-Json
}

Set-Location -LiteralPath ([IO.Directory]::CreateDirectory("$data\other").FullName)
$env:PUSHPIN_CONVERSION_TAG = 'caller'
$env:PUSHPIN_CONVERSION_ROOT = $PWD.Path
$env:PUSHPIN_CONVERSION_LEDGER = "$data\wrong.txt"
$env:Path = "$($PWD.Path);$env:Path"
$global:ConversionLeft = $global:ConversionRight = @{ Count = -1 }
$global:ConversionPayload = 'changed'

switch ($Phase) {
    { $servicing } {
        $ctl = Get-Starter -Manager
        Test-GuestRegistration $ctl $false
        $prior = [IO.File]::ReadAllText($ledger)
        foreach ($case in $cases) {
            $path = "$data\$($case.Name)"
            $info = Get-Starter "$path-warm.exe"
            Assert-Guest ($info.Prewarm -and $info.TaskId -ceq $case.ScriptId -and $info.BaseDigest -ceq $case.Hash -and
                (Get-FileHash -LiteralPath "$path.exe").Hash -ceq $case.Hash -and
                (Get-FileHash -LiteralPath "$path-warm.exe").Hash -ceq $case.PrewarmHash) "Changed task $path."

            if ($Phase -eq 'VerifyCompact') {
                Assert-Guest ($info.DecoratorCatalog -eq 'Published') 'Expected the previous prewarm layer.'
                $null = Set-Starter "$path-warm.exe" -UpdateDecorator -InPlace -BackupFile "$path-previous.exe"
                $updated = Get-Starter "$path-warm.exe"
                Assert-Guest ($updated.DecoratorCatalog -eq 'Current' -and $updated.TaskId -ceq $info.TaskId -and
                    $updated.Group -ceq $info.Group -and $updated.BaseDigest -ceq $info.BaseDigest -and
                    (Get-FileHash -LiteralPath "$path-previous.exe").Hash -ceq $case.PrewarmHash) 'Unexpected layer refresh.'

                $restored = Set-Starter "$path-warm.exe" -Prewarm:$false -OutputFile "$path-restored.exe"
                Assert-Guest ((Get-FileHash -LiteralPath $restored.FullName).Hash -ceq $case.Hash) 'The original base changed.'
            }
        }

        Assert-Guest ([IO.File]::ReadAllText($ledger) -ceq $prior) 'Reading or editing launched a task.'
        Test-ClientPool
    }
    'RecordOld' {
        foreach ($case in $cases) {
            Test-SavedRun $case ''
            if ($case.Mode -eq 'Command') {
                $stem = "$data\$($case.Name)"
                $control = Set-Starter "$stem.exe" -WindowMode Hidden -OutputFile "$stem-control.exe"
                $count = Test-HiddenCommand $case $control.FullName
                $case | Add-Member -NotePropertyName HiddenLines -NotePropertyValue $count
                "PASS original hidden $($case.Target) command, $count captured lines, exit 37."
            }
        }

        $cases | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $catalog -Encoding utf8
        'PASS recorded and ran eight 1.0.0 controls across two engines, three snapshot tiers and two storage modes.'
    }
    'Migrate' {
        $ctl = Get-Starter -Manager
        Test-GuestRegistration $ctl $false
        $prior = [IO.File]::ReadAllText($ledger)
        foreach ($case in $cases) {
            Test-Copy $case
        }

        'PASS eight original EXEs, eight prewarm layers, eight SHA-256 matches and eight explicit runtime upgrades.'
        Test-Replacement $cases[0]
        Test-Policies
        Assert-Guest ([IO.File]::ReadAllText($ledger) -ceq $prior) 'Editing triggered task execution.'
        Test-ClientPool -Legacy
    }
    'WithoutModule' {
        foreach ($case in $cases) {
            foreach ($variant in '-warm', '-plain', '-current') {
                Test-SavedRun $case $variant
            }
        }

        'PASS all 24 converted tasks ran after removal, including eight cold fallbacks.'
    }
    'ReinstallOld' {
        foreach ($case in $cases) {
            $path = "$data\$($case.Name)"
            Assert-Refusal { Get-Starter "$path-warm.exe" } 'prewarm policy in the original module'
            Assert-Refusal { Get-Starter "$path-current.exe" } 'a newer standalone runtime in the original module'
            $inputFile = "$path-plain.exe"
            Assert-Guest ((Get-FileHash $inputFile).Hash -ceq $case.Hash) 'Restored file changed after uninstall.'
            $start = Get-Starter $inputFile
            $copy = Set-Starter $inputFile -WindowMode Hidden -OutputFile "$path-edited.exe"
            $after = Get-Starter $copy
            Assert-Guest ($start.TaskId -ceq $after.TaskId -and $start.TaskId -ceq $case.ScriptId -and
                $after.WindowMode -eq 'Hidden' -and (Get-Starter $copy -Command) -ceq $case.Script) 'Old module cannot edit the result.'
            if ($case.Mode -eq 'Command') {
                $count = Test-HiddenCommand $case $copy.FullName
                Assert-Guest ($count -eq $case.HiddenLines) 'Hidden output changed relative to the original 1.0.0 control.'
                "PASS restored hidden $($case.Target) command, $count captured lines, exit 37."
            }

            $null = Set-Starter $copy.FullName -WindowMode Auto -InPlace
            $normal = Get-Starter $copy
            Assert-Guest ($normal.TaskId -ceq $start.TaskId -and $normal.WindowMode -eq 'Auto') 'Old module did not restore Auto.'
            Test-SavedRun $case '-edited'
        }

        Assert-Guest ((Get-Starter "$data\original.exe").TaskId -ceq $cases[0].ScriptId -and
            (Get-FileHash "$data\original.exe").Hash -ceq $cases[0].Hash) 'Restoring the original failed.'
        'PASS 1.0.0 reopened and edited all eight restored originals, recognized the backup and rejected both newer launchers.'
    }
}

Assert-Guest ($global:ConversionLeft.Count -eq -1 -and $env:PUSHPIN_CONVERSION_TAG -ceq 'caller' -and
    ![IO.File]::Exists($env:PUSHPIN_CONVERSION_LEDGER)) 'The caller changed or a task used its environment.'
