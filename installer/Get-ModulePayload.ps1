#Requires -Version 7.3
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$module = Join-Path $root 'PwshPushpin'

$null = Test-ModuleManifest -Path "$module\PwshPushpin.psd1"
$api = Import-PowerShellDataFile -LiteralPath "$module\PwshPushpin.psd1"
$reader = [Reflection.AssemblyName]::GetAssemblyName("$module\Private\ScriptReader\Pushpin.ScriptReader.dll")
if ($reader.Version.ToString(3) -cne $api.ModuleVersion) {
    throw 'Rebuild the editor with src\ScriptReader\Build.ps1 for this module version.'
}

if (($api.FunctionsToExport -join ',') -cne 'New-Starter,Get-Starter,Set-Starter' -or
    ($api.AliasesToExport -join ',') -cne 'Invoke-Starter' -or
    $api.VariablesToExport.Count -or $api.CmdletsToExport.Count) {
    throw 'Unexpected public API.'
}

$declared = @([IO.File]::ReadAllLines("$module\PwshPushpin.psm1") -match '^Export-ModuleMember\s')
if ($declared.Count -ne 1 -or $declared[0] -cne 'Export-ModuleMember -Function Get-Starter,New-Starter,Set-Starter -Alias Invoke-Starter') {
    throw 'Module entry exports do not match the public interface.'
}

$files = @('PwshPushpin.psd1', 'PwshPushpin.psm1', 'GUIDELINES.md', 'LICENSE.txt',
    'Public\New-Starter.ps1', 'Public\Set-Starter.ps1', 'Public\Get-Starter.ps1', 'Private\ScriptReader\Read-ScriptDraft.ps1',

    'Private\PathManager\SnapshotGraph.ps1',
    'Private\PathManager\SnapshotPolicy.ps1',
    'Private\PathManager\VariableBindings.ps1',
    'Private\PathManager\SessionSnapshot.ps1',

    'Private\Core\TaskFactory.ps1', 'Private\Core\Confirm-Commands.ps1',
    'Private\Core\DraftSession.ps1', 'Private\Core\Runtime.lock.psd1',
    'Private\Core\Receive-Result.ps1', 'Private\Core\Show-Help.ps1', 'Private\Core\Apply-Session.ps1', 'Private\Core\Package.ps1', 'Private\Core\WindowPolicy.ps1',

    'Private\Launcher\Templates.json', 'Private\Launcher\Pushpin.Runtime.dll',
    'Private\Launcher\Detached-Admin.bin', 'Private\Launcher\Detached-User.bin', 'Private\Launcher\Legacy-Admin.bin', 'Private\Launcher\Legacy-User.bin',

    'Private\PathManager\PathManager.ps1', 'Private\PathManager\Save-CommandBindings.ps1',

    'Private\ScriptReader\License.txt', 'Private\ScriptReader\Read-PushpinDraft.ps1',
    'Private\ScriptReader\Pushpin.ScriptReader.dll')

$index = ConvertFrom-Json -AsHashtable -InputObject ([IO.File]::ReadAllText("$module\Private\Launcher\Templates.json"))

foreach ($name in $index.Keys) {
    if ((Get-FileHash -LiteralPath "$module\Private\Launcher\$name.bin").Hash -cne $index[$name]) {
        throw "Template mismatch for $name."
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
        if ($sourceName -notin $files -or !$includes.Add($sourceName)) {
            throw "Invalid module include $sourceName"
        }

        $null = $combined.AppendLine("# $sourceName").AppendLine([IO.File]::ReadAllText("$module\$sourceName"))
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
foreach ($file in $files) {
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

    if ($includes.Contains($file) -and $file -notin 'Private\Core\Package.ps1', 'Private\Core\WindowPolicy.ps1') {
        continue
    }

    if ($file -eq 'PwshPushpin.psm1') {
        $utf8 = [Text.UTF8Encoding]::new($true)
        $data = [byte[]]($utf8.GetPreamble() + $utf8.GetBytes($combined.ToString()))
    }

    $payload[$file.Replace('\', '/')] = $data
}

$expected = [IO.File]::ReadAllLines("$PSScriptRoot\PackageFiles.txt")
if (Compare-Object -ReferenceObject $expected -DifferenceObject @($payload.Keys) -CaseSensitive) {
    throw 'Module files do not match the installer file list.'
}

$payload
