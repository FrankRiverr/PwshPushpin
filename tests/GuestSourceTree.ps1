#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ExpectedComputer
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\GuestCommon.ps1"
. "$PSScriptRoot\..\installer\SourceTree.ps1"
Confirm-GuestEnvironment $ExpectedComputer $false

$sandbox = Join-Path "$PSScriptRoot\..\lab" ('directories-' + [guid]::NewGuid().ToString('N'))
$profilePath = Join-Path $sandbox 'PowerShell'
$modulePath = Join-Path $profilePath 'Modules'
$root = Join-Path $modulePath 'PwshPushpin'
$receipt = Join-Path $root '.source-directories'
$null = New-Item -ItemType Directory -Path $sandbox

$tree = [PushpinSourceTree]::new($root)
$tree.Prepare()
$tree.Rollback()
Assert-Guest (![IO.Directory]::Exists($profilePath)) 'Failed installation left directories.'

$tree = [PushpinSourceTree]::new($root)
$tree.Prepare()
$null = [IO.Directory]::CreateDirectory("$root\2.0.0")
$manifest = "$root\2.0.0\PwshPushpin.psd1"
[IO.File]::WriteAllText($manifest, '@{}')
$another = [PushpinSourceTree]::new($root)
$another.Prepare()
$another.Rollback()
$tree.Release()
Assert-Guest ([IO.File]::Exists($receipt) -and [IO.File]::ReadAllText($manifest) -ceq '@{}') 'Sibling version or ownership record lost.'
[IO.File]::Delete($manifest)
[IO.Directory]::Delete("$root\2.0.0", $false)
[PushpinSourceTree]::new($root).Release()
Assert-Guest (![IO.Directory]::Exists($profilePath)) 'Last version left an owned directory.'

$tree = [PushpinSourceTree]::new($root)
$tree.Prepare()
$note = "$modulePath\keep.txt"
[IO.File]::WriteAllText($note, 'keep')
$tree.Release()
Assert-Guest ([IO.File]::ReadAllText($note) -ceq 'keep' -and ![IO.Directory]::Exists($root)) 'User file or module root mismatch.'

$tree = [PushpinSourceTree]::new($root)
$tree.Prepare()
[IO.File]::WriteAllText($receipt, 'unrelated')
$tree.Release()
Assert-Guest ([IO.File]::ReadAllText($receipt) -ceq 'unrelated') 'An invalid ownership record was treated as authorization.'
'PASS failed install, sibling preservation, last removal, unrelated files and invalid ownership records.'
