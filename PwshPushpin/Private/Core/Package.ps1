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

function Get-PushpinTemplateIndex {
    ConvertFrom-Json -AsHashtable -InputObject ([IO.File]::ReadAllText("$script:PushpinRoot\Private\Launcher\Templates.json"))
}

function Get-PushpinTemplate {
    param([bool]$Administrator)

    $kind = if ([Environment]::OSVersion.Version.Build -ge 26100) {
        'Detached'
    } else {
        'Legacy'
    }

    $level = if ($Administrator) {
        'Admin'
    } else {
        'User'
    }

    $id = "$kind-$level"
    $bytes = [IO.File]::ReadAllBytes("$script:PushpinRoot\Private\Launcher\$id.bin")
    if ([PwshPushpin.Runtime.Package]::Digest($bytes) -cne (Get-PushpinTemplateIndex)[$id]) {
        throw "Damaged launcher template $id."
    }

    , $bytes
}

function Read-PushpinPackage {
    param([string]$File)

    Confirm-PushpinPackage ([PwshPushpin.Runtime.Package]::Open($File))
}

function Confirm-PushpinPackage {
    param($Package)

    $level = if ($Package.Data.Administrator) {
        'Admin'
    } else {
        'User'
    }

    $index = Get-PushpinTemplateIndex
    if ($Package.RuntimeId -cin $index["Detached-$level"], $index["Legacy-$level"]) {
        return $Package
    }

    # A local build can differ from the published binary. Keep trust scoped to the requested UAC level.
    $published = Import-PowerShellDataFile -LiteralPath "$script:PushpinRoot\Private\Core\Runtime.lock.psd1"
    if ($Package.RuntimeId -cin $published["Detached-$level.bin"], $published["Legacy-$level.bin"]) {
        return $Package
    }

    throw 'Unknown Pushpin runtime. Use the matching PwshPushpin build.'
}

function Write-PushpinPackage {
    param($Package, [string]$File, $Policy, [switch]$Replace, [ref]$Digest)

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
                $check.WindowMode -cne $Policy.Mode -or $check.KeepOpen -ne $Policy.Keep) {
                throw 'Saved package failed verification.'
            }

            if ($null -ne $Digest) {
                $Digest.Value = [PwshPushpin.Runtime.Package]::Digest($bytes)
            }
        } finally {
            $stream.Dispose()
        }

        if ($Replace -and [IO.File]::Exists($File)) {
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
