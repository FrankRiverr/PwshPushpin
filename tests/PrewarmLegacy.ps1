param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

foreach ($target in 'pwsh', 'powershell') {
    New-PublishedTask -Engine $target -Case Legacy -OutputFile "$Root\$target.exe"
}

try {
    Start-DesktopPool
    foreach ($target in 'pwsh', 'powershell') {
        $path = "$Root\$target.exe"
        $digest = (Get-FileHash -LiteralPath $path).Hash
        $before = Wait-DesktopReady $target
        Assert-Warm (!(Get-Starter $path).Prewarm) 'original launcher has no implicit prewarm policy'

        $plain = ConvertFrom-WarmXml (Invoke-WarmProbe $path).Out
        Assert-Warm ($plain.Complete -and $plain.ExitCode -eq 37 -and $plain.ProcessId -ne $before.Worker -and
            (Get-DesktopStatus $target).Worker -eq $before.Worker) 'unmodified direct run stays cold'

        $viaModule = Invoke-Starter $path -Prewarm -StandardInput ''
        $next = Assert-DesktopHit $before $viaModule.ProcessId 37 Invoke
        $reply = Receive-WarmProbe (Start-WarmProbe -Path $script:ctl -Arguments @('run', $path))
        $viaManager = ConvertFrom-WarmXml $reply.Out
        $ready = Assert-DesktopHit $next $viaManager.ProcessId 37 Manager
        foreach ($result in $plain, $viaModule, $viaManager) {
            Assert-Warm ($result.Complete -and $result.TaskId -ceq $plain.TaskId -and
                $result.Output[0] -ceq 'release-1.0.0' -and $result.ExitCode -eq 37) 'compatible receipt'
        }

        $copy = Set-Starter $path -Prewarm -OutputFile ".\$target-new.exe"
        $info = Get-Starter $copy
        $restored = Set-Starter $copy.FullName -Prewarm:$false -OutputFile ".\$target-restored.exe"
        Assert-Warm ($info.BaseDigest -ceq $digest -and $info.RuntimeCatalog -ceq 'Published' -and
            $info.DecoratorTemplate -like '*-Prewarm' -and $info.DecoratorTemplate -notlike '*-Shared-Prewarm' -and $info.TaskId -ceq $plain.TaskId -and
            (Get-FileHash $restored.FullName).Hash -ceq $digest) 'published base survives a round trip'

        $converted = ConvertFrom-WarmXml (Invoke-WarmProbe $copy.FullName).Out
        $null = Assert-DesktopHit $ready $converted.ProcessId 37 Result
        Assert-Warm ($converted.Complete -and $converted.TaskId -ceq $plain.TaskId -and $converted.Output[0] -ceq 'release-1.0.0' -and
            (Get-FileHash -LiteralPath $path).Hash -ceq $digest -and
            (Get-Starter $copy -Command) -ceq (Get-Starter $path -Command)) 'conversion preserves the original release file'
    }
} finally {
    Stop-DesktopPool
}

Remove-Alias -Scope Global -Name echo -Force
$full = New-Starter -Prewarm {
    if (Get-Alias -Name echo -ErrorAction Ignore) {
        exit 1
    }

    'absent'
    exit 37
} -OutputFile .\full.exe -Snapshot Full -OutputMode Result -WarningAction SilentlyContinue

$fullDigest = (Get-FileHash -LiteralPath $full.FullName).Hash
foreach ($reference in "$Root\pwsh.exe", "$Root\reference\PwshPushpin.psd1") {
    $refused = $false
    try {
        $null = Set-Starter $full.FullName -InPlace -RuntimeFrom $reference -BackupFile .\unwanted.exe
    } catch {
        $refused = $_.Exception.Message -like '*New bases require the current runtime*'
    }

    Assert-Warm ($refused -and (Get-FileHash -LiteralPath $full.FullName).Hash -ceq $fullDigest -and
        !(Test-Path -LiteralPath .\unwanted.exe)) 'no silent downgrade of a Full snapshot'
}

$ordinary = Set-Starter $full.FullName -Prewarm:$false -OutputFile .\full-ordinary.exe
Assert-Warm ((Get-FileHash $ordinary.FullName).Hash -ceq (Get-Starter $full).BaseDigest -and
    (Get-Starter $ordinary).TaskId -ceq (Get-Starter $full).TaskId) 'current base survives Full recovery'
$reply = ConvertFrom-WarmXml (Invoke-WarmProbe $ordinary.FullName).Out
Assert-Warm ($reply.Complete -and $reply.ExitCode -eq 37 -and $reply.Output[0] -ceq 'absent') 'ordinary Full still restores removed commands'

"PASS published 1.0.0 launcher compatibility $script:checks"
