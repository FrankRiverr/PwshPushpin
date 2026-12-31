param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopFixture.ps1" $Root

$env:DEMO = 'record'
$env:PROBE_IMPORT = "$Root\imports.txt"
$global:SharedRecord = @{Counter = 6; Label = '一二三'}
$global:SharedRecord.Linked = $global:SharedRecord
$otherRecord = $global:SharedRecord
$script:PSDefaultParameterValues['Get-ChildItem:Force'] = $true
function global:Get-LocalAnswer {
    $global:SharedRecord.Counter++
    $global:SharedRecord.Counter
}

Set-Alias -Scope Global -Name local-answer -Value Get-LocalAnswer
$module = "$Root\StateProbe.psm1"
[IO.File]::WriteAllText($module, @'
[IO.File]::AppendAllText($env:PROBE_IMPORT, "$PID,")
$script:Value = 2
function Get-ProbeValue { $script:Value }
function Set-ProbeValue([int]$Number) { $script:Value = $Number }
Export-ModuleMember -Function Get-ProbeValue, Set-ProbeValue
'@, [Text.UTF8Encoding]::new($true))
Import-Module $module -Scope Global
Set-ProbeValue 79
$dll = "$Root\PrewarmStateFixture.dll"
Add-Type -TypeDefinition 'namespace PrewarmStateFixture {public static class Fields {public static int Number;}}' -OutputAssembly $dll
$null = [Reflection.Assembly]::LoadFrom($dll)
[PrewarmStateFixture.Fields]::Number = 81
$full = New-Starter -Prewarm {
    $aliasName = 'local-' + 'answer'
    & $aliasName
    [object]::ReferenceEquals($global:SharedRecord, $otherRecord)
    [object]::ReferenceEquals($global:SharedRecord.Linked, $otherRecord)
    $otherRecord.Label
    Get-ProbeValue
    [PrewarmStateFixture.Fields]::Number
    $PSDefaultParameterValues['Get-ChildItem:Force']
    $env:DEMO
    $env:DEMO = 'worker'
    [PrewarmStateFixture.Fields]::Number = 0
    Set-ProbeValue 0
} -Snapshot Full -OutputMode Result -OutputFile .\full.exe -WarningAction SilentlyContinue

$env:DEMO = 'after'
$global:SharedRecord.Counter = 199
Set-ProbeValue 111
[PrewarmStateFixture.Fields]::Number = 222
[IO.File]::WriteAllText($env:PROBE_IMPORT, '')
$first = Invoke-WarmProbe $full.FullName
$ref = ConvertFrom-WarmXml $first.Out
$goal = '7/True/True/一二三/79/81/True/record'
Assert-Warm ($ref.Complete -and ($ref.Output -join '/') -ceq $goal) "full baseline $($ref.Output -join '/') $($ref.Errors) $($ref.ReportError)"
foreach ($channel in 'Exe', 'Invoke') {
    [IO.File]::WriteAllText($env:PROBE_IMPORT, '')
    $slot = New-SharedSlot pwsh
    try {
        Assert-Warm (![IO.File]::ReadAllText($env:PROBE_IMPORT)) 'no early module imports'
        foreach ($file in 'Task.ps1', 'Functions.ps1', 'Session.dat') {
            Assert-Warm (![IO.File]::Exists("$($slot.DirectoryName)\$file")) "no early $file"
        }

        if ($channel -eq 'Exe') {
            $r = Invoke-WarmProbe $full.FullName
            $result = ConvertFrom-WarmXml $r.Out
        } else {
            $result = Invoke-Starter $full.FullName
        }

        Wait-WarmComplete $slot
        Assert-Warm ($result.ProcessId -eq $slot.WorkerId -and $result.Complete -and ($result.Output -join '/') -ceq $goal) 'full snapshot and fresh state'
        Assert-Warm ([IO.File]::ReadAllText($env:PROBE_IMPORT) -ceq "$($slot.WorkerId),") 'single module import in the execution process'
        Assert-Warm ($env:DEMO -eq 'after' -and $global:SharedRecord.Counter -eq 199 -and (Get-ProbeValue) -eq 111 -and
            [PrewarmStateFixture.Fields]::Number -eq 222) 'parent state intact'
    } finally {
        $slot.Dispose()
    }
}

foreach ($engine in 'pwsh', 'powershell') {
    $probe = New-Starter -Prewarm {
        [pscustomobject]@{
            Modules = @(Get-Module | ForEach-Object { $_.Name + '/' + $_.Version } | Sort-Object)
            Env = @(Get-ChildItem Env: | ForEach-Object { $_.Name + '=' + $_.Value } | Sort-Object)
            Variables = @(Get-Variable -Name '*' | Select-Object -ExpandProperty Name | Sort-Object)
            Functions = @(Get-ChildItem Function: | Select-Object -ExpandProperty Name | Sort-Object)
            Aliases = @(Get-ChildItem Alias: | Select-Object -ExpandProperty Name | Sort-Object)
            Drives = @(Get-PSDrive | ForEach-Object { $_.Name + '/' + $_.Root } | Sort-Object)
            Assemblies = @([AppDomain]::CurrentDomain.GetAssemblies() | Where-Object { !$_.IsDynamic } | ForEach-Object { $_.GetName().Name } | Sort-Object)
        }
    } -Snapshot Auto -Engine $engine -OutputMode Result -OutputFile ".\$engine-inspect.exe"
    $normal = ConvertFrom-WarmXml (Invoke-WarmProbe $probe.FullName).Out
    $slot = New-SharedSlot $engine
    try {
        $hit = ConvertFrom-WarmXml (Invoke-WarmProbe $probe.FullName).Out
        Wait-WarmComplete $slot
        Assert-Warm ($hit.Complete -and $normal.Complete -and $hit.ProcessId -eq $slot.WorkerId) 'runtime probe'
        foreach ($name in 'Modules', 'Env', 'Variables', 'Functions', 'Aliases', 'Drives', 'Assemblies') {
            $diff = @(Compare-Object $normal.Output[0].$name $hit.Output[0].$name -CaseSensitive)
            if ($diff.Count) {
                "$engine $name changes $($diff.Count) $(($diff.InputObject -join ',') -replace '=.*','=<values omitted>')"
            }

            Assert-Warm (!$diff.Count) "$engine $name"
        }
    } finally {
        $slot.Dispose()
    }
}

"PASS warm state $script:checks"
