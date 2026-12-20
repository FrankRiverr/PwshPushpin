#Requires -Version 7.3
param([switch]$DraftHistory = $true, [Action[string, string]]$OnRun)

function Read-PushpinDraft {
    [CmdletBinding()]
    param([switch]$DraftHistory = $true, [Action[string, string]]$OnRun)

    if (!$IsWindows -or $Host.Name -ne 'ConsoleHost' -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        throw 'Use an interactive Windows pwsh console.'
    }

    if (!(Get-Module -Name PSReadLine) -or [Microsoft.PowerShell.PSConsoleReadLine].Assembly.GetName().Version -ne [version]'2.4.5.0') {
        throw 'Interactive recording requires PSReadLine 2.4.5. Supply -ScriptBlock or -Reader for other hosts.'
    }

    if (!('PwshPushpin.ScriptReader.DraftInput' -as [type])) {
        $null = [Reflection.Assembly]::LoadFrom([IO.Path]::Combine($PSScriptRoot, 'Pushpin.ScriptReader.dll'))
    }

    # The command may span lines, use a function/alias, or have been excluded by
    # the outer history handler. Let the editor compare the actual line to its tail.
    $invocation = $null
    if ($DraftHistory) {
        foreach ($frame in Get-PSCallStack) {
            if ($frame.ScriptName) {
                continue
            }

            $text = $frame.Position.StartScriptPosition.GetFullScript()
            if ($text) {
                $invocation = $text
            }
        }
    }

    $result = [PwshPushpin.ScriptReader.DraftInput]::Read($Host.Runspace, $ExecutionContext, $invocation, [bool]$DraftHistory, $OnRun)
    if ($null -ne $result) {
        return $result
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Read-PushpinDraft -DraftHistory:$DraftHistory -OnRun $OnRun
}
