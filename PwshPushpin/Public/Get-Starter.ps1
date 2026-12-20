function Get-Starter {
    <#
    .SYNOPSIS
    Inspect a saved task without running it.
    .DESCRIPTION
    Get-Starter [-Path] <file.exe or result> [-Command]
    Get-Starter -Help
    .PARAMETER Path
    Accept an EXE path, a FileInfo or an Invoke-Starter result,
    including pipeline input. A result must still refer to the
    same saved task. The EXE must be available.
    .PARAMETER Command
    Return the saved PowerShell source with its original
    comments and line breaks. It may contain private data.
    .PARAMETER Help
    Show this help without opening a task file.
    .EXAMPLE
    Get-Starter .\demo.exe
    .EXAMPLE
    Get-Starter .\demo.exe -Command
    .EXAMPLE
    Get-ChildItem .\demo.exe | Get-Starter
    .NOTES
    By default the summary shows the engine, directory, window settings,
    snapshot tier and diagnostics. LoadedModules records what was present
    at creation. RequiredModules lists files selected for restoration.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Inspect')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ParameterSetName = 'Inspect')]
        [Parameter(Position = 0, ParameterSetName = 'Help')][object]$Path,
        [switch]$Command,
        [Parameter(Mandatory, ParameterSetName = 'Help')][switch]$Help
    )

    process {
        if ($PSCmdlet.ParameterSetName -eq 'Help') {
            & "$script:PushpinRoot\Private\Core\Show-Help.ps1" $MyInvocation.MyCommand 'Get-Starter'
            return
        }

        $ErrorActionPreference = 'Stop'
        $expected = $null
        if ($Path -is [IO.FileInfo]) {
            $name = $Path.FullName
        } elseif ($Path -is [string]) {
            $name = $Path
        } elseif ($Path.PushpinPath -and $Path.TaskId) {
            $name = $Path.PushpinPath
            $expected = $Path.TaskId
        } else {
            throw 'Supply a Pushpin EXE path, file or result.'
        }

        $file = Resolve-PushpinPath $name
        $package = Read-PushpinPackage $file
        if ($expected -and $package.TaskId -cne $expected) {
            throw 'The EXE now contains a different task.'
        }

        if ($Command) {
            $package.Data.Script
        } else {
            $snapshot = if ($package.Data.Variables) {
                [Management.Automation.PSSerializer]::Deserialize($package.Data.Variables)
            }

            [pscustomobject]@{
                PSTypeName         = 'PwshPushpin.Info'
                PushpinPath        = $file
                TaskId             = $package.TaskId
                Engine             = $package.Data.Engine
                WorkingDirectory   = $package.Data.DirectoryName

                WindowMode         = $package.WindowMode
                OutputMode         = $package.Data.OutputMode
                DependencyCount    = $package.Data.Dependencies.Count

                SnapshotVersion    = $snapshot.Version
                SnapshotRequest    = $snapshot.SnapshotRequest
                Snapshot           = $snapshot.SnapshotTier
                AssemblyCount      = [int]$snapshot.Assemblies.Count
                LoadedModules      = @(foreach ($info in $snapshot.LoadedModules) {
                        [pscustomobject]$info
                    })
                RequiredModules    = $package.Data.Modules.ToArray()
                SavedFunctions     = [string[]]$package.Data.Functions.Keys
                Diagnostics        = $package.Data.Diagnostics.ToArray()

                KeepOpen           = $package.KeepOpen
                RunAsAdministrator = $package.Data.Administrator
                LoadProfile        = $package.Data.LoadProfile
                FormatVersion      = $package.FormatVersion
                TaskStorage        = if ($package.UsesResource) {
                    'Resource'
                } else {
                    'Container'
                }

                CompactDirect      = $package.Data.Compact
            }
        }
    }
}
