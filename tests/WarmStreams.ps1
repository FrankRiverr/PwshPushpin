param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopFixture.ps1" $Root

$bytes = [byte[]]::new(1048699)
[Random]::new(9187).NextBytes($bytes)
foreach ($engine in 'pwsh', 'powershell') {
    $io = New-Starter -Prewarm {
        $inputBytes = [Console]::OpenStandardInput()
        $out = [Console]::OpenStandardOutput()
        $err = [Console]::OpenStandardError()
        $prefix = [byte[]]::new(131081)
        [Random]::new(135).NextBytes($prefix)
        $out.Write($prefix, 0, $prefix.Length)
        $err.Write($prefix, 0, $prefix.Length)
        $block = [byte[]]::new(8193)
        while (($read = $inputBytes.Read($block, 0, $block.Length)) -gt 0) {
            $out.Write($block, 0, $read)
            $err.Write($block, 0, $read)
        }

        cmd.exe /d /c 'exit 41'
    } -Engine $engine -OutputFile ".\$engine-io.exe"
    $a = Invoke-WarmProbe $io.FullName $bytes
    Assert-Warm ($a.Code -eq 41 -and $a.Length -eq $bytes.Length + 131081 -and $a.OutHash -ceq $a.ErrHash) "ordinary binary exchange $engine $($a.Code) len=$($a.Length)"
    $slot = New-SharedSlot $engine
    try {
        $b = Invoke-WarmProbe $io.FullName $bytes
        Wait-WarmComplete $slot
        Assert-Warm ($b.Code -eq $a.Code -and $a.OutHash -ceq $b.OutHash -and $a.ErrHash -ceq $b.ErrHash) 'large bidirectional exchange'
        "$engine streamed $($a.Length) bytes on both pipes"
    } finally {
        $slot.Dispose()
    }

    $gate = New-Starter -Prewarm {
        [Console]::Out.WriteLine('first')
        [Console]::Out.Flush()
        $answer = [Console]::In.ReadLine()
        [Console]::Error.WriteLine("ack:$answer")
        'last'
    } -Engine $engine -OutputFile ".\$engine-stream.exe"
    foreach ($prewarm in $false, $true) {
        $slot = if ($prewarm) { New-SharedSlot $engine }
        try {
            $probe = Start-WarmProbe $gate.FullName -KeepInput
            $wait = [Diagnostics.Stopwatch]::StartNew()
            while (!$probe.Output.Length -and !$probe.Process.HasExited -and $wait.ElapsedMilliseconds -lt 6000) {
                [Threading.Thread]::Sleep(10)
            }

            $first = $probe.Output.Length -gt 0 -and !$probe.Process.HasExited
            $probe.Process.StandardInput.WriteLine('go')
            $probe.Process.StandardInput.Close()
            $r = Receive-WarmProbe $probe
            if ($slot) {
                Wait-WarmComplete $slot
            }

            Assert-Warm ($first -and $r.Out.Trim() -match '(?s)first.*last' -and $r.Error.Trim() -eq 'ack:go' -and $r.Code -eq 0) "live input and output $engine $prewarm"
        } finally {
            if ($slot) {
                $slot.Dispose()
            }
        }
    }

    $early = New-Starter -Prewarm { 'done' } -Engine $engine -OutputFile ".\$engine-early.exe"
    $slot = New-SharedSlot $engine
    try {
        $probe = Start-WarmProbe $early.FullName -KeepInput
        $r = Receive-WarmProbe $probe 7000
        Wait-WarmComplete $slot
        Assert-Warm ($r.Code -eq 0 -and $r.Out.Trim() -ceq 'done') 'unread pipe does not block exit'
    } finally {
        $slot.Dispose()
    }
}

"PASS warm streams $script:checks"
