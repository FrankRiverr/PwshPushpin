param([string]$Root)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Use the private test terminal.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
Import-Module PSReadLine
Import-Module PwshPushpin
Set-PSReadLineOption -EditMode Windows -HistorySavePath "$Root\history.txt" -HistorySaveStyle SaveNothing -PredictionSource None -CompletionQueryItems 1000
Set-PSReadLineKeyHandler -Key Tab -Function Complete

function global:prompt {
    'PS Trial> '
}

# Deterministic alternatives even if no other commands on PATH start with ls.
function global:lsProbeAlpha { }

function global:lsProbeBeta { }

function global:Test-Completion([string]$Case) {
    $binding = switch ($Case) {
        'Escape' {
            'PossibleCompletions'
        }

        'Cycle' {
            'TabCompleteNext'
        }

        'Select' {
            'MenuComplete'
        }

        default {
            'Complete'
        }
    }

    Set-PSReadLineKeyHandler -Key Tab -Function $binding
    Set-PSReadLineOption -CompletionQueryItems $(if ($Case -eq 'Query') {
            2
        } else {
            1000
        })
    if ($Case -eq 'Escape') {
        Set-PSReadLineOption -PredictionSource History -PredictionViewStyle ListView
        [Microsoft.PowerShell.PSConsoleReadLine]::AddToHistory('ls old-visible-prediction')
    } else {
        Set-PSReadLineOption -PredictionSource None
    }

    [Console]::Clear()
    $draft = & (Get-Module PwshPushpin) { Read-ScriptDraft }

    $ui = $Host.UI.RawUI
    $bounds = [System.Management.Automation.Host.Rectangle]::new(0, 0, $ui.BufferSize.Width - 1, $ui.BufferSize.Height - 1)
    $screen = $ui.GetBufferContents($bounds)
    $text = -join ($screen | ForEach-Object { $_.Character })
    $checks = [ordered]@{
        Input             = $draft
        Prompts           = [regex]::Matches($text, '>>>').Count
        CandidatesCleared = ($text -notmatch 'lsProbeAlpha|BBSecond.txt|PageItem|PgUp/PgDn|old-visible-prediction|possibilities\?')
        ParentTab         = ((Get-PSReadLineKeyHandler -Chord Tab).Function -eq $binding)
    }

    [IO.File]::WriteAllText("$Root\completion-$Case.json", ($checks | ConvertTo-Json))
    [Console]::WriteLine("CHECK_$Case")
}
