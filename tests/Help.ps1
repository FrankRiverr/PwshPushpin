param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp" -or $PWD.Path -ne "$Root\任务 dir") {
    throw 'Use the isolated test process.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$names = 'New-Starter', 'Get-Starter', 'Set-Starter', 'Invoke-Starter'
$global:LASTEXITCODE = 47
$startPath = $env:Path
$startSearch = $env:PSModulePath
$helpText = @{}

foreach ($name in $names) {
    $doc = & $name -Help
    if ($doc -isnot [string] -or $doc -notmatch "^$name\r?\n" -or $doc -match '[^\x09\x0a\x0d\x20-\x7e]' -or
        $doc -match 'Receive-Result\.ps1|Show-Help\.ps1' -or $doc -notmatch '(?m)^Examples\r?$' -or
        $doc -notmatch '(?m)^Usage\r?$' -or $doc -notmatch '(?m)^Parameters\r?$') {
        throw "$name help format"
    }

    $helpText[$name] = $doc
    $cmd = Get-Command $name -ListImported
    if ($cmd -is [Management.Automation.AliasInfo]) {
        $cmd = $cmd.ResolvedCommand
    }

    $ast = $cmd.ScriptBlock.Ast
    $block = if ($ast -is [Management.Automation.Language.FunctionDefinitionAst]) {
        $ast.Body
    } else {
        $ast
    }

    $expected = @(foreach ($p in $block.ParamBlock.Parameters) {
            $p.Name.VariablePath.UserPath
        })
    if ($cmd.Parameters.ContainsKey('WhatIf')) {
        $expected += 'WhatIf', 'Confirm'
    }

    foreach ($key in $expected) {
        $pattern = '(?m)^  -' + [regex]::Escape($key) + ' +\S'
        if ([regex]::Matches($doc, $pattern).Count -ne 1) {
            throw "$name is missing a description for $key"
        }

        foreach ($attribute in $cmd.Parameters[$key].Attributes) {
            if ($attribute -is [Management.Automation.ValidateSetAttribute]) {
                foreach ($choice in $attribute.ValidValues) {
                    if (!$doc.Contains($choice)) {
                        throw "$name is missing parameter choice $choice"
                    }
                }
            }
        }
    }

    if ($cmd.Parameters['Help'].ParameterType -ne [switch]) {
        throw "$name must expose a Help switch"
    }

    $line = "$name -He"
    $matchesFound = [Management.Automation.CommandCompletion]::CompleteInput($line, $line.Length, $null)
    if ($matchesFound.CompletionMatches.CompletionText -cnotcontains '-Help') {
        throw "$name completion"
    }

    if ($LASTEXITCODE -ne 47) {
        throw "$name help changed exit status"
    }

    "$name passed for $($expected.Count) options."
}

if ((New-Starter -Help -Reader {
            throw 'reader was called'
        } -OutputFile .\missing\test.exe -Confirm) -cne $helpText['New-Starter']) {
    throw 'New help bypass'
}

if ((New-Starter {
            throw 'task ran'
        } -Help -OutputFile .\missing\test.exe) -cne $helpText['New-Starter']) {
    throw 'Block help bypass'
}

if ((Get-Starter .\missing.exe -Command -Help) -cne $helpText['Get-Starter']) {
    throw 'Inspection help bypass'
}

if ((Get-Starter -Manager -Help) -cne $helpText['Get-Starter']) {
    throw 'Manager help bypass'
}

if ((Set-Starter -Help -Path .\missing.exe -WindowMode Hidden -KeepOpen -Confirm) -cne $helpText['Set-Starter']) {
    throw 'Set help bypass'
}

if ((Invoke-Starter -Path .\missing.exe -InSession -Help -Confirm) -cne $helpText['Invoke-Starter']) {
    throw 'Execution help bypass'
}

if ($LASTEXITCODE -ne 47 -or $env:Path -cne $startPath -or $env:PSModulePath -cne $startSearch -or $PWD.Path -ne "$Root\任务 dir") {
    throw 'Caller state changed'
}

if ((Get-ChildItem -Force) -or (Get-Module PSReadLine) -or
    ([AppDomain]::CurrentDomain.GetAssemblies().GetName().Name -contains 'Pushpin.ScriptReader')) {
    throw 'Help created files or loaded the editor'
}

if ((Get-Module PwshPushpin).ExportedCommands.Count -ne 4 -or (Test-Path Function:Show-Help)) {
    throw 'Private helper leaked'
}

$parameter = Microsoft.PowerShell.Core\Get-Help New-Starter -Parameter Snapshot
if ($parameter.description.Text -notmatch 'Auto \(default\)') {
    throw 'Native help did not find the snapshot description'
}

"PASS English help, completion and side-effect checks."
exit 0
