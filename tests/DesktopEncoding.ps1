param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root
. "$PSScriptRoot\SizeCommon.ps1"

$family = 'Compact'
& "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$PSScriptRoot\SizeFixtures.ps1" -Root $Root -Family $family -EncodingCases
Assert-Warm (!$LASTEXITCODE) "create encoding probes $family"
$observations = foreach ($phase in 'Standard', 'Fallback', 'Ready') {
    try {
        if ($phase -eq 'Ready') {
            Start-DesktopPool
        }

        foreach ($engine in 'pwsh', 'powershell') {
            $before = if ($phase -eq 'Ready') { Wait-DesktopReady $engine }
            $variant = if ($phase -eq 'Standard') { 'original' } else { 'optional' }
            $path = "$Root\$family-$engine-$variant.exe"
            $file = "$Root\$family-$engine-encoding.txt"
            [IO.File]::WriteAllText($file, '')
            $reply = Invoke-WarmProbe $path
            $detail = [IO.File]::ReadAllText($file)
            $worker, $inputCode, $outputCode, $writerCode, $redirected, $character = $detail.Split('/')
            $hit = ($before -and $before.Worker -eq $worker)
            $ok = $reply.Out.Trim() -ceq '你好 Ω'
            $valid = $ok -and $reply.Code -eq 37 -and $hit -eq ($phase -eq 'Ready') -and !$reply.Error
            $row = [pscustomobject]@{
                Family = $family; Phase = $phase; Engine = $engine; Worker = $worker
                CapturedCode = [Console]::OutputEncoding.CodePage; InputCode = $inputCode
                OutputCode = $outputCode; WriterCode = $writerCode; Redirected = $redirected
                Character = $character; Bytes = $reply.Length; Hash = $reply.OutHash
                ValidText = $ok; Hit = $hit; Exit = $reply.Code; Valid = $valid
            }

            $row | Export-Csv "$Root\decode.csv" -Append -NoTypeInformation
            if (!$valid) {
                Write-Host "Checks $family $engine $phase status=$($reply.Code), hit=$hit, channels=$detail bytes=$($reply.Length) utf8=$ok error=$($reply.Error)"
            }

            $row
        }
    } finally {
        Stop-DesktopPool
    }
}

$seen = @($observations | Where-Object { $_.PSObject.Properties.Name -contains 'Valid' })
Assert-Warm ($seen.Count -eq 6 -and !$seen.Where({ !$_.Valid })) 'preserved Unicode through standard, fallback and prewarm'
"PASS validated $($seen.Count) direct UTF-8 results"
