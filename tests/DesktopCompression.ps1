param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

$reference = "$Root\reference\PwshPushpin.psd1"

function Confirm-RejectedDowngrade {
    param([IO.FileInfo]$Task, [string]$Reference)

    $digest = (Get-FileHash -LiteralPath $Task.FullName).Hash
    $refused = $false
    try {
        $null = Set-Starter $Task.FullName -RuntimeFrom $Reference -InPlace -BackupFile .\unexpected.exe
    } catch {
        $refused = $_.Exception.Message -like '*New bases require the current runtime*'
    }

    Assert-Warm ($refused -and !(Test-Path -LiteralPath .\unexpected.exe) -and
        (Get-FileHash -LiteralPath $Task.FullName).Hash -ceq $digest) 'a rejected downgrade leaves the task intact'
}

function Test-VariableBounds {
    $assembly = [PwshPushpin.Runtime.Package].Assembly
    $type = $assembly.GetType('PwshPushpin.Runtime.TaskVariableBlock', $true)
    $method = $type.GetMethod('Read', [Reflection.BindingFlags]'Static,NonPublic')
    $writer = $assembly.GetType('PwshPushpin.Runtime.CompressedVariables', $true)
    $pack = $writer.GetMethod('TryPack', [Reflection.BindingFlags]'Static,NonPublic')
    $rng = [Random]::new(314159)
    $random = [byte[]]::new(81920)
    for ($i = 0; $i -lt $random.Length; $i++) {
        $random[$i] = $rng.Next(128)
    }

    foreach ($sample in ('x' * 65535), ('x' * 65536), [Text.Encoding]::ASCII.GetString($random)) {
        $packed = $pack.Invoke($null, [object[]]@($sample, [Text.Encoding]::UTF8))
        try {
            Assert-Warm (($null -ne $packed) -eq ($sample.Length -eq 65536)) 'variable size and savings thresholds'
        } finally {
            if ($packed) {
                $packed.Dispose()
            }
        }
    }

    $text = 'x' * 80000
    $bytes = [Text.Encoding]::UTF8.GetBytes($text)
    $buffer = [IO.MemoryStream]::new()
    try {
        $deflate = [IO.Compression.DeflateStream]::new($buffer, [IO.Compression.CompressionLevel]::Optimal, $true)
        try {
            $deflate.Write($bytes, 0, $bytes.Length)
        } finally {
            $deflate.Dispose()
        }

        $packed = $buffer.ToArray()
    } finally {
        $buffer.Dispose()
    }

    foreach ($values in @(
        @(80000, $packed.Length),
        @(-1, $packed.Length),
        @(80000, -1),
        @(80000, ($packed.Length + 1)),
        @(79999, $packed.Length),
        @(80001, $packed.Length),
        @((64MB + 1), $packed.Length)
    )) {
        $frame = [BitConverter]::GetBytes([int]$values[0]) + [BitConverter]::GetBytes([int]$values[1]) + $packed
        $reader = [IO.BinaryReader]::new([IO.MemoryStream]::new([byte[]]$frame, $false))
        $expected = $values[0] -eq 80000 -and $values[1] -eq $packed.Length
        $valid = $false
        try {
            $answer = $method.Invoke($null, [object[]]@($reader, [Text.Encoding]::UTF8))
            $valid = $expected -and $answer -ceq $text
        } catch {
            $valid = !$expected -and $_.Exception.GetBaseException() -is [IO.InvalidDataException]
        } finally {
            $reader.Dispose()
        }

        Assert-Warm $valid "variable size check $values"
    }
}

function Test-TaskResult {
    param([IO.FileInfo]$File, [string]$Digest)

    $reply = Invoke-WarmProbe $File.FullName
    Assert-Warm ($reply.Code -eq 37 -and !$reply.Error) "direct result for $($File.Name) $($reply.Error)"
    $receipt = ConvertFrom-WarmXml $reply.Out
    Assert-Warm ($receipt.Complete -and $receipt.ExitCode -eq 37 -and $receipt.Output[0] -ceq $Digest) 'multilingual data and status'
    $receipt.ProcessId
}

