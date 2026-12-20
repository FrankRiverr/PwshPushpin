param([string]$Root)

if ($env:TEMP -ne "$Root\temp") {
    throw 'Use the private test terminal.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
Import-Module PSReadLine
Set-PSReadLineOption -EditMode Windows -HistorySavePath "$Root\history.txt" -HistorySaveStyle SaveIncrementally -PredictionSource History

function global:prompt {
    'PS Trial> '
}

function global:Test-Trial {
    $rows = [Microsoft.PowerShell.PSConsoleReadLine]::GetHistoryItems().CommandLine
    $source = Get-Starter .\applied.exe -Command
    $results = [ordered]@{
        EditorVersion = (Get-Module PSReadLine).Version.ToString()
        Autoloaded    = (Get-Module PwshPushpin).Path.StartsWith("$Root\模块\")
        Source        = ($source -ceq ('Write-Output PREVIOUS' + [char]10 + 'Write-Output ONLY_INSIDE'))
        Multiline     = ((Get-Starter $second -Command) -ceq ('Write-Output IN_SECOND_EDITED' + [char]10 + 'Write-Output LAST'))
        Canceled      = (!(Test-Path .\cancelled.exe))
        History       = (!(($rows -join '|') -match 'ONLY_INSIDE|IN_SECOND|ABANDON'))
        ParentEditor  = ((Get-PSReadLineOption).HistorySavePath -eq "$Root\history.txt")
        Private       = (!(Get-Command Read-PushpinDraft -ListImported -ErrorAction Ignore))
    }

    [IO.File]::WriteAllText("$Root\editor.json", ($results | ConvertTo-Json))
    [Console]::WriteLine('CHECK_COMPLETED')
}
