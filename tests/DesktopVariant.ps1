param([Parameter(Mandatory)][string]$Root, [int]$Rounds = 10)
. "$PSScriptRoot\DesktopCommon.ps1" $Root
. "$PSScriptRoot\SizeCommon.ps1"

New-SizeFixtures
$cases = @(
    @{ Engine = 'pwsh'; Kind = 'Command' }
    @{ Engine = 'powershell'; Kind = 'Command' }
    @{ Engine = 'pwsh'; Kind = 'Result' }
    @{ Engine = 'powershell'; Kind = 'Result' }
)

function Measure-LaunchVariant {
    param([string]$Family, [string]$Phase, [string]$Compression, $Case)

    $launcher = if ($Phase -eq 'Standard') { 'Plain' } else { 'Warm' }
    $id = "$Family-$($Case.Engine)-$($Case.Kind)-$launcher"
    $path = if ($Compression -eq 'None') { "$Root\$id.exe" } else { "$Root\$id-$Compression.exe" }
    $receipt = Invoke-ComparedLaunch $path $Case.Engine $Case.Kind $Phase
    [pscustomobject]@{
        Round = $round
        Family = $Family
        Engine = $Case.Engine
        Kind = $Case.Kind
        Phase = $Phase
        Storage = $Compression
        Bytes = (Get-Item -LiteralPath $path).Length
        Worker = $receipt.Worker
        Reserved = $receipt.Expected
        Code = $receipt.Code
        EntryMs = $receipt.EntryMs
        EndMs = $receipt.EndMs
    } | Export-Csv -LiteralPath "$Root\comparison.csv" -NoTypeInformation -Append
}

$canCompress = $true
$family = 'Compact'
foreach ($launcher in 'Plain', 'Warm') {
    $name = "$Root\$family-pwsh-Command-$launcher"
    [IO.File]::Copy("$name.exe", "$name-LZX.exe")
    $result = Invoke-FileCompression "$name-LZX.exe" 'LZX'
    if ($result.Status -ne 0) {
        $canCompress = $false
    }

    Assert-Warm ((Get-FileHash "$name.exe").Hash -ceq (Get-FileHash "$name-LZX.exe").Hash) 'filesystem compression changed contents'
}

$orders = @(
    @('Standard', 'Fallback', 'Ready'),
    @('Ready', 'Standard', 'Fallback'),
    @('Fallback', 'Ready', 'Standard'),
    @('Ready', 'Fallback', 'Standard'),
    @('Standard', 'Ready', 'Fallback'),
    @('Fallback', 'Standard', 'Ready')
)

for ($round = 0; $round -le $Rounds; $round++) {
    foreach ($phase in $orders[$round % $orders.Count]) {
        try {
            if ($phase -eq 'Ready') {
                Start-DesktopPool
            }

            foreach ($index in 0..3) {
                $case = $cases[($round + $index) % $cases.Count]
                $storageTest = $canCompress -and $case.Engine -eq 'pwsh' -and $case.Kind -eq 'Command' -and $phase -ne 'Fallback'
                if ($storageTest -and $round % 2) {
                    Measure-LaunchVariant $family $phase LZX $case
                }

                Measure-LaunchVariant $family $phase None $case
                if ($storageTest -and !($round % 2)) {
                    Measure-LaunchVariant $family $phase LZX $case
                }
            }
        } finally {
            if ($phase -eq 'Ready') {
                Stop-DesktopPool
            }
        }
    }
}

"PASS $Rounds timed rounds plus round zero. LZX available $canCompress. Checks $script:checks."
