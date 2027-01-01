function Resolve-PushpinPath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw 'Specify an EXE file.'
    }

    $provider = $drive = $null
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem' -or [IO.Path]::GetExtension($full) -ne '.exe' -or
        $full.IndexOf(':', 2) -ge 0 -or [IO.Directory]::Exists($full)) {
        throw 'Expected a file system path ending in .exe.'
    }

    if (![IO.Directory]::Exists([IO.Path]::GetDirectoryName($full))) {
        throw "Output directory does not exist for $full."
    }

    $full
}

function Resolve-PushpinGroup {
    param($Options, $Existing, [bool]$Administrator)

    $select = $Options.ContainsKey('Group')
    $explicit = $Options.ContainsKey('Prewarm')
    if ($explicit -and !$Options['Prewarm']) {
        if ($select) {
            throw 'A disabled prewarm option cannot select a group.'
        }

        return
    }

    if (!$explicit -and !$select -and !$Existing) {
        return
    }

    if ($Administrator) {
        throw 'Elevated tasks require the standard launcher.'
    }

    if ($select) {
        return [PwshPushpin.Runtime.PrewarmGroup]::Normalize($Options['Group'])
    }

    if ($Existing) {
        return $Existing
    }

    [PwshPushpin.Runtime.PrewarmGroup]::Default
}

function Get-PushpinTemplate {
    param([bool]$Administrator, [string]$Manifest)

    $root = $script:PushpinRoot
    if ($Manifest) {
        $item = Get-Item -LiteralPath $Manifest -ErrorAction Stop
        if ($item -isnot [IO.FileInfo] -or $item.Name -ne 'PwshPushpin.psd1' -or $item.LinkType) {
            throw 'Supply a PwshPushpin.psd1 manifest for a standalone launcher.'
        }

        # Only locate the sibling template. The loaded library owns its identity.
        $root = $item.DirectoryName
    }

    $library = [PwshPushpin.Runtime.LauncherLibrary]::Current
    , $library.ReadBase("$root\Private\Launcher", $Administrator)
}

function Read-PushpinPackage {
    param([string]$File)

    Confirm-PushpinPackage ([PwshPushpin.Runtime.Package]::Open($File))
}

function Get-PushpinRuntimeInfo {
    param($Package)

    $library = [PwshPushpin.Runtime.LauncherLibrary]::Current
    $library.Identify($Package.RuntimeId, $Package.Data.Administrator, $Package.DecoratorId)
}

function Confirm-PushpinPackage {
    param($Package)

    $null = Get-PushpinRuntimeInfo $Package
    $Package
}

function Resolve-PushpinLauncher {
    param($Source, $Options)

    $factory = [PwshPushpin.Runtime.LauncherEdit]
    if ($Options['UpdateDecorator']) {
        return $factory::Refresh($Source)
    }

    $administrator = $Source.Data.Administrator
    $group = Resolve-PushpinGroup $Options $Source.Group $administrator
    if ($Options.ContainsKey('RuntimeFrom')) {
        $path = $Options['RuntimeFrom']
        if ([IO.Path]::GetExtension($path) -eq '.exe') {
            $reference = Read-PushpinPackage (Resolve-PushpinPath $path)
            return $factory::FromReference($Source, $reference, $group)
        }

        return $factory::FromTemplate($Source, (Get-PushpinTemplate $administrator $path), $group)
    }

    if ($Options['UpdateRuntime']) {
        return $factory::FromTemplate($Source, (Get-PushpinTemplate $administrator), $group)
    }

    $factory::Policy($Source, $group)
}

