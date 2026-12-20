#Requires -Version 7.3
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
if (!$IsWindows) {
    throw 'Windows required.'
}

$src = "$PSScriptRoot\src"

$dest = [IO.Directory]::CreateDirectory("$PSScriptRoot\PwshPushpin\Private\Launcher").FullName
$stage = [IO.Directory]::CreateDirectory("$PSScriptRoot\lab\build").FullName
$compiler = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (![IO.File]::Exists($compiler)) {
    $compiler = $compiler.Replace('Framework64', 'Framework')
}

if (![IO.File]::Exists($compiler)) {
    throw 'A .NET Framework 4 C# compiler is required for building the module.'
}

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
$confirm = [IO.File]::ReadAllText("$PSScriptRoot\PwshPushpin\Private\Core\Confirm-Commands.ps1")
$view = [IO.File]::ReadAllText("$runtime\FileView.ps1")
$batch = [IO.File]::ReadAllText("$runtime\Batch.ps1")
$run = [IO.File]::ReadAllText("$runtime\Run.ps1")

$execute = Expand-RuntimeInclude $execute 'Restore.ps1' $restore
$execute = Expand-RuntimeInclude $execute 'Confirm-Commands.ps1' $confirm
$batch = Expand-RuntimeInclude $batch 'FileView.ps1' $view
$run = Expand-RuntimeInclude $run 'FileView.ps1' $view

# Compile against the common PowerShell 5.1 API. The target shell supplies the actual assembly.
$desktop = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$sma = & $desktop -NoLogo -NoProfile -NonInteractive -Command '[System.Management.Automation.PSObject].Assembly.Location'
if ($LASTEXITCODE -or ![IO.File]::Exists($sma)) {
    throw 'Missing Windows PowerShell reference assembly.'
}

$assemblies = "$src\AssemblyState.cs", "$src\AssemblyRestore.cs"
$shared = [IO.Directory]::GetFiles("$src\Shared", '*.cs')
$engine = [IO.Directory]::GetFiles("$src\Engine", '*.cs')
$launcherSources = [IO.Directory]::GetFiles("$src\Launcher", '*.cs')

& $compiler /nologo /target:library /platform:anycpu /optimize+ /define:LOCAL_ENGINE `
    "/r:$sma" /r:System.Security.dll "/out:$stage\Pushpin.LocalEngine.dll" `
    @assemblies @shared @engine
if ($LASTEXITCODE) {
    throw 'The local engine bridge did not compile.'
}

$engineHash = (Get-FileHash -Algorithm SHA256 -LiteralPath "$stage\Pushpin.LocalEngine.dll").Hash
if (!$run.Contains('__LOCAL_ENGINE_HASH__')) {
    throw 'Missing local engine identity.'
}

$run = $run.Replace('__LOCAL_ENGINE_HASH__', $engineHash)
$direct = Expand-RuntimeInclude $run 'Execute.ps1' $execute
$hosts = @{ Execute = $execute; Direct = $direct; Batch = $batch }

foreach ($part in $hosts.Keys) {
    $text = $hosts[$part]
    $tokens = $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
    if ($errors.Count) {
        throw "Generated $part host failed parsing. $($errors[0].Message)"
    }

    [IO.File]::WriteAllText("$stage\$part.ps1", $text, [Text.UTF8Encoding]::new($true))
}

[IO.File]::Copy("$src\Runtime\Quick.ps1", "$stage\Quick.ps1", $true)

$options = @(
    '/nologo', '/platform:anycpu', '/optimize+', '/r:System.Security.dll', '/r:System.Xml.Linq.dll'
    "/resource:$stage\Pushpin.LocalEngine.dll,Pushpin.LocalEngine.dll"
    "/resource:$stage\Quick.ps1,Quick.ps1"
    "/resource:$stage\Execute.ps1,Execute.ps1"
    "/resource:$stage\Direct.ps1,Direct.ps1"
    "/resource:$stage\Batch.ps1,Batch.ps1"
    "/resource:$src\Runtime\Debug.ps1,Debug.ps1"
)
$index = [ordered]@{}

& $compiler /target:library "/out:$stage\Pushpin.Runtime.dll" "/r:$sma" @assemblies @shared @launcherSources @options
if ($LASTEXITCODE) {
    throw 'Runtime library did not compile.'
}

& "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$PSScriptRoot\Build-Native.ps1"
if ($LASTEXITCODE) {
    throw 'The Native AOT build failed.'
}

foreach ($id in 'Detached-User', 'Detached-Admin', 'Legacy-User', 'Legacy-Admin') {
    $index[$id] = (Get-FileHash -LiteralPath "$stage\$id.exe").Hash
}

if (($index.Values | Sort-Object -Unique).Count -ne 4) {
    throw 'Expected unique Windows manifests.'
}

# Publish by replacement so an existing test shell can keep its mapped DLL.
$target = "$dest\Pushpin.Runtime.dll"
$temp = "$stage\$([guid]::NewGuid().ToString('N')).tmp"
[IO.File]::Copy("$stage\Pushpin.Runtime.dll", $temp)
if ([IO.File]::Exists($target)) {
    [IO.File]::Replace($temp, $target, [NullString]::Value)
} else {
    [IO.File]::Move($temp, $target)
}

foreach ($id in $index.Keys) {
    [IO.File]::Copy("$stage\$id.exe", "$dest\$id.bin", $true)
}

[IO.File]::WriteAllText("$dest\Templates.json", ($index | ConvertTo-Json))
'Compiled the manager library and four Native AOT Windows launch templates.'
