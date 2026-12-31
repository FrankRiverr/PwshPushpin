param([switch]$PrepareEditor, [switch]$PrepareInput, [string]$PushpinPreset, [switch]$PushpinCold)

if ($PrepareEditor) {
    $null = prompt
}

$null = [Reflection.Assembly]::LoadFrom("$PSScriptRoot\Pushpin.LocalEngine.dll")
if ($PrepareInput) {
    try {
        [PwshPushpin.LocalEngine.Engine]::PrepareInput()
    } catch {
        [Environment]::Exit(125)
    }
}

if ($PushpinPreset) {
    try {
        [PwshPushpin.LocalEngine.Engine]::BeginPreset()
        $PushpinSettings = & "$PSScriptRoot\Preset.ps1" $PushpinPreset
        if ($PushpinSettings.Profile -eq 'Warm') {
            foreach ($PushpinFile in $PushpinSettings.ProfileFiles) {
                if ([IO.File]::Exists($PushpinFile)) {
                    . $PushpinFile
                }
            }
        }

        if ($PushpinSettings.Preload) {
            . $PushpinSettings.Preload
        }

        if (!$PushpinCold -and $PushpinSettings.OnStandby) {
            $PushpinActivation = . $PushpinSettings.OnStandby
            if ($null -ne $PushpinActivation -and $PushpinActivation -isnot [Action]) {
                throw 'OnStandby can return one activation delegate or no output.'
            }
        }

        [PwshPushpin.LocalEngine.Engine]::SealPreset()
    } catch {
        [Console]::Error.WriteLine("Terminal preparation failed. $($_.Exception.Message)")
        [Environment]::Exit(125)
    }
}

if (!$PushpinCold -and ![PwshPushpin.LocalEngine.Engine]::Accept($PSScriptRoot, $ExecutionContext.SessionState, $PSBoundParameters)) {
    if ($PrepareEditor) {
        [Environment]::Exit(125)
    }

    exit 125
}

if ($PushpinCold -or [PwshPushpin.LocalEngine.Engine]::Interactive) {
    if ($PushpinPreset) {
        try {
            if ($PushpinSettings.Profile -eq 'Attach') {
                foreach ($PushpinFile in $PushpinSettings.ProfileFiles) {
                    if ([IO.File]::Exists($PushpinFile)) {
                        . $PushpinFile
                    }
                }
            }

            if ($PushpinSettings.OnAttach) {
                . $PushpinSettings.OnAttach
            }

            if (!$PushpinCold -and $PushpinSettings.OnStandby -and $PushpinActivation) {
                $PushpinActivation.Invoke()
            }

            Remove-Variable -Name PushpinActivation, PushpinFile, PushpinPreset, PushpinSettings, PushpinCold, PrepareEditor, PrepareInput -ErrorAction Ignore
        } catch {
            [Console]::Error.WriteLine("Terminal attachment failed. $($_.Exception.Message)")
            [Environment]::Exit(125)
        }

        return
    }

    if ([PwshPushpin.LocalEngine.Engine]::LoadProfiles) {
        if ([IO.File]::Exists($PROFILE.AllUsersAllHosts)) {
            . $PROFILE.AllUsersAllHosts
        }

        if ([IO.File]::Exists($PROFILE.AllUsersCurrentHost)) {
            . $PROFILE.AllUsersCurrentHost
        }

        if ([IO.File]::Exists($PROFILE.CurrentUserAllHosts)) {
            . $PROFILE.CurrentUserAllHosts
        }

        if ([IO.File]::Exists($PROFILE.CurrentUserCurrentHost)) {
            . $PROFILE.CurrentUserCurrentHost
        }
    }

    return
}

. "$PSScriptRoot\Run.ps1" @PSBoundParameters
exit $global:LASTEXITCODE
