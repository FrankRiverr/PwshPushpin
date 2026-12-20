function global:Get-PushpinInfo {
    [CmdletBinding()]
    param(
        [Parameter(Position = 0)]
        [ValidateSet('Summary', 'Command', 'Location', 'Path', 'Modules', 'Env', 'Changes', 'Errors', 'Help')]
        [string]$Topic = 'Summary',
        [Parameter(Position = 1)][string]$Name,
        [ValidateSet('Start', 'End', 'Now')][string]$At = 'End'
    )

    Microsoft.PowerShell.Core\Set-StrictMode -Off
    $s = $global:__pushpinRuntime
    $view = if ($At -eq 'Now') {
        & $s.Snapshot
    } else {
        $s[$At]
    }

    if (!$view -and $Topic -in 'Location', 'Path', 'Modules', 'Env') {
        throw "No $At snapshot was recorded."
    }

    switch ($Topic) {
        'Help' {
            'Get-PushpinInfo [Summary | Command | Changes | Errors]'
            'Get-PushpinInfo [Location | Path | Modules | Env] [name] [-At Start|End|Now]'
            'Examples include sti path -At Start, sti env INCLUDE, sti modules and sti command.'
            'Use exit to close this session. The task has already returned its status.'
        }

        'Summary' {
            [pscustomobject]@{
                ExitCode           = $s.Code
                ProcessId          = $PID
                Engine             = $s.Engine
                TaskId             = $s.Id
                InitialDirectory   = $s.Start.Location
                FinalDirectory     = $s.End.Location
                ErrorCount         = $s.Errors.Count
                LastNativeExitCode = $s.Native
            }
        }

        'Command' {
            $s.CommandLine
        }

        'Location' {
            $view.Location
        }

        'Path' {
            if ($view.Environment.Contains('Path')) {
                $view.Environment['Path'].Split(';')
            }
        }

        'Modules' {
            foreach ($item in $view.Modules) {
                if (!$Name -or $item.Name -like $Name) {
                    $item
                }
            }
        }

        'Env' {
            if (!$Name) {
                $view.Environment.Keys
            } elseif ($view.Environment.Contains($Name)) {
                $view.Environment[$Name]
            } else {
                throw "No variable named $Name in the $At snapshot."
            }
        }

        'Errors' {
            $s.Errors
        }

        'Changes' {
            foreach ($entry in $s.Changes) {
                [pscustomobject]@{
                    Name = $entry.Name
                    Kind = $entry.Kind
                }
            }
        }
    }
}

[Console]::WriteLine()
[Console]::WriteLine("[Pushpin] Exit code $($global:__pushpinRuntime.Code)")
if (!(Microsoft.PowerShell.Core\Get-Command -Name sti -ListImported -ErrorAction Ignore)) {
    Microsoft.PowerShell.Utility\Set-Alias -Scope Global -Name sti -Value Get-PushpinInfo
    [Console]::WriteLine('Get-PushpinInfo (sti)    sti help    sti command    sti path    sti modules    sti errors')
} else {
    [Console]::WriteLine('Get-PushpinInfo Help    Get-PushpinInfo Command    Get-PushpinInfo Errors')
}
