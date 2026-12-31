param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\WarmCommon.ps1"

$module = Import-Module "$Root\模块\PwshPushpin\PwshPushpin.psd1" -PassThru
$assets = "$($module.ModuleBase)\Private\Launcher"
$release = "$Root\reference\Private\Launcher"
$index = Get-Content "$assets\Templates.json" -Raw | ConvertFrom-Json -AsHashtable
$layout = @(& "$PSScriptRoot\..\src\Build\Get-LauncherLayout.ps1")
$published = Import-PowerShellDataFile -LiteralPath "$($module.ModuleBase)\Private\Core\Runtime.lock.psd1"

function Confirm-Rejection {
    param([scriptblock]$Action, [string]$Reason)

    $refused = $false
    try {
        $null = & $Action
    } catch {
        $refused = $_.Exception.GetBaseException() -is [IO.InvalidDataException]
        if (!$refused) {
            throw
        }
    }

    Assert-Warm $refused $Reason
}

$levels = @($layout.MinimumBuild | Sort-Object -Unique)
foreach ($level in $levels) {
    $library = [PwshPushpin.Runtime.LauncherLibrary]::new($level)
    $templates = $layout.Where({ $_.MinimumBuild -eq $level })
    $user = $templates.Where({ $_.Role -eq 'User' })[0].Name
    $admin = $templates.Where({ $_.Role -eq 'Admin' })[0].Name
    $layer = $templates.Where({ $_.Role -eq 'SharedLayer' })[0].Name
    $compat = $templates.Where({ $_.Role -eq 'PublishedLayer' })[0].Name
    $base = $index[$user]
    $old = $published["$user.bin"]

    foreach ($elevated in $false, $true) {
        $id = if ($elevated) { $admin } else { $user }
        $image = $library.ReadBase($assets, $elevated)
        Assert-Warm ([PwshPushpin.Runtime.Package]::Digest($image) -ceq $index[$id]) "base selection $id"
        Confirm-Rejection { $library.Identify($index[$id], !$elevated, $null) } 'mismatched elevation'
        Confirm-Rejection { $library.ReadBase($release, $elevated) } 'published assets are read-only'
    }

    if ($level -gt 0) {
        $previous = [PwshPushpin.Runtime.LauncherLibrary]::new($level - 1)
        $image = $previous.ReadBase($assets, $false)
        Assert-Warm ([PwshPushpin.Runtime.Package]::Digest($image) -cne $base) 'select the previous Windows platform below its cutoff'
    }

    $shared = $library.ReadLayer($assets, $base)
    Assert-Warm ([PwshPushpin.Runtime.Package]::Digest($shared) -ceq $index[$layer]) 'shared layer for a current base'
    Assert-Warm ($library.Identify($base, $false, $index[$layer]).Catalog -ceq 'Current') 'identify current layer'
    Confirm-Rejection { $library.Identify($base, $false, $index[$compat]) } 'refuse the compatibility layer on the current base'
    Confirm-Rejection { $library.Identify($index[$admin], $true, $index[$layer]) } 'refuse decorated administrator tasks'
    Confirm-Rejection { $library.ReadLayer($assets, $index[$admin]) } 'no prewarm for administrators'
    Confirm-Rejection { $library.RequireCurrent($index[$layer], $false) } 'a layer cannot act as a base'

    if ($old) {
        $standalone = $library.ReadLayer($assets, $old)
        Assert-Warm ([PwshPushpin.Runtime.Package]::Digest($standalone) -ceq $index[$compat]) 'published layer for a published base'
        Assert-Warm ($library.Identify($old, $false, $index[$compat]).Catalog -ceq 'Published') 'identify published layer'
        Confirm-Rejection { $library.Identify($old, $false, $index[$layer]) } 'refuse the shared layer on a published base'
        Confirm-Rejection { $library.RequireCurrent($old, $false) } 'prevent published emission'
    }
}

$file = New-Starter { 42 } -OutputFile .\starter.exe -Snapshot Light
$meta = Get-Starter $file
$package = [PwshPushpin.Runtime.Package]::Open($file.FullName)
$library = [PwshPushpin.Runtime.LauncherLibrary]::Current
$currentName = $library.Identify($meta.RuntimeId, $false, $null).Name
$oldBase = [IO.File]::ReadAllBytes("$release\$currentName.bin")
Confirm-Rejection {
    [PwshPushpin.Runtime.Package]::Create($oldBase, $package.Data, 'Auto', $false)
} 'the low-level writer rejects published templates'
$other = $library.ReadLayer($assets, $published["$currentName.bin"])
Confirm-Rejection { $package.Decorate($other, '1') } 'the low-level decorator rejects a mismatched template'

$shadow = [IO.Directory]::CreateDirectory("$Root\untrusted\Private\Launcher").FullName
Copy-Item -LiteralPath "$($module.ModuleBase)\PwshPushpin.psd1" -Destination "$Root\untrusted\PwshPushpin.psd1"
$altered = $library.ReadBase($assets, $false)
$altered[-1] = $altered[-1] -bxor 1
[IO.File]::WriteAllBytes("$shadow\$currentName.bin", $altered)
$index[$currentName] = [PwshPushpin.Runtime.Package]::Digest($altered)
$index | ConvertTo-Json | Set-Content "$shadow\Templates.json"
Confirm-Rejection { $library.ReadBase($shadow, $false) } 'a replacement JSON index cannot authorize new template bytes'
Confirm-Rejection {
    Set-Starter $file.FullName -RuntimeFrom "$Root\untrusted\PwshPushpin.psd1" -OutputFile .\untrusted.exe
} 'validate the donor with the loaded module'
Assert-Warm (!(Test-Path .\untrusted.exe)) 'refusal happens before writing'
Assert-Warm ((Get-Starter $file).TaskId -ceq $meta.TaskId) 'the supplied task survived rejections'

"Checks catalog $script:checks across $($levels.Count) Windows build cutoffs"
"PASS launcher catalog, role selection, elevation and donor checks"
