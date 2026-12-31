#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$ManifestSHA256
)

$ErrorActionPreference = 'Stop'
$folder = Get-Item -LiteralPath (Split-Path -Parent $PSScriptRoot) -Force
$index = Get-Item -LiteralPath (Join-Path $folder.FullName 'files.csv') -Force
if ($folder.LinkType -or $index.LinkType -or (Get-FileHash -LiteralPath $index.FullName).Hash -ne $ManifestSHA256) {
    throw 'Unexpected guest manifest. Verify its hash against the build host.'
}

$pending = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($item in Import-Csv -LiteralPath $index.FullName) {
    if ($item.Path -notmatch '^[\w.\\-]+$' -or $item.SHA256 -cnotmatch '^[A-F0-9]{64}$') {
        throw 'Unexpected file in the test manifest.'
    }

    $pending.Add($item.Path, $item.SHA256)
}

if (!$pending.ContainsKey('tests\Test-GuestFixture.ps1') -or !$pending.ContainsKey('PwshPushpin\PwshPushpin.psd1')) {
    throw 'Incomplete guest test manifest.'
}

$expected = $pending.Count
$directories = [Collections.Generic.Queue[string]]::new()
$directories.Enqueue($folder.FullName)
while ($directories.Count) {
    foreach ($file in Get-ChildItem -LiteralPath $directories.Dequeue() -Force) {
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Linked fixture path $($file.Name)."
        }

        if ($file.PSIsContainer) {
            $directories.Enqueue($file.FullName)
            continue
        }

        if ($file.FullName -eq $index.FullName) {
            continue
        }

        $relative = $file.FullName.Substring($folder.FullName.Length + 1)
        if (!$pending.ContainsKey($relative) -or (Get-FileHash -LiteralPath $file.FullName).Hash -cne $pending[$relative]) {
            throw "Unexpected or changed fixture file $relative."
        }

        $null = $pending.Remove($relative)
    }
}

if ($pending.Count) {
    throw "Missing $($pending.Count) fixture file(s)."
}

"PASS $expected guest fixture files verified against the build manifest."
