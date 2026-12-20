function Get-PushpinEnvironmentMap {
    param([EnvironmentVariableTarget]$Scope = 'Process')

    $snapshot = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)

    foreach ($item in [Environment]::GetEnvironmentVariables($Scope).GetEnumerator()) {
        $snapshot.Add($item.Key, $item.Value)
    }

    , $snapshot
}

function Resolve-PushpinEngine([string]$Engine) {
    $hostProcess = [Diagnostics.Process]::GetCurrentProcess()
    try {
        $sourceEngine = $hostProcess.MainModule.FileName
    } finally {
        $hostProcess.Dispose()
    }

    $desktopEngine = [IO.Path]::Combine([Environment]::SystemDirectory, 'WindowsPowerShell', 'v1.0', 'powershell.exe')
    if ([IO.Path]::GetFileName($sourceEngine) -notin 'pwsh.exe', 'powershell.exe') {
        $automation = [Management.Automation.PSObject].Assembly
        $sourceEngine = if ($automation.GetName().Version.Major -lt 6) {
            $desktopEngine
        } else {
            [IO.Path]::Combine([IO.Path]::GetDirectoryName($automation.Location), 'pwsh.exe')
        }
    }

    $absolutePath = '^(?:[a-z]:[\\/]|\\\\)'
    $enginePath = if (!$Engine) {
        $sourceEngine
    } elseif ($Engine -eq [IO.Path]::GetFileNameWithoutExtension($sourceEngine)) {
        $sourceEngine
    } elseif ($Engine -eq 'powershell') {
        $desktopEngine
    } elseif ($Engine -eq 'pwsh') {
        # The Windows known folder identifies the standard installation even when PATH is shadowed.
        $programs = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
        [IO.Path]::Combine($programs, 'PowerShell', '7', 'pwsh.exe')
    } elseif ($Engine -match $absolutePath -and [IO.Path]::GetFileName($Engine) -in 'pwsh.exe', 'powershell.exe') {
        [IO.Path]::GetFullPath($Engine)
    } else {
        throw 'Engine must be pwsh, powershell, or the absolute path of either executable.'
    }

    if (![IO.File]::Exists($enginePath)) {
        throw "PowerShell engine not found at '$enginePath'. Select an installed executable with -Engine."
    }

    $enginePath
}

function Add-PushpinDiagnostic($Task, [string]$Message) {
    if (!$Task.Diagnostics.Contains($Message)) {
        $Task.Diagnostics.Add($Message)
    }
}

function Add-PushpinDependency($Task, [string]$Path) {
    if (!$Path) {
        return
    }

    $file = [IO.Path]::GetFullPath($Path)
    if ($Task.Dependencies.ContainsKey($file)) {
        return
    }

    if (![IO.File]::Exists($file)) {
        throw "Missing command dependency '$file'."
    }

    $stream = [IO.File]::OpenRead($file)
    try {
        $Task.Dependencies[$file] = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream))
    } finally {
        $stream.Dispose()
    }
}

function Get-PushpinSession {
    param([string]$Engine)

    $snapshot = [PwshPushpin.Runtime.TaskData]::new()
    $snapshot.DirectoryName = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
    $snapshot.Engine = Resolve-PushpinEngine $Engine
    $snapshot.NativeMode = [string]$PSNativeCommandArgumentPassing
    $snapshot.AutoLoad = [string]$PSModuleAutoLoadingPreference

    foreach ($entry in (Get-PushpinEnvironmentMap).GetEnumerator()) {
        $snapshot.Environment.Add($entry.Key, $entry.Value)
    }

    $snapshot
}