function Resolve-PushpinEditPaths {
    param($Options)

    $hasReference = $Options.ContainsKey('RuntimeFrom')
    $changes = $Options.ContainsKey('WindowMode') -or $Options.ContainsKey('KeepOpen') -or
        $Options['CreateWindow'] -or $Options['UpdateRuntime'] -or $Options.ContainsKey('Prewarm') -or
        $Options.ContainsKey('Group') -or $hasReference

    if ($Options['UpdateDecorator'] -and $changes) {
        throw 'Use -UpdateDecorator without changing the base, window policy or group.'
    }

    if (!$Options['UpdateDecorator'] -and !$changes) {
        throw 'Select a window policy, prewarm setting or runtime update.'
    }

    if ($hasReference -and $Options['UpdateRuntime']) {
        throw 'Choose either -RuntimeFrom or -UpdateRuntime.'
    }

    $original = Resolve-PushpinPath $Options['Path']
    $replace = [bool]$Options['InPlace']
    $file = if ($replace) { $original } else { Resolve-PushpinPath $Options['OutputFile'] }
    if (!$replace -and [IO.File]::Exists($file)) {
        throw 'Choose an unused output path. To replace the original, specify -InPlace.'
    }

    $backup = $null
    if ($Options.ContainsKey('BackupFile')) {
        $backup = Resolve-PushpinPath $Options['BackupFile']
        if (!$replace -or $backup -eq $original -or [IO.File]::Exists($backup)) {
            throw 'Choose an unused EXE backup path and specify -InPlace.'
        }
    }

    @{ Original = $original; Output = $file; Backup = $backup }
}

function Get-PushpinEditAction {
    param($Selection, $Backup)

    $description = if ($Selection.Group) { "prewarm group $($Selection.Group)" } else { 'standalone' }
    $action = if ($Selection.Kind -eq 'RefreshDecorator') {
        "Refresh the $description layer (same task ID and base)"
    } elseif ($Selection.Kind -eq 'ReplaceRuntime') {
        "Switch to $description launcher (new task ID)"
    } else {
        "Save $description launch policy (same task ID)"
    }

    if ($Backup) {
        $action += ", keeping the original at $Backup"
    }

    $action
}

function Write-PushpinPackage {
    param(
        $Package, [string]$File, $Policy, [switch]$Replace, [ref]$Digest,
        $Edit, [string]$BackupFile
    )

    $dir = [IO.Path]::GetDirectoryName($File)
    $stage = [IO.Path]::Combine($dir, '.pushpin-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $stream = [IO.File]::Open($stage, 'CreateNew', 'ReadWrite', 'None')
    try {
        try {
            $bytes = $Package.WithPolicy($Policy.Mode, $Policy.Keep)
            $stream.Write($bytes, 0, $bytes.Length)
            # Verify the actual file contents under the same exclusive handle.
            $stream.Flush()
            if ($stream.Length -ne $bytes.Length) {
                throw 'Incomplete Pushpin package.'
            }

            $stream.Position = 0
            $stream.ReadExactly($bytes, 0, $bytes.Length)
            $check = Confirm-PushpinPackage ([PwshPushpin.Runtime.Package]::Parse($bytes))
            if ($check.RuntimeId -cne $Package.RuntimeId -or $check.TaskId -cne $Package.TaskId -or
                $check.DecoratorId -cne $Package.DecoratorId -or $check.Group -cne $Package.Group -or
                $check.WindowMode -cne $Policy.Mode -or $check.KeepOpen -ne $Policy.Keep) {
                throw 'Saved package failed verification.'
            }

            if ($Edit) {
                $Edit.VerifyContent($check)
            }

            if ($null -ne $Digest) {
                $Digest.Value = [PwshPushpin.Runtime.Package]::Digest($bytes)
            }
        } finally {
            $stream.Dispose()
        }

        if ($Replace -and $Edit) {
            $Edit.Commit($stage, $BackupFile)
        } elseif ($Replace -and [IO.File]::Exists($File)) {
            [IO.File]::Replace($stage, $File, [NullString]::Value)
        } else {
            [IO.File]::Move($stage, $File)
        }
    } finally {
        if ([IO.File]::Exists($stage)) {
            [IO.File]::Delete($stage)
        }
    }

    [IO.FileInfo]::new($File)
}
