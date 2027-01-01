#Requires -Version 7.3
[CmdletBinding()]
param(
    [ValidateSet(
        'Help', 'Smoke', 'Batch', 'Bindings', 'Plans', 'Editor', 'Completion', 'Revision',
        'Trials', 'TrialDebug', 'Listing', 'Debug', 'DesktopDebug', 'Terminal',
        'Console', 'Scripts', 'Interruption', 'Snapshots', 'Full', 'Isolation', 'CurrentUser',
        'LauncherCatalog', 'Decorator', 'DecoratorRefresh', 'Prewarm', 'PrewarmTerminal', 'PrewarmLegacy', 'PrewarmPayload', 'PrewarmAttach', 'PrewarmLevels',
        'DesktopSmoke', 'DesktopWindows', 'DesktopExplorer', 'DesktopFault', 'DesktopRace', 'DesktopTiming',
        'DesktopStorage', 'DesktopVariant', 'DesktopEncoding', 'DesktopCompression', 'DesktopRunnerFiles', 'DesktopState', 'DesktopStreams', 'DesktopWatch', 'DesktopOwner', 'DesktopParity', 'DesktopRecovery',
        'DesktopUnified', 'DesktopInteractive', 'DesktopCensus', 'DesktopProtection', 'DesktopSurface', 'DesktopBurst',
        'DesktopCommittedLoss', 'DesktopScope', 'DesktopDetach', 'SlotScale', 'SlotRace', 'SlotLifecycle', 'SlotBurst'
    )]
    [string]$Suite = 'Smoke',
    [string]$ModuleDirectory,
    [string]$ExpectedDigest,
    [string]$PythonPrefix,
    [string]$ReferenceModule,
    [string]$CompactModule
)

$ErrorActionPreference = 'Stop'
$v = [IO.Path]::GetFullPath("$PSScriptRoot\..")
$root = [IO.Directory]::CreateDirectory("$v\lab\run-$([guid]::NewGuid().ToString('N').Substring(0,8))").FullName

foreach ($dir in 'temp', 'user', 'local', 'roaming', '模块', '任务 dir', '移动后') {
    $null = [IO.Directory]::CreateDirectory("$root\$dir")
}

if ($ExpectedDigest -and !$ModuleDirectory) {
    throw 'Use -ExpectedDigest with -ModuleDirectory.'
}

if ($Suite -eq 'CurrentUser') {
    if ($ModuleDirectory) {
        throw 'The CurrentUser suite requires a built source tree.'
    }
} elseif ($ModuleDirectory) {
    $copy = "$root\模块\PwshPushpin"
    Copy-Item -LiteralPath $ModuleDirectory -Destination $copy -Recurse
    if ($ExpectedDigest) {
        . "$v\installer\Common.ps1"
        if ((Get-PushpinModuleDigest $copy) -cne $ExpectedDigest) {
            throw 'The test copy differs from the verified MSI payload.'
        }
    }
} else {
    Copy-Item -LiteralPath "$v\PwshPushpin" -Destination "$root\模块" -Recurse
}

$start = [Diagnostics.ProcessStartInfo]::new("$PSHOME\pwsh.exe")
$start.WorkingDirectory = "$root\任务 dir"
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardOutput = $start.RedirectStandardError = $true
$start.StandardOutputEncoding = $start.StandardErrorEncoding = [Text.Encoding]::UTF8
$suiteFile = if ($Suite -in 'Terminal', 'DesktopDebug') {
    'Debug'
} elseif ($Suite -in 'DesktopState', 'DesktopParity', 'DesktopStreams', 'DesktopSurface') {
    $Suite.Replace('Desktop', 'Warm')
} else {
    $Suite
}

foreach ($word in '-NoProfile', '-NonInteractive', '-NoLogo', '-File', "$PSScriptRoot\$suiteFile.ps1", $root) {
    $start.ArgumentList.Add($word)
}

