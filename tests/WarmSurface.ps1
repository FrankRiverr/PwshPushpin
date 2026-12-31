param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopFixture.ps1" $Root

$env:CALLER = 'frozen'
. "$PSScriptRoot\WarmHandleProbe.ps1"
Get-Content -LiteralPath "$Root\handles.txt"
$job = New-Starter -Prewarm {
    [pscustomobject]@{ Label = '漢字 Ω'; Name = $env:CALLER; Count = $args.Count }
    $env:CALLER = 'inside'
    cmd.exe /d /c 'exit 37'
} -OutputFile .\surface.exe -OutputMode Result

$env:CALLER = 'outside'
$normal = & $job.FullName
Assert-Warm ($LASTEXITCODE -eq 37 -and $normal.Complete) 'ordinary invocation'
$slot = New-SharedSlot pwsh
try {
    $result = & $job.FullName
    Assert-Warm ($LASTEXITCODE -eq 37 -and $result.ExitCode -eq 37 -and $result.Output[0].Label -ceq $normal.Output[0].Label -and
        $result.Output[0].Name -ceq 'frozen' -and !$result.Output[0].Count -and $env:CALLER -ceq 'outside') 'default PowerShell surface'
    "Direct assignment hit=$($slot.Committed) status=$($slot.State) $($slot.Diagnostic)"
    Wait-WarmComplete $slot
    Assert-Warm ($result.ProcessId -eq $slot.WorkerId) 'direct assignment'
} finally {
    $slot.Dispose()
}

$job = New-Starter -Prewarm {
    [Console]::In.ReadToEnd().Trim()
    [Console]::IsInputRedirected
    cmd.exe /d /c 'exit 17'
} -OutputFile .\pipeline.exe -OutputMode Result

$normal = 'hello' | & $job.FullName
$slot = New-SharedSlot pwsh
try {
    $result = 'hello' | & $job.FullName
    Assert-Warm ($LASTEXITCODE -eq 17 -and $result.ExitCode -eq 17 -and $result.Output[0] -ceq 'hello' -and
        ($normal.Output -join '/') -ceq ($result.Output -join '/')) 'PowerShell pipeline'
    "Pipeline hit=$($slot.Committed)"
    Assert-Warm $slot.Committed 'real pipeline used a ready worker'
    if ($slot.Committed) {
        Wait-WarmComplete $slot
        Assert-Warm ($result.ProcessId -eq $slot.WorkerId) 'pipeline worker identity'
    }
} finally {
    $slot.Dispose()
}

$separate = New-Starter -Prewarm { $env:CALLER = 'applied' } -Snapshot Light -OutputFile .\same.exe
$slot = New-SharedSlot pwsh
try {
    $null = Invoke-Starter $separate.FullName -WhatIf
    Assert-Warm (!$slot.Committed -and $env:CALLER -ceq 'outside') 'WhatIf does not lease'
    $null = Invoke-Starter $separate.FullName -InSession -Confirm:$false
    Assert-Warm (!$slot.Committed -and $env:CALLER -ceq 'applied') 'InSession remains in the caller'
} finally {
    $slot.Dispose()
}

"PASS warm surface $script:checks"
