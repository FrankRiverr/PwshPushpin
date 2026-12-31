param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root
. "$PSScriptRoot\SizeCommon.ps1"

Add-Type -Namespace PushpinTests -Name SizeProbe -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
public static extern uint GetCompressedFileSizeW(string fileName, System.IntPtr highPart);
'@

function Get-DiskLength {
    param([string]$Path)

    $amount = [PushpinTests.SizeProbe]::GetCompressedFileSizeW($Path, [IntPtr]::Zero)
    if ($amount -eq [uint32]::MaxValue) {
        throw "Cannot determine file storage for $Path."
    }

    $amount
}

New-SizeFixtures -SizeCases
$published = "$Root\Published-pwsh-Result-Plain.exe"
$base = Get-Starter $published
$wrapped = Set-Starter $published -Prewarm -OutputFile "$Root\Published-pwsh-Result-Warm.exe"
$restored = Set-Starter $wrapped.FullName -Prewarm:$false -OutputFile "$Root\published-back.exe"
$upgraded = Set-Starter $published -UpdateRuntime -OutputFile "$Root\rebuilt.exe"
$repacked = Set-Starter $published -UpdateRuntime -Prewarm -OutputFile "$Root\rebuilt-warm.exe"
$rebuilt = Get-Starter $repacked.FullName
Assert-Warm ($rebuilt.Prewarm -and $rebuilt.RuntimeId -ceq (Get-Starter $upgraded.FullName).RuntimeId -and
    $rebuilt.TaskId -cne $base.TaskId -and (Get-Starter $repacked.FullName -Command) -ceq (Get-Starter $published -Command)) 'combined runtime and decorator edit'
Assert-Warm ((Get-FileHash $published).Hash -ceq (Get-FileHash $restored.FullName).Hash -and
    (Get-Starter $wrapped).TaskId -ceq $base.TaskId -and (Get-Starter $upgraded).TaskId -cne $base.TaskId) 'published edit identity'
foreach ($item in $published, $wrapped.FullName, $upgraded.FullName, $repacked.FullName) {
    $execution = Invoke-ComparedLaunch $item pwsh Result Ordinary
    [pscustomobject]@{
        Name = [IO.Path]::GetFileName($item)
        Size = (Get-Item -LiteralPath $item).Length
        Layer = (Get-Starter $item).DecoratorTemplate
        SameTask = (Get-Starter $item).TaskId -ceq $base.TaskId
        Code = $execution.Code
    } | Export-Csv -LiteralPath "$Root\sizes-legacy.csv" -Append -NoTypeInformation
}

function Test-SnapshotValue {
    param([string]$Path, [string]$Fixture)

    $expected = switch ($Fixture) {
        Small { 42 }
        Medium { '压缩测试Ω-Example-'.Length * 8192 }
        Large { 2097152 }
        default { throw "Unexpected fixture $Fixture." }
    }

    $reply = Invoke-WarmProbe $Path
    if ($reply.Code -ne 0 -or $reply.Error) {
        throw "Snapshot run failed for $Path. $($reply.Error)"
    }

    $r = ConvertFrom-WarmXml $reply.Out
    Assert-Warm ($r.Complete -and [int]$r.Output[0] -eq $expected) "restored $Fixture value"
    $reply.Code
}

function Test-InPlaceEdit {
    param([string]$Path, [string]$Digest)

    try {
        $null = Set-Starter $Path -WindowMode Hidden -InPlace
    } catch {
        Assert-Warm ((Get-FileHash -LiteralPath $Path).Hash -ceq $Digest) "edit refusal preserved original $Path"
        return 'RefusedUnchanged'
    }

    Assert-Warm ((Get-Starter $Path).WindowMode -eq 'Hidden') "changed window policy $Path"
    'Pass'
}

function Measure-FileStorage {
    param([string]$Family, [string]$Fixture, [string]$Mode)

    $id = if ($Fixture -eq 'Result') { "$Family-pwsh-Result" } else { "$Family-$Fixture" }
    $path = "$Root\$id-$Mode.exe"
    $hash = (Get-FileHash -LiteralPath $path).Hash
    foreach ($alg in 'None', 'NTFS', 'XPRESS8K', 'LZX') {
        $copy = "$Root\$id-$Mode-$alg.exe"
        [IO.File]::Copy($path, $copy, $false)
        $before = Get-DiskLength $copy
        $result = if ($alg -eq 'None') {
            [pscustomobject]@{ Status = 0; ToolBytes = $null; Ms = 0 }
        } else {
            Invoke-FileCompression $copy $alg
        }

        $after = Get-DiskLength $copy
        $info = Get-Item -LiteralPath $copy
        $length = $info.Length
        $attributes = [int]$info.Attributes
        $same = (Get-FileHash -LiteralPath $copy).Hash -ceq $hash
        Assert-Warm $same "file compression preserved bytes $copy"
        $streams = @(Get-Item -LiteralPath $copy -Stream '*' -ErrorAction SilentlyContinue)
        $backing = ($streams | Where-Object Stream -eq 'WofCompressedData' | Measure-Object Length -Sum).Sum
        $status = $null
        if ($result.Status -eq 0) {
            $status = if ($Fixture -eq 'Result') {
                (Invoke-ComparedLaunch $copy pwsh Result Ordinary).Code
            } else {
                Test-SnapshotValue $copy $Fixture
            }
        }

        $edit = Test-InPlaceEdit $copy $hash
        if ($alg -eq 'None') {
            Assert-Warm ($edit -eq 'Pass') 'plain file can be edited'
        }

        [pscustomobject]@{
            Family = $Family
            Fixture = $Fixture
            Launcher = $Mode
            Algorithm = $alg
            Length = $length
            Before = $before
            DiskBytes = $after
            ToolBytes = $result.ToolBytes
            Backing = $backing
            Attributes = $attributes
            Return = $result.Status
            TimeMs = $result.Ms
            SameHash = $same
            TaskExit = $status
            Edit = $edit
        } | Export-Csv -LiteralPath "$Root\storage.csv" -Append -NoTypeInformation
    }
}

foreach ($family in 'Compact', 'Published') {
    foreach ($mode in 'Plain', 'Warm') {
        Measure-FileStorage $family Result $mode
        if ($family -ne 'Published') {
            foreach ($entry in 'Small', 'Medium') {
                $null = Test-SnapshotValue "$Root\$family-$entry-$mode.exe" $entry
            }

            Measure-FileStorage $family Large $mode
        }
    }
}

"PASS size, storage, preservation and legacy checks $script:checks"
