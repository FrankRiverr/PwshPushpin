#Requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)][ValidateSet('Compact', 'Published')][string]$Family,
    [switch]$SizeCases,
    [switch]$EncodingCases
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\WarmCommon.ps1"
$path = switch ($Family) {
    Compact { "$Root\模块\PwshPushpin" }
    Published { "$Root\reference" }
}

Import-Module "$path\PwshPushpin.psd1" -ErrorAction Stop
$env:PUSHPIN_VALUE = 'frozen'
$env:LIB = 'library'
$env:INCLUDE = 'saved header'
$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$engines = if ($SizeCases) { 'pwsh' } else { 'pwsh', 'powershell' }
$modes = if ($SizeCases) { 'Result' } else { 'Command', 'Result' }

if ($EncodingCases) {
    foreach ($engine in 'pwsh', 'powershell') {
        $env:SIZE_ENCODING_PROBE = "$Root\$Family-$engine-encoding.txt"
        $plain = New-Starter {
            $details = @(
                $PID
                [Console]::InputEncoding.CodePage
                [Console]::OutputEncoding.CodePage
                [Console]::Out.Encoding.CodePage
                [Console]::IsOutputRedirected
                [int][char]'你'
            )
            [IO.File]::WriteAllText($env:SIZE_ENCODING_PROBE, ($details -join '/'))
            '你好 Ω'
            cmd.exe /d /c 'exit 37'
        } -Snapshot Auto -OutputMode Command -Engine $engine -OutputFile "$Root\$Family-$engine-original.exe"
        $null = Set-Starter $plain.FullName -Prewarm -OutputFile "$Root\$Family-$engine-optional.exe"
    }

    return
}

function Measure-VariableText {
    param([string]$Path)

    $xml = [PwshPushpin.Runtime.Package]::Open($Path).Data.Variables
    $raw = [Text.Encoding]::UTF8.GetBytes([string]$xml)
    if (!$raw.Length) {
        return [pscustomobject]@{ Bytes = 0; Deflated = 0 }
    }

    $buffer = [IO.MemoryStream]::new()
    try {
        $writer = [IO.Compression.DeflateStream]::new($buffer, [IO.Compression.CompressionLevel]::Optimal, $true)
        try {
            $writer.Write($raw, 0, $raw.Length)
        } finally {
            $writer.Dispose()
        }

        $buffer.Position = 0
        $reader = [IO.Compression.DeflateStream]::new($buffer, [IO.Compression.CompressionMode]::Decompress, $true)
        try {
            $check = [byte[]]::new($raw.Length)
            $reader.ReadExactly($check, 0, $check.Length)
            Assert-Warm ($reader.ReadByte() -eq -1 -and [Text.Encoding]::UTF8.GetString($check) -ceq $xml) 'synthetic snapshot round trip'
        } finally {
            $reader.Dispose()
        }

        [pscustomobject]@{ Bytes = $raw.Length; Deflated = $buffer.Length }
    } finally {
        $buffer.Dispose()
    }
}

function Write-TaskSet {
    param([string]$Label, [scriptblock]$Body, [string]$Tier, [string]$Engine, [string]$Output)

    $id = "$Family-$Label"
    $plain = New-Starter $Body -Engine $Engine -OutputMode $Output -Snapshot $Tier -OutputFile "$Root\$id-Plain.exe"
    if ($Family -eq 'Published') {
        return
    }

    $meta = Get-Starter $plain.FullName
    $bytes = [IO.File]::ReadAllBytes($plain.FullName)
    $digest = (Get-FileHash -LiteralPath $plain.FullName).Hash

    Assert-Warm ($meta.TaskStorage -ceq 'Container') 'all current tasks use the variable-length trailer'
    $payload = [BitConverter]::ToInt32($bytes, $bytes.Length - 16) + [BitConverter]::ToInt32($bytes, $bytes.Length - 12)

    $warm = Set-Starter $plain.FullName -Prewarm -OutputFile "$Root\$id-Warm.exe"
    $back = Set-Starter $warm.FullName -Prewarm:$false -OutputFile "$Root\$id-Back.exe"
    $wrapped = Get-Starter $warm.FullName
    Assert-Warm ($meta.TaskId -ceq $wrapped.TaskId -and $digest -ceq $wrapped.BaseDigest -and
        (Get-FileHash -LiteralPath $back.FullName).Hash -ceq $digest) "byte-exact round trip $id"

    if (!$SizeCases) {
        return
    }

    $expectedCompression = if ($Label -in 'Medium', 'Large') { 'Deflate' } else { 'None' }
    Assert-Warm ($meta.VariableCompression -eq $expectedCompression -and
        $wrapped.DecoratorTemplate -like '*-Shared-Prewarm') "variable and runner storage for $Label"

    $variable = Measure-VariableText $plain.FullName
    [pscustomobject]@{
        Family = $Family
        Case = $Label
        Tier = $meta.Snapshot
        Engine = $Engine
        Output = $Output
        PayloadBytes = $payload
        VariableBytes = $variable.Bytes
        DeflatedVariableBytes = $variable.Deflated
        Storage = $meta.TaskStorage
        Compression = $meta.VariableCompression
        PlainBytes = $plain.Length
        WrappedBytes = $warm.Length
        LayerBytes = $warm.Length - $plain.Length
        Layer = $wrapped.DecoratorTemplate
        Exact = $true
    } | Export-Csv -LiteralPath "$Root\sizes.csv" -Append -NoTypeInformation
}

foreach ($engine in $engines) {
    foreach ($kind in $modes) {
        Write-TaskSet "$engine-$kind" {
            $entered = [Diagnostics.Stopwatch]::GetTimestamp()
            "$PID/$entered/$env:PUSHPIN_VALUE"
            exit 37
        } Light $engine $kind
    }
}

if ($SizeCases -and $Family -ne 'Published') {
    $global:SizeFixtureText = '压缩测试Ω-Example-' * 8192
    Write-TaskSet 'Small' { 42 } Auto pwsh Result
    Write-TaskSet 'Medium' { $global:SizeFixtureText.Length } Medium pwsh Result
    $global:SizeFixtureText = 'A' * 2097152
    Write-TaskSet 'Large' { $global:SizeFixtureText.Length } Max pwsh Result
}

"Checks generated $Family $script:checks"