$tasks = foreach ($engine in 'pwsh', 'powershell') {
    $global:SavedVariableValue = ("压缩 Ω Δ — á `n" * 32768) + $engine
    $digest = [Convert]::ToBase64String([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($global:SavedVariableValue)))
    $plain = New-Starter {
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            [Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($global:SavedVariableValue)))
        } finally {
            $sha.Dispose()
        }

        exit 37
    } -Engine $engine -Snapshot Medium -OutputMode Result -OutputFile ".\$engine-plain.exe"

    $original = Get-Starter $plain
    $warm = Set-Starter $plain.FullName -Prewarm -OutputFile ".\$engine-warm.exe"
    $unwrapped = Set-Starter $warm.FullName -Prewarm:$false -OutputFile ".\$engine-back.exe"
    New-PublishedTask -Case Variable -Engine $engine -OutputFile ".\$engine-published.exe"
    $old = Get-Item -LiteralPath ".\$engine-published.exe"
    $oldLayer = Set-Starter $old.FullName -Prewarm -OutputFile ".\$engine-published-warm.exe"
    $upgraded = Set-Starter $oldLayer.FullName -UpdateRuntime -OutputFile ".\$engine-updated.exe"
    Confirm-RejectedDowngrade $warm $reference
    Confirm-RejectedDowngrade $warm $old.FullName
    $backByFile = Set-Starter $oldLayer.FullName -RuntimeFrom $warm.FullName -OutputFile ".\$engine-using-current-file.exe"
    $backByManifest = Set-Starter $oldLayer.FullName -RuntimeFrom "$Root\模块\PwshPushpin\PwshPushpin.psd1" -OutputFile ".\$engine-using-current-manifest.exe"
    $info = Get-Starter $warm
    Assert-Warm ($info.VariableCompression -eq 'Deflate' -and $info.TaskId -ceq $original.TaskId -and
        $info.BaseDigest -ceq (Get-FileHash -LiteralPath $unwrapped.FullName).Hash -and
        $info.BaseDigest -ceq (Get-FileHash -LiteralPath $plain.FullName).Hash) 'exact base retention'
    Assert-Warm ((Get-Starter $old).VariableCompression -eq 'None' -and
        (Get-Starter $backByFile).VariableCompression -eq 'Deflate' -and
        (Get-Starter $backByManifest).VariableCompression -eq 'Deflate' -and
        (Get-Starter $oldLayer).DecoratorTemplate -notlike '*-Shared-Prewarm' -and
        (Get-Starter $upgraded).VariableCompression -eq 'Deflate' -and
        (Get-Starter $upgraded).Prewarm) 'preserve old sessions and encode upgraded bases'

    Assert-Warm ($plain.Length -lt 256KB -and $warm.Length -lt 320KB -and
        $info.DecoratorTemplate -like '*-Shared-Prewarm' -and
        (Get-Starter $upgraded).DecoratorTemplate -like '*-Shared-Prewarm') 'compact size and compatible layer'

    $global:SavedVariableValue = 'changed'
    foreach ($file in $plain, $warm, $old, $oldLayer, $upgraded, $backByFile, $backByManifest) {
        $null = Test-TaskResult $file $digest
    }

    $received = Invoke-Starter $warm.FullName
    Assert-Warm ($received.Complete -and $received.Output[0] -ceq $digest -and $received.ExitCode -eq 37) 'module path'
    Assert-Warm ($global:SavedVariableValue -ceq 'changed') 'caller unchanged'
    [pscustomobject]@{ Engine = $engine; File = $upgraded; Digest = $digest }
}

Test-VariableBounds
try {
    Start-DesktopPool
    foreach ($task in $tasks) {
        $before = Wait-DesktopReady $task.Engine
        $worker = Test-TaskResult $task.File $task.Digest
        $null = Assert-DesktopHit $before $worker 37 Result
    }
} finally {
    Stop-DesktopPool
}

"PASS isolated variable coding, layer reuse and 1.0.0 conversions $script:checks"
