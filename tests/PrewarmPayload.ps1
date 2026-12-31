param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

$cases = foreach ($engine in 'pwsh', 'powershell') {
    $noise = [byte[]]::new(1536KB)
    [Random]::new(1729).NextBytes($noise)
    $global:SavedLongText = $engine + ('简体-Δ/abcdef' * 131073) + [Convert]::ToBase64String($noise) + '完'
    $env:PAYLOAD_PROBE = Join-Path $Root "$engine-activity.txt"
    $digest = [Convert]::ToBase64String([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($global:SavedLongText)))
    $task = New-Starter -Prewarm {
        $value = $global:SavedLongText
        $hash = [Security.Cryptography.SHA256]::Create()
        try {
            [Convert]::ToBase64String($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($value)))
        } finally {
            $hash.Dispose()
        }

        [IO.File]::AppendAllText($env:PAYLOAD_PROBE, "$PID,")
        exit 37
    } -Engine $engine -Snapshot Auto -OutputMode Result -OutputFile ".\$engine-data.exe"

    $package = [PwshPushpin.Runtime.Package]::Open($task.FullName)
    $property = $package.GetType().GetProperty('SessionBlob', [Reflection.BindingFlags]'NonPublic,Instance')
    $size = $property.GetValue($package).Length
    Assert-Warm ($size -gt 1MB) 'the protected snapshot spans many pipe reads'
    [pscustomobject]@{ Engine = $engine; File = $task.FullName; Length = $size; Digest = $digest; Ledger = $env:PAYLOAD_PROBE }
}

$global:SavedLongText = 'replacement'
$env:PAYLOAD_PROBE = $null
foreach ($case in $cases) {
    $cold = ConvertFrom-WarmXml (Invoke-WarmProbe $case.File).Out
    Assert-Warm ($cold.Complete -and $cold.ExitCode -eq 37 -and $cold.Output[0] -ceq $case.Digest) 'ordinary snapshot control'
}

try {
    Start-DesktopPool
    foreach ($case in $cases) {
        $before = Wait-DesktopReady $case.Engine
        $reply = ConvertFrom-WarmXml (Invoke-WarmProbe $case.File).Out
        $after = Assert-DesktopHit $before $reply.ProcessId 37 Result
        $records = [IO.File]::ReadAllText($case.Ledger).Split(',', [StringSplitOptions]::RemoveEmptyEntries)
        Assert-Warm ($reply.Complete -and $reply.ExitCode -eq 37 -and $reply.Output[0] -ceq $case.Digest -and
            $records.Length -eq 2 -and $records[1] -eq $before.Worker -and $after.Lost -eq '0') 'large snapshot and no replay'

        [pscustomobject]@{
            Engine = $case.Engine
            ProtectedBytes = $case.Length
            TransferUs = $after.ReadUs
            DecodeUs = $after.DecodeUs
            StageUs = $after.StageUs
            Calls = $records.Length
        } | Export-Csv -LiteralPath "$Root\payload.csv" -Append -NoTypeInformation
    }
} finally {
    Stop-DesktopPool
}

Assert-Warm ($global:SavedLongText -ceq 'replacement') 'caller data intact'
"PASS multilingual session transfer $script:checks"
