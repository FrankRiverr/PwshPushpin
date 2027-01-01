function Set-Starter {
    <#
    .SYNOPSIS
    Change a saved task's window settings or update its launcher.
    .DESCRIPTION
    Set-Starter [-Path] <file.exe> -OutputFile <copy.exe> <changes>
    Set-Starter [-Path] <file.exe> -InPlace [-BackupFile <original.exe>] <changes>
    Set-Starter -Help
    .PARAMETER Path
    Path to an existing, recognized Pushpin EXE.
    .PARAMETER OutputFile
    Save a copy at an unused EXE path. Choose either this
    option or -InPlace.
    .PARAMETER InPlace
    Replace the original EXE after verifying the new file.
    .PARAMETER BackupFile
    With -InPlace, keep a byte-for-byte copy of the input at an
    unused EXE path. The backup retains the original task ID.
    .PARAMETER WindowMode
    Save a new launch mode. Auto follows the launch context.
    Current shares the console. Hidden runs noninteractively.
    NewConsole requests a separate system console.
    NewWindow uses Windows Terminal (wt.exe).
    Selecting a mode clears KeepOpen unless requested again.
    .PARAMETER CreateWindow
    Shortcut for NewConsole. Do not combine with -WindowMode.
    .PARAMETER KeepOpen
    Keep a separate console open for debugging. Select
    NewConsole or NewWindow. If needed, -KeepOpen alone
    switches to NewConsole. Use -KeepOpen:$false to disable.
    .PARAMETER UpdateDecorator
    Refresh only the prewarm layer on a wrapped EXE. Keep the
    exact standalone file, task ID and group. Use this switch
    on its own with -OutputFile or -InPlace.
    .PARAMETER UpdateRuntime
    Use this module's standalone base. A different base gives
    the task a new ID. The script and snapshot are preserved.
    .PARAMETER RuntimeFrom
    Use a matching current base from a recognized EXE or from templates
    beside PwshPushpin.psd1. The elevation policy must match. A different
    base changes the task ID and keeps the saved command and snapshot.
    An existing published base can stay in place. Creating another
    published base is unsupported. Do not combine with -UpdateRuntime.
    .PARAMETER Prewarm
    Add a prewarm layer around the existing standalone EXE.
    Use -Prewarm:$false to remove it. This restores the exact base
    bytes unless you also change the window policy or base runtime.
    Adding and removing this layer preserve the task ID.
    .PARAMETER Group
    Select a task group and enable prewarm. A group-only change keeps the task ID.
    .PARAMETER WhatIf
    Check the input and preview the destination without writing.
    .PARAMETER Confirm
    Ask before saving the copy or replacing the original file.
    .PARAMETER Help
    Show this help without reading or modifying a task.
    .EXAMPLE
    Set-Starter .\demo.exe -OutputFile .\debug.exe -CreateWindow -KeepOpen
    .EXAMPLE
    Set-Starter .\demo.exe -InPlace -WindowMode Hidden -WhatIf
    .EXAMPLE
    Set-Starter .\demo.exe -InPlace -UpdateRuntime
    .EXAMPLE
    Set-Starter .\demo.exe -Prewarm -OutputFile .\warm.exe
    .EXAMPLE
    Set-Starter .\demo.exe -InPlace -Prewarm -BackupFile .\original.exe
    .EXAMPLE
    Set-Starter .\warm.exe -Prewarm:$false -OutputFile .\restored.exe
    .EXAMPLE
    Set-Starter .\warm.exe -UpdateDecorator -OutputFile .\updated.exe
    .NOTES
    Specify at least one change. This command returns a FileInfo.
    Use New-Starter to change the script or capture a new environment.
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Copy')]
    param(
        [Parameter(Mandatory, Position = 0, ParameterSetName = 'Copy')]
        [Parameter(Mandatory, Position = 0, ParameterSetName = 'Replace')]
        [Parameter(Position = 0, ParameterSetName = 'Help')][string]$Path,
        [Parameter(Mandatory, ParameterSetName = 'Copy')][string]$OutputFile,
        [Parameter(Mandatory, ParameterSetName = 'Replace')][switch]$InPlace,
        [Parameter(ParameterSetName = 'Replace')]
        [ValidateNotNullOrEmpty()][string]$BackupFile,
        [ValidateNotNullOrEmpty()][string]$RuntimeFrom,
        [ValidateSet('Auto', 'Current', 'Hidden', 'NewConsole', 'NewWindow')][string]$WindowMode,
        [switch]$Prewarm, [ValidateNotNullOrEmpty()][string]$Group,
        [switch]$CreateWindow, [switch]$KeepOpen, [switch]$UpdateRuntime, [switch]$UpdateDecorator,
        [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
    )

    if ($PSCmdlet.ParameterSetName -eq 'Help') {
        & "$script:PushpinRoot\Private\Core\Show-Help.ps1" $MyInvocation.MyCommand 'Set-Starter'
        return
    }

    $ErrorActionPreference = 'Stop'
    $paths = Resolve-PushpinEditPaths $PSBoundParameters
    $edit = [PwshPushpin.Runtime.PackageEdit]::new($paths.Original, [bool]$InPlace)
    $source = Confirm-PushpinPackage $edit.Source
    $policy = Resolve-PushpinPolicy $PSBoundParameters $source.WindowMode $source.KeepOpen
    $selection = Resolve-PushpinLauncher $source $PSBoundParameters

    if ($selection.Group) {
        $restriction = $source.PrewarmRestriction($policy.Mode, $policy.Keep)
        if ($restriction) {
            Write-Warning $restriction
        }
    }

    $action = Get-PushpinEditAction $selection $paths.Backup
    if (!$PSCmdlet.ShouldProcess($paths.Output, $action)) {
        return
    }

    $package = $selection.Apply("$script:PushpinRoot\Private\Launcher", $policy.Mode, $policy.Keep)
    if ($InPlace -and $edit.Unchanged($package, $policy.Mode, $policy.Keep)) {
        $edit.Commit($null, $paths.Backup)
        return [IO.FileInfo]::new($paths.Output)
    }

    Write-PushpinPackage $package $paths.Output $policy -Replace:$InPlace -Edit $edit -BackupFile $paths.Backup
}
