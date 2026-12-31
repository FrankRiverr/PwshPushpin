#Requires -Version 7.3
[CmdletBinding()]
param(
    [switch]$BuildOnly,
    [string]$Wix = 'wix.exe',
    [string]$WixUI = 'WixToolset.UI.wixext/5.0.2',
    [string]$Destination = "$PSScriptRoot\..\dist\windows"
)

$ErrorActionPreference = 'Stop'
if (!$IsWindows) {
    throw 'Build on Windows x64.'
}
. "$PSScriptRoot\Common.ps1"
$wixPath = (Get-Command $Wix -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$toolVersion = & $wixPath --version
if ($LASTEXITCODE -or $toolVersion -notmatch '^5\.0\.2(?:\+|$)') {
    throw 'Use WiX Toolset 5.0.2.'
}

$work = [IO.Directory]::CreateDirectory("$PSScriptRoot\..\lab\msi-$([guid]::NewGuid().ToString("N").Substring(0,8))").FullName
$stage = Join-Path $work 'PwshPushpin'
Write-PushpinModule $stage
$pkg = Get-PushpinReleaseInfo $stage
$digest = Get-PushpinModuleDigest $stage
$name = "PwshPushpin-$($pkg.Version)-win-x64.msi"
$target = "$work\$name"

# Each file has its own automatic, destination-based component GUID. All
# source paths are absolute paths into the verified module staging area.
# WiX otherwise searches the caller's directory before an unnamed bind path.
$ns = 'http://wixtoolset.org/schemas/v4/wxs'
[xml]$xml = '<Wix xmlns="http://wixtoolset.org/schemas/v4/wxs"><Fragment><DirectoryRef Id="INSTALLFOLDER"/><ComponentGroup Id="PushpinFiles"/></Fragment></Wix>'
$dirs = @{'' = $xml.Wix.Fragment.DirectoryRef }

foreach ($path in $pkg.Files) {
    $rel = ''

    foreach ($part in ($path.Split('/') | Select-Object -SkipLast 1)) {
        $parent = $dirs[$rel]
        $rel += ($part + '/')
        if (!$dirs.ContainsKey($rel)) {
            $d = $xml.CreateElement('Directory', $ns)
            $d.SetAttribute('Id', 'dir_' + ($rel -replace '\W', '_'))
            $d.SetAttribute('Name', $part)
            $dirs[$rel] = $parent.AppendChild($d)
        }
    }

    $id = ($path -replace '\W', '_')
    $comp = $xml.CreateElement('Component', $ns)
    $comp.SetAttribute('Id', 'cmp_' + $id)
    $comp.SetAttribute('Guid', '*')
    $comp.SetAttribute('Bitness', 'always64')

    $file = $xml.CreateElement('File', $ns)
    $file.SetAttribute('Id', 'file_' + $id)
    $file.SetAttribute('KeyPath', 'yes')
    $file.SetAttribute('Source', [IO.Path]::Combine($pkg.Directory, $path.Replace('/', '\')))
    $null = $comp.AppendChild($file)
    $null = $dirs[$rel].AppendChild($comp)

    $ref = $xml.CreateElement('ComponentRef', $ns)
    $ref.SetAttribute('Id', 'cmp_' + $id)
    $null = $xml.Wix.Fragment.ComponentGroup.AppendChild($ref)
}

$xml.Save("$work\Files.wxs")

# Derive the product identity from the release and the exact installed bytes.
$key = [Text.Encoding]::UTF8.GetBytes("PwshPushpin/x64/$($pkg.Version)/$digest")
$bytes = [Security.Cryptography.SHA256]::HashData($key)
$bytes[7] = ($bytes[7] -band 15) -bor 128
$bytes[8] = ($bytes[8] -band 63) -bor 128
$product = [guid]::new([byte[]]$bytes[0..15]).ToString('B').ToUpperInvariant()

$opts = @('build', '-arch', 'x64', '-ext', $WixUI, '-culture', 'en-US', '-intermediateFolder', "$work\obj", '-o', $target,
    '-d', "RegistrationExe=$stage\Private\Launcher\Pushpin.Startup.exe",
    '-d', "ProductCode=$product", '-d', "Digest=$digest", '-d', "ModuleVersion=$($pkg.Version)",
    "$PSScriptRoot\PwshPushpin.wxs", "$work\Files.wxs")

& $wixPath @opts
if ($LASTEXITCODE) {
    throw "WiX build failed in $work."
}

& $wixPath msi validate $target -intermediateFolder "$work\validation"
if ($LASTEXITCODE) {
    throw "Windows Installer ICE validation failed in $work."
}

$testOptions = @()
if ($BuildOnly) {
    $testOptions += '-DatabaseOnly'
}

$null = Save-PushpinArtifact $target "$work\candidate"
& "$PSHOME\pwsh.exe" -NoProfile -NonInteractive -File "$PSScriptRoot\Test-Packages.ps1" -ExpectedDigest $digest -Msi "$work\candidate\$name" @testOptions
if ($LASTEXITCODE) {
    throw 'MSI verification failed.'
}

"Windows Installer $($pkg.Version) / $product"
Save-PushpinArtifact $target ([IO.Path]::GetFullPath($Destination))
