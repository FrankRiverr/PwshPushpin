param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopFixture.ps1" $Root

function Compare-Receipt {
    param($Reference, $Actual, $Slot)

    Assert-Warm ($Actual.ProcessId -eq $Slot.WorkerId -and $Reference.ProcessId -ne $Actual.ProcessId) 'engine process identity'
    foreach ($name in 'TaskId', 'PushpinPath', 'ExitCode', 'LauncherExitCode', 'LastNativeExitCode', 'Complete', 'Started',
            'Succeeded', 'Engine', 'DefaultWindowMode', 'RequestedWindowMode', 'ActualWindowMode', 'WindowRetained',
            'StandardStreamsCaptured', 'StandardOutput', 'StandardError', 'ReportError', 'StartDirectory', 'EndDirectory') {
        Assert-Warm ($Reference.$name -ceq $Actual.$name) "receipt field $name $($Reference.$name) / $($Actual.$name)"
    }

    foreach ($name in 'Output', 'EnvironmentChanges', 'Warnings', 'Errors', 'Verbose', 'Debug', 'StandardOutputBytes', 'StandardErrorBytes') {
        $a = ConvertTo-Json -InputObject $Reference.$name -Depth 12 -Compress -WarningAction Ignore
        $b = ConvertTo-Json -InputObject $Actual.$name -Depth 12 -Compress -WarningAction Ignore
        Assert-Warm ($a -ceq $b) "receipt collection $name"
    }
}

$env:DEMO = 'frozen'
$env:DOTNET_PROCESSOR_COUNT = '2'
$env:LIB = '测试 library'
$env:INCLUDE = 'saved header'
$env:WARM_LOG = "$Root\probe.log"
$recordedTemp = $env:TEMP
$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$target = $PWD.Path
$task = {
    [IO.File]::AppendAllText($env:WARM_LOG, "$PID,")
    [pscustomobject]@{
        Label = '漢字 Ω français'
        Value = $env:DEMO
        Count = [Environment]::ProcessorCount
        Lib = $env:LIB
        Include = $env:INCLUDE
        Temp = [IO.Path]::GetTempPath()
        Drive = if ($PSVersionTable.PSVersion.Major -gt 5) { (Get-PSDrive Temp).Root } else { '5.1' }
        Location = $PWD.Path
        ProfileName = [string]$PROFILE
        Engine = $PSVersionTable.PSEdition
        ModulePath = $env:PSModulePath
        Arguments = $args.Count
    }

    $env:DEMO = 'inside'
    $env:LIB = $null
    $env:NEW_WARM_VALUE = 'created'
    'second output'
    cmd.exe /d /c 'exit 37'
}

$cases = foreach ($engine in 'pwsh', 'powershell') {
    foreach ($output in 'Command', 'Object', 'Result') {
        foreach ($mode in 'Auto', 'Hidden') {
            $name = "$engine-$output-$mode"
            $file = New-Starter -Prewarm $task -Engine $engine -OutputMode $output -WindowMode $mode -Snapshot Auto -OutputFile ".\$name.exe"
            [pscustomobject]@{ Label = $name; Engine = $engine; Output = $output; Path = $file.FullName }
        }
    }
}

