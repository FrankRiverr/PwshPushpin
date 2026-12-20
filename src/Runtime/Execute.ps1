$global:__pushpinRuntime.Snapshot = {
    $values = [Collections.Hashtable]::new([Environment]::GetEnvironmentVariables(), [StringComparer]::OrdinalIgnoreCase)
    $modules = @(foreach ($item in Microsoft.PowerShell.Core\Get-Module) {
            [pscustomobject]@{
                Name    = $item.Name
                Path    = $item.Path
                Version = [string]$item.Version
            }
        })
    @{
        Location    = $ExecutionContext.SessionState.Path.CurrentLocation.Path
        Environment = $values
        Modules     = $modules
    }
}

try {
    if ($global:__pushpinRuntime.BatchProfile) {
        foreach ($__pushpinProfilePath in $PROFILE.AllUsersAllHosts, $PROFILE.AllUsersCurrentHost, $PROFILE.CurrentUserAllHosts, $PROFILE.CurrentUserCurrentHost) {
            if ($__pushpinProfilePath -and [IO.File]::Exists($__pushpinProfilePath)) {
                . $__pushpinProfilePath
            }
        }
    }

    if ($global:__pushpinRuntime.TextInput -and [Console]::IsInputRedirected) {
        [Console]::SetIn([IO.StreamReader]::new([Console]::OpenStandardInput(), [Text.UTF8Encoding]::new($false), $false, 4096, $true))
    }

    if ($global:__pushpinRuntime.Compact) {
        [PwshPushpin.LocalEngine.Engine]::PrepareDirect($global:__pushpinRuntime, $ExecutionContext.SessionState)
    } else {
        & {
            . "$PSScriptRoot\Restore.ps1"
        }
    }

    if ([IO.File]::Exists("$PSScriptRoot\Functions.ps1")) {
        . "$PSScriptRoot\Functions.ps1"
    }

    if (!$global:__pushpinRuntime.Compact -and $global:__pushpinRuntime.Applications.psbase.Count) {
        & {
            . "$PSScriptRoot\Confirm-Commands.ps1"
        } $global:__pushpinRuntime.Applications $global:__pushpinRuntime.ImportedAliases
    }

    if (!$global:__pushpinRuntime.Echo) {
        [PwshPushpin.LocalEngine.Engine]::BeginCapture($global:__pushpinRuntime, $ExecutionContext.SessionState)
    } elseif ($global:__pushpinRuntime.Capture -or $global:__pushpinRuntime.Retain) {
        $global:__pushpinRuntime.Start = & $global:__pushpinRuntime.Snapshot
    }

    $global:__pushpinRuntime.Started = $true
    if ($global:__pushpinRuntime.Echo) {
        $global:__pushpinRuntime.PriorError = $global:Error[0]
    }

    $global:LASTEXITCODE = $null
    if ($global:__pushpinRuntime.Shadow.Count) {
        # Same-name local and script variables require a separate scope.
        & {
            foreach ($__pushpinPair in $global:__pushpinRuntime.Shadow.GetEnumerator()) {
                $ExecutionContext.SessionState.PSVariable.Set(('local:' + $__pushpinPair.Key), $__pushpinPair.Value)
            }
            . "$PSScriptRoot\Task.ps1"
        }
    } else {
        . "$PSScriptRoot\Task.ps1"
    }

    $global:__pushpinRuntime.Ok = $?
    $global:__pushpinRuntime.Code = if ($global:LASTEXITCODE -is [int]) {
        $global:LASTEXITCODE
    } elseif (!$global:__pushpinRuntime.Ok) {
        1
    } else {
        0
    }

    if (!$global:__pushpinRuntime.Ok -and $global:__pushpinRuntime.Code -eq 0) {
        $global:__pushpinRuntime.Code = 1
    }

    if ($global:__pushpinRuntime.ContainsKey('LastStatementOK') -and !$global:__pushpinRuntime.LastStatementOK -and
        $global:__pushpinRuntime.Code -eq 0) {
        $global:__pushpinRuntime.Code = 1
    }

    $global:__pushpinRuntime.Complete = $true
} catch {
    $global:__pushpinRuntime.Failure = $_
    if ($global:__pushpinRuntime.Capture) {
        $global:__pushpinRuntime.Events.Add([pscustomobject]@{
                Sequence = $global:__pushpinRuntime.Events.Count
                Stream   = 'Errors'
                Index    = $global:__pushpinRuntime.Errors.Count
            })
    }

    $global:__pushpinRuntime.Errors.Add($_)
    $global:__pushpinRuntime.Native = $global:LASTEXITCODE
    $global:__pushpinRuntime.Code = 1
    $global:__pushpinRuntime.Complete = $global:__pushpinRuntime.Started
    if ($global:__pushpinRuntime.Echo) {
        [Console]::Error.WriteLine([string]$_)
    }
}

& {
    Microsoft.PowerShell.Core\Set-StrictMode -Off
    $ErrorActionPreference = 'Stop'
    $s = $global:__pushpinRuntime
    $PSDefaultParameterValues = @{}

    if (!$s.Capture -and !$s.Retain) {
        return
    }

    if (!$s.Echo) {
        [PwshPushpin.LocalEngine.Engine]::EndCapture($s, $ExecutionContext.SessionState)
        return
    }

    if ($s.Echo -and $s.Started) {
        $new = [Collections.Generic.List[object]]::new()
        foreach ($problem in $global:Error) {
            if ([object]::ReferenceEquals($problem, $s.PriorError)) {
                break
            }

            if (![object]::ReferenceEquals($problem, $s.Failure)) {
                $new.Add($problem)
            }
        }

        $new.Reverse()
        $s.Errors.InsertRange(0, $new)
    }

    $s.End = & $s.Snapshot
    if ($s.Start) {
        $a = $s.Start.Environment
        $b = $s.End.Environment
        $keys = [Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $keys.UnionWith([string[]]$a.Keys)
        $keys.UnionWith([string[]]$b.Keys)
        $s.Changes = @(foreach ($key in $keys) {
                $kind = if (!$a.Contains($key)) {
                    'Added'
                } elseif (!$b.Contains($key)) {
                    'Removed'
                } elseif (![string]::Equals($a[$key], $b[$key], [StringComparison]::Ordinal)) {
                    'Changed'
                }

                if ($kind) {
                    [pscustomobject]@{
                        Name   = $key
                        Kind   = $kind
                        Before = $a[$key]
                        After  = $b[$key]
                    }
                }
            })
    }
}
