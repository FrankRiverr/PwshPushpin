# Shared by the installer builder and the release checks. Only accept
# the reviewed module layout, never a task EXE or a working directory.
function Get-PushpinUserDirectory {
    if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
        throw 'Use PowerShell 7 x64 on Windows.'
    }

    # Use the Windows known folder when Documents is redirected.
    $documents = [Environment]::GetFolderPath('MyDocuments', [Environment+SpecialFolderOption]::DoNotVerify)
    $searchPath = foreach ($path in $env:PSModulePath -split [IO.Path]::PathSeparator) {
        $path.Replace('/', '\').TrimEnd('\')
    }

    $moduleRoot = $null
    foreach ($folder in $documents, (Join-Path $HOME 'Documents')) {
        if (!$folder) {
            continue
        }

        $candidate = Join-Path $folder 'PowerShell\Modules'
        if ($candidate -in $searchPath) {
            $moduleRoot = $candidate
            break
        }
    }

    if (!$moduleRoot) {
        throw 'The current user PowerShell module directory is missing from PSModulePath. Check it in a new pwsh -NoProfile session.'
    }

    $directory = Join-Path $moduleRoot 'PwshPushpin'
    if ((Test-Path -LiteralPath $directory) -and (Get-Item -LiteralPath $directory -Force).LinkType) {
        throw "Refusing to modify a linked module directory at $directory."
    }

    $directory
}

function Get-PushpinFileList {
    $names = [IO.File]::ReadAllLines("$PSScriptRoot\PackageFiles.txt")
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $names) {
        $standard = $name -cmatch '^(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*\.(?:md|ps1|psm1|psd1|json|txt|bin|dll)$'
        $manager = $name -cin 'Private/Launcher/Pushpin.Controller.exe', 'Private/Launcher/Pushpin.Startup.exe'
        if ((!$standard -and !$manager) -or !$seen.Add($name)) {
            throw "Invalid module file list entry '$name'."
        }
    }

    [Array]::Sort($names, [StringComparer]::Ordinal)
    $names
}

function Get-PushpinReleaseInfo {
    param([string]$Directory)

    $manifest = Import-PowerShellDataFile -LiteralPath "$Directory\PwshPushpin.psd1"
    if ($manifest.GUID -ne '2302cb3d-355d-4e4f-b188-1358d5f8d851' -or $manifest.RootModule -cne 'PwshPushpin.psm1' -or
        ($manifest.FunctionsToExport -join ',') -cne 'New-Starter,Get-Starter,Set-Starter' -or
        ($manifest.AliasesToExport -join ',') -cne 'Invoke-Starter' -or $manifest.CmdletsToExport.Count -or $manifest.VariablesToExport.Count) {
        throw 'Unexpected module identity or public API.'
    }

    $version = $null
    if ($manifest.PrivateData.PSData.Prerelease -or ![version]::TryParse($manifest.ModuleVersion, [ref]$version) -or
        $version.Build -lt 0 -or $version.Revision -ge 0 -or $version.ToString() -cne $manifest.ModuleVersion) {
        throw 'Expected a stable module version in major.minor.patch format.'
    }

    if ($version.Major -gt 255 -or $version.Minor -gt 255 -or $version.Build -gt 65535) {
        throw 'Module version exceeds the Windows Installer limit of 255.255.65535.'
    }

    [pscustomobject]@{
        Version   = $version
        Directory = $Directory
        Files     = @(Get-PushpinFileList)
    }
}

function Write-PushpinModule {
    param([string]$Directory)

    $payload = & "$PSScriptRoot\Get-ModulePayload.ps1"
    foreach ($name in Get-PushpinFileList) {
        $target = [IO.Path]::Combine($Directory, $name.Replace('/', '\'))
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        $stream = [IO.File]::Open($target, 'CreateNew', 'Write', 'None')
        try {
            $bytes = $payload[$name]
            $stream.Write($bytes, 0, $bytes.Length)
        } finally {
            $stream.Dispose()
        }
    }
}

function Get-PushpinModuleDigest {
    param([string]$Directory)

    $expected = @(Get-PushpinFileList)
    $files = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($item in Get-ChildItem -LiteralPath $Directory -Recurse -Force) {
        if ($item.LinkType) {
            throw "Unexpected link in module directory: $($item.FullName)"
        }

        if ($item.PSIsContainer) {
            continue
        }

        $name = [IO.Path]::GetRelativePath($Directory, $item.FullName).Replace('\', '/')
        if ($item.Length -gt 32MB -or $name -cnotin $expected) {
            throw "Unexpected module file '$name'."
        }

        $files.Add($name, (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256).Hash)
    }

    # Hash a canonical manifest independently of timestamps and file enumeration order.
    $manifest = [Text.StringBuilder]::new()
    foreach ($name in $expected) {
        if (!$files.ContainsKey($name)) {
            throw "Missing module file '$name'."
        }

        $null = $manifest.Append($files[$name]).Append('  ').Append($name).Append([char]10)
    }

    $bytes = [Text.Encoding]::UTF8.GetBytes($manifest.ToString())
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
}

function Save-PushpinArtifact {
    param([string]$Source, [string]$Directory)

    $name = [IO.Path]::GetFileName($Source)
    $target = [IO.Path]::Combine($Directory, $name)
    $null = [IO.Directory]::CreateDirectory($Directory)
    $hash = (Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash
    [IO.File]::Copy($Source, $target, $false)
    [IO.File]::WriteAllText("$target.sha256", "$hash  $name" + [Environment]::NewLine)
    [pscustomobject]@{
        Name   = $name
        Bytes  = ([IO.FileInfo]$target).Length
        SHA256 = $hash
    }
}

function Invoke-PushpinRegistration {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [Parameter(Mandatory)][ValidateSet('register', 'unregister', 'drain')][string]$Operation
    )

    $helper = Join-Path $Directory 'Private\Launcher\Pushpin.Startup.exe'
    if (!(Test-Path -LiteralPath $helper -PathType Leaf)) {
        throw 'The registration helper is missing. Build the complete module first.'
    }

    $info = [Diagnostics.ProcessStartInfo]::new($helper)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $info.RedirectStandardError = $true
    $info.ArgumentList.Add($Operation)
    $process = [Diagnostics.Process]::Start($info)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $errorText = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        if ($process.ExitCode) {
            throw "Could not $Operation this installation. $($errorText.GetAwaiter().GetResult().Trim())"
        }

        Write-Verbose $output.GetAwaiter().GetResult().Trim()
    } finally {
        $process.Dispose()
    }
}