$env:DEMO = 'caller'
$env:LIB = 'caller lib'
$env:INCLUDE = 'caller include'
$env:TEMP = $env:TMP = [IO.Directory]::CreateDirectory("$Root\temporary B").FullName
Set-Location -LiteralPath "$Root\移动后"
foreach ($item in $cases) {
    [IO.File]::WriteAllText($env:WARM_LOG, '')
    $before = Invoke-WarmProbe $item.Path
    Assert-Warm ($before.Code -eq 37) "$($item.Label) ordinary $($before.Code) $($before.Error)"
    if ($item.Output -eq 'Object') {
        $reservation = New-SharedSlot $item.Engine
        try {
            $repeat = Invoke-WarmProbe $item.Path
            Assert-Warm ($reservation.State -eq 'Ready' -and !$reservation.Committed) 'cold-only path preserves the slot'
        } finally {
            $reservation.Dispose()
        }

        Assert-Warm ($repeat.Code -eq $before.Code -and $repeat.OutHash -ceq $before.OutHash -and $repeat.ErrHash -ceq $before.ErrHash) 'unmodified cold-only path'
        "$($item.Label) ordinary only, output=$($repeat.Length)"
        continue
    }

    $slot = New-SharedSlot $item.Engine
    try {
        $observed = [IO.File]::ReadAllText($env:WARM_LOG).Split(',', [StringSplitOptions]::RemoveEmptyEntries)
        Assert-Warm ($observed.Length -eq 1) 'no execution while waiting'
        $after = Invoke-WarmProbe $item.Path
        Wait-WarmComplete $slot
        Assert-Warm ($before.Code -eq $after.Code -and $before.ErrHash -ceq $after.ErrHash) "$($item.Label) native code and stderr"
        $observed = [IO.File]::ReadAllText($env:WARM_LOG).Split(',', [StringSplitOptions]::RemoveEmptyEntries)
        Assert-Warm ($observed.Length -eq 2 -and $observed[1] -eq $slot.WorkerId) 'one execution by the reserved worker'
        if ($item.Output -eq 'Result') {
            $a = ConvertFrom-WarmXml $before.Out
            $b = ConvertFrom-WarmXml $after.Out
            Compare-Receipt $a $b $slot
            Assert-Warm ($b.Output[0].Value -ceq 'frozen' -and $b.Output[0].Location -ceq $target -and
                $b.Output[0].Arguments -eq 0 -and $b.Output[0].Temp.TrimEnd('\') -eq $recordedTemp) 'environment and working directory'
            if ($item.Engine -eq 'pwsh') {
                Assert-Warm ($b.Output[0].Count -eq 2 -and $b.Output[0].Drive.TrimEnd('\') -eq $recordedTemp) 'startup-only .NET and Temp drive'
            }
        } else {
            if ($before.OutHash -cne $after.OutHash) {
                [IO.File]::WriteAllText("$Root\$($item.Label).cold.txt", $before.Out)
                [IO.File]::WriteAllText("$Root\$($item.Label).warm.txt", $after.Out)
            }

            $visible = if ($item.Label.EndsWith('-Hidden')) { $before.Length -eq 0 } else { $before.Length -gt 0 }
            Assert-Warm ($before.OutHash -ceq $after.OutHash -and $visible) "$($item.Label) bytewise output $($before.Length)/$($after.Length)"
        }

        Assert-Warm ($env:DEMO -ceq 'caller' -and $env:LIB -ceq 'caller lib' -and !$env:NEW_WARM_VALUE) 'caller isolation'
        "$($item.Label) cold=$($before.Ms) hit=$($after.Ms) code=$($after.Code)"
    } finally {
        $slot.Dispose()
    }
}

$env:TEMP = $env:TMP = $recordedTemp
foreach ($engine in 'pwsh', 'powershell') {
    $ioFile = New-Starter -Prewarm {
        [Console]::In.ReadToEnd()
        Write-Warning 'unicode Δ'
        [Console]::Error.Write('native stderr')
        [Console]::Out.Write('native stdout')
        $env:NEW_WARM_VALUE = 'created'
        cmd.exe /d /c 'exit 55'
        exit 19
    } -Engine $engine -OutputFile ".\$engine-text.exe"

    $expected = Invoke-Starter $ioFile.FullName -StandardInput '输入 λ'
    $slot = New-SharedSlot $engine
    try {
        $actual = Invoke-Starter $ioFile.FullName -StandardInput '输入 λ'
        Assert-Warm ($LASTEXITCODE -eq 19 -and $actual.LastNativeExitCode -eq 55 -and $actual.Output[0] -ceq '输入 λ') 'text, status and streams'
        Wait-WarmComplete $slot
        Compare-Receipt $expected $actual $slot
    } finally {
        $slot.Dispose()
    }

    $binary = New-Starter -Prewarm {
        [Console]::OpenStandardInput().ReadByte()
        cmd.exe /d /c 'exit 61'
        exit 0
    } -Engine $engine -OutputFile ".\$engine-bytes.exe"
    $data = [byte[]]@(255, 0, 33)
    $expected = Invoke-Starter $binary.FullName -StandardInput $data
    $slot = New-SharedSlot $engine
    try {
        $actual = Invoke-Starter $binary.FullName -StandardInput $data
        Assert-Warm ($LASTEXITCODE -eq 0 -and $actual.Output[0] -eq 255) 'binary input and explicit zero'
        Wait-WarmComplete $slot
        Compare-Receipt $expected $actual $slot
    } finally {
        $slot.Dispose()
    }
}

"PASS warm parity $script:checks"
