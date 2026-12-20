function New-Starter {
    <#
    .SYNOPSIS
    Save a fixed PowerShell task and its local context in a Windows EXE.
    .DESCRIPTION
    New-Starter [-OutputFile <file.exe>] [-DraftHistory:$false] [options]
    New-Starter [-ScriptBlock] { <commands> } [options]
    New-Starter -Reader <scriptblock or function name> [options]
    New-Starter -Help
    .PARAMETER ScriptBlock
    Supply the task as a script block. Creation saves the
    commands without running them. Omit both input options
    to open the draft REPL in this terminal. F5 runs in a new process.
    F6 opens a debug console. F7 runs with the saved window policy.
    Ctrl+F5 takes a fresh snapshot and runs. Shift+F5 asks before
    running in this session. These are real runs with side effects.
    F9 saves without running again. F10 discards only the draft.
    .PARAMETER Reader
    Run a custom reader instead of the editor. Return one
    source string or no output to cancel. Excludes -ScriptBlock.
    .PARAMETER DraftHistory
    Browse a copy of the current PSReadLine history in the
    editor. Enabled by default. Use -DraftHistory:$false to
    start empty. Drafts stay out of the parent history.
    .PARAMETER OutputFile
    Destination EXE. Defaults to .\pushpin.exe. The folder
    must exist. An existing recognized Pushpin is replaced.
    .PARAMETER Snapshot
    Auto (default) selects a tier from static dependencies.
    Light   Environment, working directory and basic settings.
    Medium  Adds variables, functions, aliases and modules.
    Max     Adds supported file-backed .NET assemblies.
    A fixed tier fails if a detected dependency needs more.
    .PARAMETER StrictSnapshot
    Fail on snapshot diagnostics that would normally produce
    warnings. Static checks cannot detect every dependency.
    .PARAMETER Engine
    Record the current engine by default. Choose pwsh,
    powershell (5.1) or an absolute path to either EXE.
    .PARAMETER LoadProfile
    Run the target engine's profile at launch. Off by default.
    Profiles can change the saved environment.
    .PARAMETER OutputMode
    Choose how the EXE handles redirected output.
    Command (default) forwards console text and raw streams.
    Object sends PowerShell objects through XML.
    Result returns a report with output, changes and exit code.
    .PARAMETER WindowMode
    Auto (default) follows the launch context.
    Current uses the caller's console in a separate process.
    Hidden runs without an interactive window.
    NewConsole requests a separate system console.
    NewWindow requests a Windows Terminal window via wt.exe.
    .PARAMETER CreateWindow
    Shortcut for NewConsole. Do not combine with -WindowMode.
    .PARAMETER KeepOpen
    Keep an independent shell open after the task finishes.
    Defaults to NewConsole when no mode is specified. Use
    NewConsole or NewWindow. Type 'sti help' in that shell.
    .PARAMETER RunAsAdministrator
    Require elevation when the EXE runs. Invoke-Starter needs
    an already elevated caller for this task.
    .PARAMETER WhatIf
    Preview the destination. Skip the editor, custom reader,
    snapshot and file creation.
    .PARAMETER Confirm
    Ask before collecting input and writing the EXE.
    .PARAMETER Help
    Show this help and return without creating a task.
    .EXAMPLE
    New-Starter -OutputFile .\demo.exe
    .EXAMPLE
    New-Starter { Get-Date } -Snapshot Auto -OutputFile .\date.exe
    .EXAMPLE
    New-Starter { Get-Location } -CreateWindow -KeepOpen -OutputFile .\debug.exe
    .NOTES
    Returns a FileInfo on success. The EXE takes no task arguments.
    Keep it private. Saved commands and function bodies are readable.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Interactive', SupportsShouldProcess)]
    param(
        [Parameter(Mandatory, Position = 0, ParameterSetName = 'Block')][scriptblock]$ScriptBlock,
        [Parameter(Mandatory, ParameterSetName = 'Custom')][ValidateNotNull()][object]$Reader,
        [Parameter(ParameterSetName = 'Interactive')][switch]$DraftHistory = $true,
        [ValidateSet('Command', 'Object', 'Result')][string]$OutputMode = 'Command',
        [ValidateSet('Auto', 'Light', 'Medium', 'Max')][string]$Snapshot = 'Auto',
        [switch]$StrictSnapshot,
        [string]$OutputFile = 'pushpin.exe',
        [ValidateNotNullOrEmpty()][string]$Engine,
        [switch]$LoadProfile,
        [ValidateSet('Auto', 'Current', 'Hidden', 'NewConsole', 'NewWindow')][string]$WindowMode,
        [switch]$KeepOpen, [switch]$CreateWindow, [switch]$RunAsAdministrator,
        [switch]$Help
    )

    if ($Help) {
        & "$script:PushpinRoot\Private\Core\Show-Help.ps1" $MyInvocation.MyCommand 'New-Starter'
        return
    }

    $ErrorActionPreference = 'Stop'
    $policy = Resolve-PushpinPolicy $PSBoundParameters
    $file = Resolve-PushpinPath $OutputFile
    if (!$PSCmdlet.ShouldProcess($file, 'Create a single-file Pushpin')) {
        return
    }

    $exists = [IO.File]::Exists($file)
    if ($exists) {
        $null = Read-PushpinPackage $file
    }

    $context = @{
        Frames             = @(Get-PSCallStack | Select-Object -Skip 1)
        BoundModule        = $ScriptBlock.Module

        Engine             = $Engine
        Snapshot           = $Snapshot
        LoadProfile        = $LoadProfile
        RunAsAdministrator = $RunAsAdministrator

        OutputMode         = $OutputMode
        StrictSnapshot     = $StrictSnapshot
        Policy             = $policy
    }

    if ($PSCmdlet.ParameterSetName -eq 'Interactive') {
        $session = New-PushpinDraftSession $context $file $exists
        $onRun = [Action[string, string]] {
            param($action, $text)
            Invoke-PushpinDraftTrial $session $action $text
        }

        try {
            $source = Read-ScriptDraft -DraftHistory:$DraftHistory -OnRun $onRun
            if ($null -ne $source) {
                Complete-PushpinDraft $session $source
            }
        } finally {
            Clear-PushpinDraftImages $session
        }

        return
    }

    $source = if ($PSCmdlet.ParameterSetName -eq 'Block') {
        $ScriptBlock.ToString()
    } else {
        Read-ScriptDraft -Reader $Reader
    }

    if ($null -eq $source) {
        return
    }

    $package = New-PushpinTaskPackage $context $source
    Write-PushpinPackage $package $file $policy -Replace:$exists
}
