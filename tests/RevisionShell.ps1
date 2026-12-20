param([string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Use the private test terminal.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
Import-Module PSReadLine
Import-Module PwshPushpin
Set-PSReadLineOption -EditMode Windows -HistorySavePath "$Root\history.txt" -HistorySaveStyle SaveIncrementally -PredictionSource History -HistoryNoDuplicates
Set-PSReadLineKeyHandler -Key Tab -Function Complete

function global:prompt {
    'PS Trial> '
}

function global:Test-EnterKeys {
    # Confirm that ConPTY sends two physically distinct events to this terminal.
    [Console]::WriteLine('KEYS_READY')
    $first = [Console]::ReadKey($true)
    $second = [Console]::ReadKey($true)
    [Console]::WriteLine("KEYS_$($first.Key)_$($first.Modifiers)_$($second.Key)_$($second.Modifiers)")
}

function global:Test-Revision([string]$Case) {
    [Console]::Clear()
    if ($Case -eq 'Scroll') {
        [Console]::SetCursorPosition(0, [Console]::BufferHeight - 2)
    }

    if ($Case -eq 'Borrowed') {
        [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory('Write-Output ANCHOR')
    }

    $before = [Microsoft.PowerShell.PSConsoleReadLine]::GetHistoryItems().Count
    if ($Case -in 'Package', 'Parsing') {
        $null = New-Starter -OutputFile .\revised.exe -DraftHistory:$false
        $draft = Get-Starter .\revised.exe -Command
    } else {
        $draft = & (Get-Module PwshPushpin) {
            param($borrow) Read-ScriptDraft -DraftHistory:$borrow
        } ($Case -eq 'Borrowed')
    }

    $ui = $Host.UI.RawUI
    $bounds = [System.Management.Automation.Host.Rectangle]::new(0, 0, $ui.BufferSize.Width - 1, $ui.BufferSize.Height - 1)
    $cells = $ui.GetBufferContents($bounds)
    $screen = ( -join ($cells | ForEach-Object { $_.Character })).TrimEnd()
    $execution = $null
    if ($Case -eq 'Parsing') {
        $report = Invoke-Starter .\revised.exe
        if (!$report.Complete -or $report.ExitCode -ne 0) {
            throw 'Script execution failed.'
        }

        $execution = $report.Output -join ','
    }

    $result = [ordered]@{
        Execution       = $execution
        Input           = $draft
        Prompts         = [regex]::Matches($screen, '>>>').Count
        Screen          = $screen
        HistoryIsolated = ($before -eq [Microsoft.PowerShell.PSConsoleReadLine]::GetHistoryItems().Count)
    }

    [IO.File]::WriteAllText("$Root\revision-$Case.json", ($result | ConvertTo-Json))
    [Console]::WriteLine("CHECK_$Case")
}
