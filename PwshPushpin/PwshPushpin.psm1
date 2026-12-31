if (!$IsWindows) {
    throw 'This module targets Windows pwsh.'
}

# Only inspect live bindings here. Command discovery can auto-import another module.
& {
    $items = $ExecutionContext.SessionState.InvokeProvider.Item
    $loaded = Microsoft.PowerShell.Core\Get-Module

    foreach ($name in 'Get-Starter', 'New-Starter', 'Set-Starter', 'Invoke-Starter') {
        foreach ($provider in 'Function', 'Alias') {
            $path = $provider + ':' + $name
            if ($items.Exists($path, $false, $true)) {
                $current = $items.Get([string[]]@($path), $false, $true)[0]
                if ($current.ModuleName -ne 'PwshPushpin') {
                    throw "PwshPushpin command conflict: $name. The existing binding was kept."
                }
            }
        }

        foreach ($existing in $loaded) {
            if ($existing.ExportedCmdlets.ContainsKey($name)) {
                throw "PwshPushpin command conflict: $name."
            }
        }
    }
}

$script:PushpinRoot = $PSScriptRoot
. "$PSScriptRoot\Private\PathManager\PathManager.ps1"
. "$PSScriptRoot\Private\PathManager\SnapshotGraph.ps1"
. "$PSScriptRoot\Private\PathManager\SnapshotPolicy.ps1"
. "$PSScriptRoot\Private\PathManager\VariableBindings.ps1"
. "$PSScriptRoot\Private\PathManager\SessionSnapshot.ps1"
. "$PSScriptRoot\Private\PathManager\Save-CommandBindings.ps1"
. "$PSScriptRoot\Private\PathManager\FullSnapshot.ps1"

. "$PSScriptRoot\Private\Core\WindowPolicy.ps1"
. "$PSScriptRoot\Private\Core\Package.ps1"
. "$PSScriptRoot\Private\Core\TaskFactory.ps1"
. "$PSScriptRoot\Private\Core\DraftSession.ps1"
. "$PSScriptRoot\Private\ScriptReader\Read-ScriptDraft.ps1"

. "$PSScriptRoot\Public\New-Starter.ps1"
. "$PSScriptRoot\Public\Set-Starter.ps1"
. "$PSScriptRoot\Public\Get-Starter.ps1"

Set-Alias -Scope Script -Name Invoke-Starter -Value "$PSScriptRoot\Private\Core\Receive-Result.ps1"
Export-ModuleMember -Function Get-Starter,New-Starter,Set-Starter -Alias Invoke-Starter
