#Requires -Version 7.3
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Common.ps1"
$root = Split-Path -Parent $PSScriptRoot
$module = Join-Path $root 'PwshPushpin'

$null = Test-ModuleManifest -Path "$module\PwshPushpin.psd1"
$release = Get-PushpinReleaseInfo $module
$reader = [Reflection.AssemblyName]::GetAssemblyName("$module\Private\ScriptReader\Pushpin.ScriptReader.dll")
if ($reader.Version.ToString(3) -cne $release.Version.ToString()) {
    throw 'Rebuild the editor with src\ScriptReader\Build.ps1 for this module version.'
}

$declared = @([IO.File]::ReadAllLines("$module\PwshPushpin.psm1") -match '^Export-ModuleMember\s')
if ($declared.Count -ne 1 -or $declared[0] -cne 'Export-ModuleMember -Function Get-Starter,New-Starter,Set-Starter -Alias Invoke-Starter') {
    throw 'Module entry exports do not match the public interface.'
}

$files = @($release.Files | ForEach-Object { $_.Replace('/', '\') })
$templates = @($files | Where-Object { $_.EndsWith('.bin', [StringComparison]::Ordinal) } |
    ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_) })
$launcher = "$module\Private\Launcher"
$catalog = Get-Item -LiteralPath "$launcher\Templates.json"
if ($catalog.LinkType -or $catalog.Length -gt 4096) {
    throw 'Invalid template catalog.'
}

$index = ConvertFrom-Json -AsHashtable -InputObject ([IO.File]::ReadAllText($catalog.FullName))
if (Compare-Object $templates @($index.Keys) -CaseSensitive) {
    throw 'The launcher catalog does not match the reviewed package layout.'
}

foreach ($name in $templates) {
    $asset = Get-Item -LiteralPath "$launcher\$name.bin"
    if ($asset.LinkType -or $index[$name] -cnotmatch '^[0-9A-F]{64}$' -or
        (Get-FileHash -LiteralPath $asset.FullName).Hash -cne $index[$name]) {
        throw "Template mismatch for $name."
    }

    $image = [Reflection.PortableExecutable.PEReader]::new($asset.OpenRead())
    try {
        if (!$image.HasMetadata -or $image.PEHeaders.CoffHeader.Machine -ne 'Amd64') {
            throw "Expected an x64 Compact image for $name."
        }
    } finally {
        $image.Dispose()
    }
}

# The installed module has one human-readable entry file. Inline only the
# fixed includes in the development entry point. Separate entry scripts such
# as Invoke-Starter still get the helper files they call directly.
$combined = [Text.StringBuilder]::new()
$includes = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

foreach ($line in [IO.File]::ReadAllLines("$module\PwshPushpin.psm1")) {
    if ($line -match '^\.\s+"\$PSScriptRoot\\(.+\.ps1)"$') {
        $sourceName = $Matches[1]
        if ($sourceName -cnotmatch '^(?:Public|Private)(?:\\[A-Za-z0-9_-]+)*\\[A-Za-z0-9_-]+\.ps1$' -or
            !$includes.Add($sourceName)) {
            throw "Invalid module include $sourceName"
        }

        $include = Get-Item -LiteralPath "$module\$sourceName"
        if ($include.LinkType) {
            throw "Unexpected link in $sourceName."
        }

        $null = $combined.AppendLine("# $sourceName").AppendLine([IO.File]::ReadAllText($include.FullName))
    } else {
        $null = $combined.AppendLine($line)
    }
}

$tokens = $errors = $null
$null = [Management.Automation.Language.Parser]::ParseInput($combined.ToString(), [ref]$tokens, [ref]$errors)
if ($errors.Count) {
    throw $errors[0]
}

$payload = [ordered]@{}
foreach ($file in ($files + @($includes | Where-Object { $_ -cnotin $files }))) {
    $source = if ($file -ceq 'LICENSE.txt') {
        Join-Path $root 'LICENSE'
    } else {
        Join-Path $module $file
    }

    $item = Get-Item -LiteralPath $source
    if ($item.LinkType) {
        throw "Unexpected link in $file."
    }

    $data = [IO.File]::ReadAllBytes($source)
    if ($file -match '\.ps(m|d)?1$') {
        $tokens = $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($source, [ref]$tokens, [ref]$errors)
        if ($errors.Count -or [BitConverter]::ToString($data, 0, 3) -ne 'EF-BB-BF') {
            throw "Invalid source or encoding in $file."
        }
    }

    foreach ($encoding in [Text.Encoding]::UTF8, [Text.Encoding]::Unicode) {
        $text = $encoding.GetString($data)
        if ($text.Contains($root) -or $text.Contains($env:USERPROFILE + '\') -or $text.Contains('.chatgpt-projects')) {
            throw "Machine-specific path in $file."
        }
    }

    if ($file -cnotin $files) {
        continue
    }

    if ($file -eq 'PwshPushpin.psm1') {
        $utf8 = [Text.UTF8Encoding]::new($true)
        $data = [byte[]]($utf8.GetPreamble() + $utf8.GetBytes($combined.ToString()))
    }

    $payload[$file.Replace('\', '/')] = $data
}

$expected = $release.Files
if (Compare-Object -ReferenceObject $expected -DifferenceObject @($payload.Keys) -CaseSensitive) {
    throw 'Module files do not match the installer file list.'
}

$payload
