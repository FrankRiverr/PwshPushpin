[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-F]{64}$')][string]$TaskId,
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-F]{64}$')][string]$SessionKey,
    [Parameter(Mandatory)][ValidateSet('Auto', 'Hidden', 'Current', 'NewConsole', 'NewWindow')][string]$Mode,
    [switch]$KeepOpen, [switch]$Echo, [switch]$TextInput, [switch]$CaptureResult, [switch]$BatchProfile
)

if ($KeepOpen -or $Mode -eq 'NewWindow') {
    [IO.File]::WriteAllText("$PSScriptRoot\Shell.pid", [string]$PID)
}

$global:__pushpinRuntime = @{
    Id           = $TaskId
    SessionKey   = $SessionKey
    Requested    = $Mode
    Retain       = [bool]$KeepOpen
    Echo         = [bool]$Echo
    Capture      = [bool]$CaptureResult
    BatchProfile = [bool]$BatchProfile

    Root         = $PSScriptRoot
    Engine       = $null
    Code         = 1
    Native       = $null
    Started      = $false
    Complete     = $false

    Start        = $null
    End          = $null
    Changes      = @()
    Failure      = $null

    CommandLine  = [IO.File]::ReadAllText("$PSScriptRoot\Task.ps1")
    Snapshot     = $null
    Shadow       = @{}

    Events       = [Collections.Generic.List[object]]::new()
    TextInput    = [bool]$TextInput
}

if ($CaptureResult -or $KeepOpen) {
    $global:__pushpinRuntime.Engine = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
}

$global:__pushpinRuntime.Errors = [Collections.Generic.List[object]]::new()
if ($CaptureResult) {
    foreach ($__pushpinStream in 'Output', 'Warnings', 'Verbose', 'Debug', 'Information', 'Progress') {
        $global:__pushpinRuntime[$__pushpinStream] = [Collections.Generic.List[object]]::new()
    }
}

if ($PSEdition -eq 'Desktop') {
    Add-Type -AssemblyName System.Security
}

if ($KeepOpen) {
    # Load without a file lock so the launcher can clean up while the debug shell stays open.
    & {
        $ErrorActionPreference = 'Stop'
        $file = [IO.File]::OpenRead("$PSScriptRoot\Pushpin.LocalEngine.dll")
        try {
            $sha = [Security.Cryptography.SHA256]::Create()
            try {
                $digest = [BitConverter]::ToString($sha.ComputeHash($file)).Replace('-', '')
            } finally {
                $sha.Dispose()
            }

            if ($digest -cne '__LOCAL_ENGINE_HASH__') {
                throw 'Unexpected Pushpin component.'
            }

            $file.Position = 0
            if ($PSEdition -eq 'Core') {
                $null = [Runtime.Loader.AssemblyLoadContext]::Default.LoadFromStream($file)
            } else {
                $reader = [IO.BinaryReader]::new($file)
                try {
                    $null = [Reflection.Assembly]::Load($reader.ReadBytes([int]$file.Length))
                } finally {
                    $reader.Dispose()
                }
            }
        } finally {
            $file.Dispose()
        }
    }
} else {
    $null = [Reflection.Assembly]::LoadFrom("$PSScriptRoot\Pushpin.LocalEngine.dll")
}

. "$PSScriptRoot\Execute.ps1"
if ($global:__pushpinRuntime.Retain -and $global:__pushpinRuntime.Started) {
    . "$($global:__pushpinRuntime.Root)\Debug.ps1"
}

& {
    Microsoft.PowerShell.Core\Set-StrictMode -Off
    $ErrorActionPreference = 'Stop'
    $PSDefaultParameterValues = @{}

    $s = $global:__pushpinRuntime
    if ($s.Capture) {
        # Leave the retained shell's type data untouched.
        if (!$s.Retain) {
            foreach ($value in $s.Output) {
                if ($value -is [IO.FileInfo]) {
                    . "$PSScriptRoot\FileView.ps1"
                    break
                }
            }
        }

        $report = [pscustomobject][ordered]@{
            Protocol                = 1
            Complete                = $s.Complete
            Started                 = $s.Started

            ProcessId               = $PID
            Engine                  = $s.Engine
            InitialWorkingDirectory = $s.Start.Location
            WorkingDirectory        = $s.End.Location
            LastNativeExitCode      = $s.Native
            HadErrors               = ($s.Errors.Count -ne 0)

            Output                  = $s.Output.ToArray()
            Errors                  = $s.Errors.ToArray()
            Warnings                = $s.Warnings.ToArray()
            Verbose                 = $s.Verbose.ToArray()
            Debug                   = $s.Debug.ToArray()
            Information             = $s.Information.ToArray()
            Progress                = $s.Progress.ToArray()

            EnvironmentChanges      = $s.Changes
            Events                  = $s.Events.ToArray()
            Interactive             = [bool]$s.Echo
        }

        $report.PSObject.TypeNames.Insert(0, 'PwshPushpin.Result')
        # Expand one level only. FileInfo links can traverse the whole provider graph.
        $xml = [Management.Automation.PSSerializer]::Serialize($report, 1)
        [PwshPushpin.LocalEngine.Engine]::WriteReceipt($s, $xml)
    } else {
        [PwshPushpin.LocalEngine.Engine]::CompleteDirect($s)
    }
}

if (!$global:__pushpinRuntime.Started) {
    $Host.SetShouldExit(1)
    exit 1
}

if (!$global:__pushpinRuntime.Retain) {
    exit $global:__pushpinRuntime.Code
}

$global:LASTEXITCODE = $global:__pushpinRuntime.Code