if ($PythonPrefix) {
    if ($Suite -ne 'Bindings') {
        throw 'Use -PythonPrefix with the Bindings suite.'
    }

    $start.ArgumentList.Add('-PythonPrefix')
    $start.ArgumentList.Add((Get-Item -LiteralPath $PythonPrefix).FullName)
}

if ($Suite -in 'PrewarmLegacy', 'DesktopCompression', 'DesktopRunnerFiles', 'DesktopStorage', 'LauncherCatalog', 'DecoratorRefresh') {
    if (!$ReferenceModule -or ![IO.File]::Exists("$ReferenceModule\PwshPushpin.psd1")) {
        throw 'Provide the original built module with -ReferenceModule.'
    }

    Copy-Item -LiteralPath $ReferenceModule -Destination "$root\reference" -Recurse
}

if ($Suite -eq 'DecoratorRefresh') {
    if (!$CompactModule) {
        throw 'Specify the published Compact build with -CompactModule.'
    }

    Copy-Item -LiteralPath $CompactModule -Destination "$root\compact" -Recurse
    & "$PSScriptRoot\Test-CompactReference.ps1" -ModuleDirectory "$root\compact"
}

if ($Suite -eq 'DesktopDebug') {
    $start.ArgumentList.Add('-Desktop')
}

if ($Suite -eq 'Terminal') {
    $start.ArgumentList.Add('-Terminal')
    $start.ArgumentList.Add('-AppDirectory')
    $start.ArgumentList.Add([Environment]::GetFolderPath('LocalApplicationData'))
    $start.ArgumentList.Add('-ProfileDirectory')
    $start.ArgumentList.Add([Environment]::GetFolderPath('UserProfile'))
}

$vars = $start.Environment
$vars.Clear()

foreach ($key in 'SystemRoot', 'SystemDrive', 'WINDIR', 'ComSpec', 'ProgramFiles', 'ProgramFiles(x86)', 'ProgramW6432', 'USERNAME', 'USERDOMAIN', 'PATHEXT', 'PROCESSOR_ARCHITECTURE', 'ProgramData') {
    $value = [Environment]::GetEnvironmentVariable($key)
    if ($null -ne $value) {
        $vars[$key] = $value
    }
}

$vars['Path'] = "$PSHOME;$env:SystemRoot\System32;$env:SystemRoot"
$vars['PSModulePath'] = "$root\模块;$PSHOME\Modules"
$vars['TEMP'] = $vars['TMP'] = "$root\temp"
$vars['LOCALAPPDATA'] = "$root\local"
$vars['APPDATA'] = "$root\roaming"
$vars['USERPROFILE'] = "$root\user"
if ($Suite -eq 'Terminal') {
    # Windows resolves app execution aliases in the caller's known folders.
    $vars['USERPROFILE'] = [Environment]::GetFolderPath('UserProfile')
    $vars['LOCALAPPDATA'] = [Environment]::GetFolderPath('LocalApplicationData')
}

$vars['PSModuleAnalysisCachePath'] = "$root\analysis.cache"
$vars['POWERSHELL_TELEMETRY_OPTOUT'] = '1'

function Invoke-PushpinTestProcess {
    $process = [Diagnostics.Process]::Start($start)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()
        $timeout = if ($Suite.StartsWith('Prewarm') -or $Suite.StartsWith('Desktop') -or $Suite.StartsWith('Slot')) { 900000 } else { 125000 }
        if (!$process.WaitForExit($timeout)) {
            $process.Kill($true)
            throw "$Suite timed out."
        }

        $output.GetAwaiter().GetResult()
        $message = $errors.GetAwaiter().GetResult()
        if ($process.ExitCode -or $message) {
            throw "$Suite failed. $message"
        }
    } finally {
        $process.Dispose()
    }
}

"Test root $root"
Invoke-PushpinTestProcess
if ($Suite -eq 'CurrentUser') {
    # Release DLLs loaded by the installation test before removing the module.
    $start.ArgumentList.Add('-Uninstall')
    Invoke-PushpinTestProcess
}
