function Set-Starter {
    <#
    .SYNOPSIS
    Change a saved task's window settings or update its launcher.
    .DESCRIPTION
    Set-Starter [-Path] <file.exe> -OutputFile <copy.exe> <changes>
    Set-Starter [-Path] <file.exe> -InPlace <changes>
    Set-Starter -Help
    .PARAMETER Path
    Path to an existing, recognized Pushpin EXE.
    .PARAMETER OutputFile
    Save a copy at an unused EXE path. Choose either this
    option or -InPlace.
    .PARAMETER InPlace
    Replace the original EXE after verifying the new file.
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
    .PARAMETER UpdateRuntime
    Use this module's launcher. A different launcher gives
    the task a new ID. The script and snapshot are preserved.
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
        [ValidateSet('Auto', 'Current', 'Hidden', 'NewConsole', 'NewWindow')][string]$WindowMode,
        [switch]$CreateWindow, [switch]$KeepOpen, [switch]$UpdateRuntime,
        [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
    )

    if ($PSCmdlet.ParameterSetName -eq 'Help') {
        & "$script:PushpinRoot\Private\Core\Show-Help.ps1" $MyInvocation.MyCommand 'Set-Starter'
        return
    }

    $ErrorActionPreference = 'Stop'
    if (!$PSBoundParameters.ContainsKey('WindowMode') -and !$PSBoundParameters.ContainsKey('KeepOpen') -and
        !$CreateWindow -and !$UpdateRuntime) {
        throw 'Select a window policy or specify -UpdateRuntime.'
    }

    $original = Resolve-PushpinPath $Path
    $package = Read-PushpinPackage $original
    $policy = Resolve-PushpinPolicy $PSBoundParameters $package.WindowMode $package.KeepOpen
    $file = if ($InPlace) {
        $original
    } else {
        Resolve-PushpinPath $OutputFile
    }

    if (!$InPlace -and [IO.File]::Exists($file)) {
        throw 'Choose an unused output path. To replace the original, specify -InPlace.'
    }

    $operation = if ($UpdateRuntime) {
        'Update Pushpin runtime'
    } else {
        'Save Pushpin window policy'
    }

    if ($PSCmdlet.ShouldProcess($file, $operation)) {
        if ($UpdateRuntime) {
            $image = Get-PushpinTemplate $package.Data.Administrator
            if ($package.RuntimeId -cne [PwshPushpin.Runtime.Package]::Digest($image)) {
                $package = [PwshPushpin.Runtime.Package]::Create($image, $package.Data, $policy.Mode, $policy.Keep)
            }
        }

        Write-PushpinPackage $package $file $policy -Replace:$InPlace
    }
}
