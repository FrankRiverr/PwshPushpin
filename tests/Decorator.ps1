param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\WarmCommon.ps1"

function Test-InvalidLayer {
    param([byte[]]$File, [string]$Reason)

    $rejected = $false
    try {
        $null = [PwshPushpin.Runtime.Package]::Parse($File)
    } catch {
        $rejected = $true
    }

    Assert-Warm $rejected "reject $Reason"
}

function Test-Envelope {
    param([string]$Path, [string]$BasePath)

    $file = [IO.File]::ReadAllBytes($Path)
    $footer = $file.Length - 16
    $baseSize = [BitConverter]::ToInt32($file, $footer)
    $settings = [BitConverter]::ToInt32($file, $footer + 4)
    $start = $footer - $settings - $baseSize
    Assert-Warm ($baseSize -eq (Get-Item -LiteralPath $BasePath).Length -and
        $start -gt 512 -and $start -lt 16MB -and $settings -gt 32 -and
        [Text.Encoding]::ASCII.GetString($file, $footer + 8, 8) -ceq 'PPNDCR01') 'bounded layer framing'

    $info = Get-Starter $Path
    $parsed = [PwshPushpin.Runtime.Package]::Parse($file)
    Assert-Warm ($parsed.TaskId -ceq $info.TaskId -and $parsed.BaseDigest -ceq $info.BaseDigest -and
        [PwshPushpin.Runtime.Package]::Digest($file) -ceq (Get-FileHash $Path).Hash) 'inspection does not change the input buffer'

    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $prefix = [Convert]::ToHexString($sha.ComputeHash($file, 0, $start))
        $actual = [Convert]::ToHexString($sha.ComputeHash($file, $start, $baseSize))
    } finally {
        $sha.Dispose()
    }

    Assert-Warm ($prefix -ceq $info.DecoratorId -and $actual -ceq (Get-FileHash $BasePath).Hash -and
        $actual -ceq $info.BaseDigest) 'outer identity and exact embedded base'

    $locations = [ordered]@{
        'outer image' = 97
        'inner image' = $start + 97
        'checksum' = $footer - $settings
        'group data' = $footer - 1
        'magic' = $footer + 15
    }

    foreach ($case in $locations.Keys) {
        $position = $locations[$case]
        $file[$position] = $file[$position] -bxor 1
        Test-InvalidLayer $file $case
        $file[$position] = $file[$position] -bxor 1
    }

    foreach ($field in $footer, ($footer + 4)) {
        $old = [BitConverter]::ToInt32($file, $field)
        foreach ($size in -1, 0, [int]::MaxValue) {
            [BitConverter]::GetBytes($size).CopyTo($file, $field)
            Test-InvalidLayer $file "size $size"
        }

        [BitConverter]::GetBytes($old).CopyTo($file, $field)
    }

    [Array]::Resize[byte]([ref]$file, $file.Length - 1)
    Test-InvalidLayer $file 'truncated layer'
    Test-InvalidLayer ([byte[]]::new(15)) 'incomplete footer'
}

$env:PUSHPIN_DECORATOR_RECORD = "$Root\witness.txt"
$env:PUSHPIN_DECORATOR_VALUE = '固定-Δ'
$plain = New-Starter {
    [IO.File]::AppendAllText($env:PUSHPIN_DECORATOR_RECORD, "$PID,")
    $env:PUSHPIN_DECORATOR_VALUE
    exit 37
} -Snapshot Light -OutputMode Result -OutputFile .\original.exe
$env:PUSHPIN_DECORATOR_VALUE = 'caller'
$base = Get-Starter $plain
$hash = (Get-FileHash -LiteralPath $plain.FullName).Hash
$ordinaryBytes = [IO.File]::ReadAllBytes($plain.FullName)
$parsed = [PwshPushpin.Runtime.Package]::Parse($ordinaryBytes)
Assert-Warm ($parsed.BaseDigest -ceq $hash -and [PwshPushpin.Runtime.Package]::Digest($ordinaryBytes) -ceq $hash) 'base input is immutable'
Assert-Warm (!$base.Prewarm -and !$base.DecoratorId -and !$base.DecoratorTemplate -and
    $base.BaseDigest -ceq $hash -and $base.RuntimeCatalog -eq 'Current') 'plain package metadata'

