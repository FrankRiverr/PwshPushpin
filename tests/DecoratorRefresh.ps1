param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

foreach ($engine in 'pwsh', 'powershell') {
    New-PublishedTask -Engine $engine -Case Legacy -OutputFile "$Root\original-$engine.exe"
}

& "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$PSScriptRoot\PreviousDecorator.ps1" $Root
Assert-Warm ($LASTEXITCODE -eq 0) 'preparing the prior layers'

function Confirm-BadRefresh {
    param([scriptblock]$Edit)

    $refused = $false
    try {
        $null = & $Edit
    } catch {
        $refused = $_.Exception.Message -match 'standalone task|without changing'
    }

    Assert-Warm $refused 'reject incompatible refresh options'
}

try {
    Start-DesktopPool
    foreach ($engine in 'pwsh', 'powershell') {
        foreach ($kind in 'original', 'compact') {
            $file = "$Root\$kind-$engine"
            $old = "$file-wrapped.exe"
            $hash = (Get-FileHash -LiteralPath $old).Hash
            $base = (Get-FileHash -LiteralPath "$file.exe").Hash
            $prior = Get-Starter $old
            Assert-Warm ($prior.RuntimeCatalog -eq 'Published' -and $prior.DecoratorCatalog -eq 'Published' -and
                $prior.BaseDigest -ceq $base) 'recognize the original pair'

            Confirm-BadRefresh { Set-Starter "$file.exe" -UpdateDecorator -InPlace }
            Confirm-BadRefresh { Set-Starter $old -UpdateDecorator -InPlace -WindowMode Hidden }
            Confirm-BadRefresh { Set-Starter $old -UpdateDecorator -InPlace -UpdateRuntime }
            Confirm-BadRefresh { Set-Starter $old -UpdateDecorator -InPlace -RuntimeFrom "$file.exe" }
            Confirm-BadRefresh { Set-Starter $old -UpdateDecorator -InPlace -Prewarm:$false }
            Confirm-BadRefresh { Set-Starter $old -UpdateDecorator -InPlace -Group 4 }
            $null = Set-Starter $old -UpdateDecorator -InPlace -WhatIf
            Assert-Warm ((Get-FileHash $old).Hash -ceq $hash) 'no overwrite in preview'

            $copy = Set-Starter $old -UpdateDecorator -OutputFile "$file-new.exe"
            $info = Get-Starter $copy
            Assert-Warm ($info.DecoratorCatalog -eq 'Current' -and $info.DecoratorId -cne $prior.DecoratorId -and
                $info.RuntimeId -ceq $prior.RuntimeId -and $info.Group -ceq $prior.Group -and
                $info.BaseDigest -ceq $base -and $info.TaskId -ceq $prior.TaskId) 'replace only the outer template'
            $updated = (Get-FileHash $copy).Hash
            $null = Set-Starter $copy.FullName -UpdateDecorator -InPlace
            Assert-Warm ((Get-FileHash $copy).Hash -ceq $updated) 'current layer is idempotent'
            $null = Set-Starter $old -UpdateDecorator -InPlace -BackupFile "$file-backup.exe"
            Assert-Warm ((Get-FileHash "$file-backup.exe").Hash -ceq $hash -and
                (Get-Starter $old).DecoratorId -ceq $info.DecoratorId) 'verified in-place update'

            $restored = Set-Starter $old -Prewarm:$false -OutputFile "$file-restored.exe"
            Assert-Warm ((Get-FileHash $restored).Hash -ceq $base) 'byte-for-byte original recovery'
            $message = if ($kind -eq 'compact') { 'release-1.1.x' } else { 'release-1.0.0' }
            $before = Wait-DesktopReady $engine
            $result = ConvertFrom-WarmXml (Invoke-WarmProbe $old).Out
            Assert-Warm ($result.Complete -and $result.ExitCode -eq 37 -and $result.TaskId -ceq $info.TaskId -and
                $result.Output[0] -ceq $message) 'same task after layer refresh'
            $null = Assert-DesktopHit $before $result.ProcessId 37 Result
            "$kind $engine updated and dispatched"
        }
    }
} finally {
    Stop-DesktopPool
}

"PASS decorator refresh $script:checks"
