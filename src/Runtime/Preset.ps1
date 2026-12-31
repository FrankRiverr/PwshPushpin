param([Parameter(Mandatory)][string]$FileName)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetDirectoryName($FileName)
[PwshPushpin.LocalEngine.Engine]::ObservePresetFile($FileName)
$settings = Import-PowerShellDataFile -LiteralPath $FileName
$hooks = 'Preload', 'OnStandby', 'OnAttach'
$allowed = @('Modules', 'Profile', 'ProfileFiles', 'Watch') + $hooks
foreach ($key in $settings.Keys) {
    if ($key -notin $allowed) {
        throw "Unknown terminal preset key '$key'."
    }
}

function Resolve-PresetPath([string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name)) {
        throw 'A preset path cannot be empty.'
    }

    $path = [IO.Path]::GetFullPath($Name, $root)
    if ($path.StartsWith('\\')) {
        throw 'Use local files in the terminal preset.'
    }

    return $path
}

function Resolve-PresetScript([string]$Name) {
    $path = Resolve-PresetPath $Name
    if ([IO.Path]::GetExtension($path) -ne '.ps1' -or ![IO.File]::Exists($path)) {
        throw "Expected a local PowerShell script at $path."
    }

    return $path
}

if (!$settings.ContainsKey('Profile')) {
    $settings.Profile = 'None'
}

if ($settings.Profile -notin 'None', 'Warm', 'Attach' -or ($settings.Profile -eq 'None' -and $settings.ContainsKey('ProfileFiles'))) {
    throw 'Choose Profile None, Warm or Attach. ProfileFiles requires Warm or Attach.'
}

if ($settings.Profile -ne 'None') {
    if ($settings.ContainsKey('ProfileFiles')) {
        $settings.ProfileFiles = @(foreach ($file in $settings.ProfileFiles) {
            Resolve-PresetScript $file
        })
    } else {
        $settings.ProfileFiles = @($PROFILE.AllUsersAllHosts, $PROFILE.AllUsersCurrentHost,
            $PROFILE.CurrentUserAllHosts, $PROFILE.CurrentUserCurrentHost)
    }

    if ($settings.Profile -eq 'Warm') {
        foreach ($file in $settings.ProfileFiles) {
            [PwshPushpin.LocalEngine.Engine]::ObservePresetFile($file)
        }
    }
}

foreach ($key in $hooks) {
    if ($settings.ContainsKey($key)) {
        $settings[$key] = Resolve-PresetScript $settings[$key]
        [PwshPushpin.LocalEngine.Engine]::ObservePresetFile($settings[$key])
    }
}

foreach ($file in $settings.Watch) {
    [PwshPushpin.LocalEngine.Engine]::ObservePresetFile((Resolve-PresetPath $file))
}

foreach ($name in $settings.Modules) {
    if ($name -match '[/\\]') {
        $name = Resolve-PresetPath $name
        [PwshPushpin.LocalEngine.Engine]::ObservePresetFile($name)
    }

    $loaded = Import-Module -Name $name -Global -PassThru -ErrorAction Stop
    foreach ($module in $loaded) {
        if ($module.Path) {
            [PwshPushpin.LocalEngine.Engine]::ObservePresetFile($module.Path)
        }
    }
}

return $settings