$copy = Set-Starter $plain.FullName -Prewarm -OutputFile .\layer.exe
Test-Envelope $copy.FullName $plain.FullName
$first = Get-Starter $copy
Assert-Warm ($first.DecoratorTemplate -like '*-Shared-Prewarm') 'a new task must use a shared runner layer'
$initialSize = $copy.Length
foreach ($group in 'Lab', 'Team_A', ('z' * 48), '1') {
    $null = Set-Starter $copy.FullName -Group $group -InPlace
    $current = Get-Starter $copy
    $copy.Refresh()
    Assert-Warm ($current.Prewarm -and $current.Group -ceq $group.ToLowerInvariant() -and
        $current.RuntimeId -ceq $base.RuntimeId -and $current.TaskId -ceq $base.TaskId -and
        $current.DecoratorId -ceq $first.DecoratorId -and $current.BaseDigest -ceq $hash -and
        [Math]::Abs($copy.Length - $initialSize) -lt 1024) 'group changes never stack layers'
}

$package = [PwshPushpin.Runtime.Package]::Open($copy.FullName)
$nested = $false
try {
    $null = $package.Decorate([byte[]]::new(512), 'nested')
} catch {
    $nested = $_.Exception.Message -like '*ordinary user tasks*'
}

Assert-Warm $nested 'nesting is rejected'
$hidden = Set-Starter $copy.FullName -WindowMode Hidden -OutputFile .\hidden.exe
$updated = Get-Starter $hidden
$editedBase = Set-Starter $hidden.FullName -Prewarm:$false -OutputFile .\edited.exe
$edited = Get-Starter $editedBase
Assert-Warm ($updated.Group -ceq '1' -and $updated.BaseDigest -cne $hash -and
    $edited.WindowMode -ceq 'Hidden' -and !$edited.Prewarm -and $edited.TaskId -ceq $base.TaskId -and
    (Get-FileHash $editedBase.FullName).Hash -ceq $updated.BaseDigest) 'explicit policy edits survive removal'

$restored = Set-Starter $copy.FullName -Prewarm:$false -OutputFile .\restored.exe
Assert-Warm ((Get-FileHash -LiteralPath $restored.FullName).Hash -ceq $hash -and
    (Get-FileHash -LiteralPath $plain.FullName).Hash -ceq $hash -and
    ![IO.File]::Exists($env:PUSHPIN_DECORATOR_RECORD)) 'no execution during editing and exact removal'

$reply = Invoke-WarmProbe $copy.FullName
$receipt = ConvertFrom-WarmXml $reply.Out
Assert-Warm ($reply.Code -eq 37 -and $receipt.Complete -and $receipt.ExitCode -eq 37 -and
    $receipt.TaskId -ceq $base.TaskId -and $receipt.Output[0] -ceq '固定-Δ' -and
    [IO.File]::ReadAllText($env:PUSHPIN_DECORATOR_RECORD) -ceq "$($receipt.ProcessId)," -and
    $env:PUSHPIN_DECORATOR_VALUE -ceq 'caller') 'standalone fallback runs exactly once and preserves the snapshot'
$fromReceipt = Get-Starter $receipt
Assert-Warm ($fromReceipt.BaseDigest -ceq $hash -and $fromReceipt.DecoratorId -ceq $first.DecoratorId) 'receipt resolves the wrapper'
$null = Set-Starter $copy.FullName -InPlace -Prewarm:$false
Assert-Warm ((Get-FileHash $copy.FullName).Hash -ceq $hash -and !(Get-Starter $receipt).Prewarm) 'receipt resolves the recovered original'

"PASS immutable standalone base, removable decorator, policy edits, invalid envelopes and receipt continuity $script:checks"
