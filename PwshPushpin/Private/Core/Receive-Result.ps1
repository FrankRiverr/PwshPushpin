<#
.SYNOPSIS
Run a trusted Pushpin task and collect its results.
.DESCRIPTION
Invoke-Starter [-Path] <file.exe> [-StandardInput <data>] [options]
Invoke-Starter [-Path] <file.exe> -InSession
Invoke-Starter -Help
.PARAMETER Path
Path to a saved Pushpin EXE. By default the task runs in
a separate PowerShell process with its recorded environment.
.PARAMETER Prewarm
Try the local manager for this invocation, including trusted 1.0.0 tasks.
Use -Prewarm:$false to force ordinary startup. By default use the saved policy.
.PARAMETER Group
Select the task group for this run and enable prewarm. Leaves the EXE unchanged.
.PARAMETER StandardInput
Send a UTF-8 string or a byte array to standard input.
Use Auto or Hidden mode. This does not add arguments.
.PARAMETER WindowMode
Override the saved mode for this run. Auto follows the
launch context. Hidden runs noninteractively. Current
shares the console while keeping the process isolated.
NewConsole uses a separate system console. NewWindow
uses Windows Terminal (wt.exe). Selecting a mode clears
KeepOpen for this run unless requested again.
.PARAMETER CreateWindow
Shortcut for NewConsole. Do not combine with -WindowMode.
.PARAMETER KeepOpen
Keep the independent shell open after the task completes.
Use NewConsole or NewWindow. If needed, -KeepOpen alone
selects NewConsole. Use -KeepOpen:$false to override a
saved setting. Type 'sti help' in the retained shell.
.PARAMETER Replay
Replay captured output and diagnostic streams in order
after completion. This replaces the usual result object.
.PARAMETER InSession
Run in this pwsh session and return script output directly.
Changes to the environment, location and explicit globals
can persist even on failure. Use this switch alone with
the path. Requires a compatible same-engine Auto or Current
task without KeepOpen, profiles, elevation or explicit exit.
Use isolation for Full snapshots or saved module, function
or DLL bindings.
A conflicting command stops the task before it starts and
restores the previous directory and environment entries.
.PARAMETER WhatIf
Read the package and preview the action without applying
its environment or executing its commands.
.PARAMETER Confirm
Ask before running the task or applying its environment.
.PARAMETER Help
Show this help without opening or executing a task.
.EXAMPLE
$result = Invoke-Starter .\demo.exe
$result.Output
$result.ExitCode
.EXAMPLE
Invoke-Starter .\demo.exe -WindowMode Hidden -StandardInput 'hello' -Replay
.EXAMPLE
Invoke-Starter .\demo.exe -InSession -WhatIf
.NOTES
The default report includes Output, EnvironmentChanges and ExitCode.
Isolated runs also set $LASTEXITCODE. An elevated task needs an elevated caller.
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Run')]
param(
    [Parameter(Mandatory, Position = 0, ParameterSetName = 'Run')]
    [Parameter(Position = 0, ParameterSetName = 'Help')][string]$Path,
    [Parameter(Position = 1)][AllowNull()][AllowEmptyString()][object]$StandardInput,
    [ValidateSet('Auto', 'Current', 'Hidden', 'NewConsole', 'NewWindow')][string]$WindowMode,
    [switch]$Prewarm, [ValidateNotNullOrEmpty()][string]$Group,
    [switch]$CreateWindow, [switch]$KeepOpen, [switch]$Replay, [switch]$InSession,
    [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
)

if ($MyInvocation.InvocationName -eq '.') {
    throw 'Call Invoke-Starter normally. Dot-sourcing would expose private helpers.'
}

if ($PSCmdlet.ParameterSetName -eq 'Help') {
    & "$PSScriptRoot\Show-Help.ps1" $MyInvocation.MyCommand 'Invoke-Starter'
    return
}

$callerAction = $ErrorActionPreference
$ErrorActionPreference = 'Stop'

$script:PushpinRoot = [IO.Path]::GetFullPath("$PSScriptRoot\..\..")
. "$PSScriptRoot\Package.ps1"
. "$PSScriptRoot\WindowPolicy.ps1"

$file = Resolve-PushpinPath $Path
$package = Read-PushpinPackage $file
if ($InSession) {
    foreach ($flag in 'Prewarm', 'Group', 'StandardInput', 'WindowMode', 'CreateWindow', 'KeepOpen', 'Replay') {
        if ($PSBoundParameters.ContainsKey($flag)) {
            throw "Cannot combine -InSession and -$flag."
        }
    }

    if (!$PSCmdlet.ShouldProcess($file, 'Apply saved environment and run in this PowerShell session, retaining changes')) {
        return
    }

    & "$PSScriptRoot\Apply-Session.ps1" $package $callerAction
    return
}

$targetGroup = Resolve-PushpinGroup $PSBoundParameters $package.Group $package.Data.Administrator
if (!$PSCmdlet.ShouldProcess($file, 'Run isolated Pushpin task')) {
    return
}

$policy = Resolve-PushpinPolicy $PSBoundParameters $package.WindowMode $package.KeepOpen
$text = $false
$payload = $null
if ($PSBoundParameters.ContainsKey('StandardInput')) {
    if ($policy.Mode -notin 'Hidden', 'Auto') {
        throw 'An interactive task reads its own console.'
    }

    if ($StandardInput -is [byte[]]) {
        $payload = $StandardInput
    } elseif ($StandardInput -is [string] -or $null -eq $StandardInput) {
        $text = $true
        $payload = [Text.Encoding]::UTF8.GetBytes([string]$StandardInput)
    } else {
        throw 'StandardInput accepts UTF-8 text or bytes.'
    }
}

# Trust only this module's runtime. Never load the target as an assembly.
$receipt = [PwshPushpin.Runtime.RuntimeHost]::RunManaged($package, $policy.Mode, $policy.Keep, $true, $payload, $text, $targetGroup)
$xml = [PwshPushpin.Runtime.ReportWriter]::Compose($receipt, $package, $file)
$result = [Management.Automation.PSSerializer]::Deserialize($xml)
$global:LASTEXITCODE = $receipt.Code
if (!$Replay) {
    $result
} else {
    if (!$result.Complete) {
        throw "Pushpin did not complete. $($result.ReportError) $($result.Errors)"
    }

    $ErrorActionPreference = $callerAction

    foreach ($eventItem in $result.Events) {
        $item = $result.($eventItem.Stream)[$eventItem.Index]
        switch ($eventItem.Stream) {
            'Output' {
                $PSCmdlet.WriteObject($item, $false)
            }

            'Warnings' {
                $PSCmdlet.WriteWarning([string]$item)
            }

            'Verbose' {
                $PSCmdlet.WriteVerbose([string]$item)
            }

            'Debug' {
                $PSCmdlet.WriteDebug([string]$item)
            }

            'Information' {
                $message = if ($null -ne $item.MessageData) {
                    $item.MessageData
                } else {
                    [string]$item
                }

                $PSCmdlet.WriteInformation($message, [string[]]$item.Tags)
            }

            'Progress' {
                $PSCmdlet.WriteProgress($item)
            }

            'Errors' {
                if ($item -isnot [Management.Automation.ErrorRecord]) {
                    $reason = if ($item.Exception.Message) {
                        $item.Exception.Message
                    } else {
                        [string]$item
                    }

                    $item = [Management.Automation.ErrorRecord]::new([Exception]::new($reason), [string]$item.FullyQualifiedErrorId,
                        [Management.Automation.ErrorCategory]::NotSpecified, $item.TargetObject)
                }

                $PSCmdlet.WriteError($item)
            }
        }
    }

    if ($result.StandardOutputBytes.Length) {
        [Console]::OpenStandardOutput().Write($result.StandardOutputBytes, 0, $result.StandardOutputBytes.Length)
    }

    if ($result.StandardErrorBytes.Length) {
        [Console]::OpenStandardError().Write($result.StandardErrorBytes, 0, $result.StandardErrorBytes.Length)
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    exit $receipt.Code
}
