function Read-ScriptDraft {
    <#
    .SYNOPSIS
    Edit one multiline PowerShell draft with optional explicit trials. Enter and Shift+Enter
    insert LF at the cursor. F9 accepts the entire draft, F10 discards it.
    .PARAMETER DraftHistory
    Let the built-in editor browse a private snapshot of the parent history.
    Newlines do not add history entries.
    .PARAMETER Reader
    A script block or function name. Return one source string or no value to cancel.
    #>
    [CmdletBinding(DefaultParameterSetName = 'BuiltIn')]
    param(
        [Parameter(ParameterSetName = 'BuiltIn')][switch]$DraftHistory = $true,
        [Parameter(ParameterSetName = 'BuiltIn')][Action[string, string]]$OnRun,
        [Parameter(ParameterSetName = 'Custom', Mandatory)][ValidateNotNull()][object]$Reader
    )

    $ErrorActionPreference = 'Stop'
    if ($PSCmdlet.ParameterSetName -eq 'BuiltIn') {
        # Keep the callback in the module's script scope, with the helper
        # defined only for the lifetime of this private function.
        . "$script:PushpinRoot\Private\ScriptReader\Read-PushpinDraft.ps1" -DraftHistory:$DraftHistory -OnRun $OnRun
        Read-PushpinDraft -DraftHistory:$DraftHistory -OnRun $OnRun
        return
    }

    if ($Reader -is [string]) {
        if ($Reader -notmatch '^(?:[\w.-]+\\)?[\w.-]+$') {
            throw 'Supply a reader function name or a script block.'
        }

        $Reader = Get-Command -Name $Reader -CommandType Function, Cmdlet -ErrorAction Stop
    } elseif ($Reader -isnot [scriptblock]) {
        throw 'Supply a reader function name or a script block.'
    }

    $value = & $Reader
    if ($null -eq $value) {
        return
    }

    if ($value -isnot [string]) {
        throw 'A reader must return one source string or no value to cancel.'
    }

    $value
}
