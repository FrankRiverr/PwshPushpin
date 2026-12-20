function Resolve-PushpinPolicy {
    param([Collections.IDictionary]$Options, [string]$DefaultMode = 'Auto', [bool]$DefaultKeep = $false)

    $explicit = $Options.ContainsKey('WindowMode')
    $create = $Options.ContainsKey('CreateWindow') -and $Options['CreateWindow']
    if ($create -and $explicit) {
        throw 'Specify either -CreateWindow or -WindowMode.'
    }

    $mode = $DefaultMode
    if ($create) {
        $mode = 'NewConsole'
    } elseif ($explicit) {
        $mode = @('Auto', 'Current', 'NewConsole', 'Hidden', 'NewWindow') -eq $Options.WindowMode | Select-Object -First 1
        if (!$mode) {
            throw 'Unsupported window mode.'
        }
    }

    $keep = if ($Options.ContainsKey('KeepOpen')) {
        [bool]$Options.KeepOpen
    } elseif ($explicit -or $create) {
        $false
    } else {
        $DefaultKeep
    }

    if ($keep -and $mode -notin 'NewConsole', 'NewWindow') {
        if ($explicit) {
            throw '-KeepOpen requires an independent console or window.'
        }

        $mode = 'NewConsole'
    }

    [pscustomobject]@{
        Mode = $mode
        Keep = $keep
    }
}
