#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Compiler,
    [Parameter(Mandatory)][string]$PowerShellAssembly,
    [Parameter(Mandatory)][string[]]$CommonSources,
    [Parameter(Mandatory)][string]$Stage
)

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath("$PSScriptRoot\..\..")
$src = "$root\src"
foreach ($file in Get-ChildItem -LiteralPath "$src\Runtime" -Filter *.ps1) {
    $tokens = $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    if ($errors.Count) {
        throw "$($file.Name) $($errors[0].Message)"
    }
}

function Expand-RuntimeInclude {
    param([string]$Source, [string]$Name, [string]$Content)

    $site = '. "$PSScriptRoot\' + $Name + '"'
    $at = $Source.IndexOf($site, [StringComparison]::Ordinal)
    if ($at -lt 0 -or $at -ne $Source.LastIndexOf($site, [StringComparison]::Ordinal)) {
        throw "Expected one runtime include for $Name."
    }

    $start = $Source.LastIndexOf("`n", $at) + 1
    $indent = $Source.Substring($start, $at - $start)
    if ($indent.Trim().Length) {
        throw "Unexpected code before $Name."
    }

    $body = ($Content.TrimEnd() -split '\r?\n') -join ("`r`n" + $indent)
    $Source.Replace($site, $body)
}

$runtime = "$src\Runtime"
$execute = [IO.File]::ReadAllText("$runtime\Execute.ps1")
$restore = [IO.File]::ReadAllText("$runtime\Restore.ps1")
$confirm = [IO.File]::ReadAllText("$root\PwshPushpin\Private\Core\Confirm-Commands.ps1")
$view = [IO.File]::ReadAllText("$runtime\FileView.ps1")
$batch = [IO.File]::ReadAllText("$runtime\Batch.ps1")
$run = [IO.File]::ReadAllText("$runtime\Run.ps1")

$execute = Expand-RuntimeInclude $execute 'Restore.ps1' $restore
$execute = Expand-RuntimeInclude $execute 'Confirm-Commands.ps1' $confirm
$batch = Expand-RuntimeInclude $batch 'FileView.ps1' $view
$run = Expand-RuntimeInclude $run 'FileView.ps1' $view

$engine = [IO.Directory]::GetFiles("$src\Engine", '*.cs')
& $Compiler /nologo /target:library /platform:anycpu /optimize+ /define:LOCAL_ENGINE `
    "/r:$PowerShellAssembly" /r:System.Security.dll "/out:$Stage\Pushpin.LocalEngine.dll" `
    @CommonSources @engine
if ($LASTEXITCODE) {
    throw 'The local engine bridge did not compile.'
}

$engineHash = (Get-FileHash -Algorithm SHA256 -LiteralPath "$Stage\Pushpin.LocalEngine.dll").Hash
if (!$run.Contains('__LOCAL_ENGINE_HASH__')) {
    throw 'Missing local engine identity.'
}

$run = $run.Replace('__LOCAL_ENGINE_HASH__', $engineHash)
$execute = (($execute.TrimEnd() -split '\r?\n') -join "`r`n") + "`r`n"
$run = ($run -split '\r?\n') -join "`r`n"

$direct = Expand-RuntimeInclude $run 'Execute.ps1' $execute
$hosts = @{ Execute = $execute; Direct = $direct; Batch = $batch }

foreach ($part in $hosts.Keys) {
    $text = $hosts[$part]
    $tokens = $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    if ($errors.Count) {
        throw "Generated $part host failed parsing. $($errors[0].Message)"
    }

    [IO.File]::WriteAllText("$Stage\$part.ps1", $text, [Text.UTF8Encoding]::new($true))
}

[IO.File]::Copy("$src\Runtime\Quick.ps1", "$Stage\Quick.ps1", $true)

# Direct.ps1 already contains the complete Execute.ps1 body. Keep one plaintext copy.
$direct = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes("$Stage\Direct.ps1"))
$scriptBytes = [IO.File]::ReadAllBytes("$Stage\Execute.ps1")
$stamp = [Text.Encoding]::UTF8.GetPreamble()
if ([BitConverter]::ToString($scriptBytes, 0, $stamp.Length) -cne [BitConverter]::ToString($stamp)) {
    throw 'Expected a UTF-8 runner with a byte order mark.'
}

$body = [Text.Encoding]::Latin1.GetString($scriptBytes, $stamp.Length, $scriptBytes.Length - $stamp.Length)
$start = $direct.IndexOf($body, [StringComparison]::Ordinal)
if (!$body.Length -or $start -lt 0 -or $start -ne $direct.LastIndexOf($body, [StringComparison]::Ordinal)) {
    throw 'Expected an exact, unique copy of the batch script in the direct runner.'
}

$section = 'internal static class ExecuteSection { internal const int Offset = ' + $start +
    ', Length = ' + $body.Length + '; }'
[IO.File]::WriteAllText("$Stage\ExecuteSection.cs", $section, [Text.Encoding]::ASCII)
