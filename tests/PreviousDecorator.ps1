param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\WarmCommon.ps1"
$null = Import-Module "$Root\compact\PwshPushpin.psd1"

$env:PREWARM_VALUE = '1.1.x'
foreach ($engine in 'pwsh', 'powershell') {
    $null = New-Starter {
        "release-$env:PREWARM_VALUE"
        exit 37
    } -OutputFile "$Root\compact-$engine.exe" -Engine $engine -Snapshot Light -OutputMode Result

    foreach ($kind in 'original', 'compact') {
        $file = "$Root\$kind-$engine"
        $null = Set-Starter "$file.exe" -Prewarm -OutputFile "$file-wrapped.exe"
    }
}
