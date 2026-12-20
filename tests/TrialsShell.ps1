param([string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Use the private test terminal.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
Import-Module PSReadLine
Import-Module PwshPushpin
Set-PSReadLineOption -EditMode Windows -HistorySavePath "$Root\history.txt" -HistorySaveStyle SaveIncrementally -PredictionSource History
Set-PSReadLineKeyHandler -Key F5 -Function BeginningOfLine

function global:prompt {
    'PS Trial> '
}

function global:Test-Trial([string]$Case) {
    [Console]::Clear()
    $destination = "$Root\任务 dir\$Case.exe"
    $before = [Microsoft.PowerShell.PSConsoleReadLine]::GetHistoryItems().Count
    $env:PUSHPIN_TRIAL = 'outer'
    $localProbe = 'caller-value'
    $global:LASTEXITCODE = 82
    $params = @{WindowMode = 'Auto' }

    if ($Case -eq 'Edit') {
        $params = @{WindowMode = 'Hidden' }
    }

    $items = @(New-Starter -OutputFile $destination @params)
    $record = [ordered]@{
        Count    = $items.Count
        Outer    = $env:PUSHPIN_TRIAL
        Last     = $global:LASTEXITCODE
        Isolated = ($before -eq [Microsoft.PowerShell.PSConsoleReadLine]::GetHistoryItems().Count)
        Leaks    = [IO.Directory]::GetFiles("$Root\任务 dir", '.pushpin-trial-*').Length + [IO.Directory]::GetFiles("$Root\temp", '.pushpin-trial-*').Length
    }

    if ($items.Count) {
        $record.Input = Get-Starter $items[0] -Command
        $record.Mode = (Get-Starter $items[0]).WindowMode
        $record.Hash = (Get-FileHash -LiteralPath $destination).Hash
    }

    [IO.File]::WriteAllText("$Root\$Case.json", ($record | ConvertTo-Json))
    [Console]::WriteLine("CHECK_$Case")
}
