#Requires -Version 7.3
$ErrorActionPreference = 'Stop'

function New-SizeFixtures {
    param([switch]$SizeCases)

    $variants = @('Compact')
    if ($SizeCases) {
        $variants += 'Published'
    }

    foreach ($family in $variants) {
        $parameters = @()
        if ($SizeCases) {
            $parameters += '-SizeCases'
        }

        & "$PSHOME\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "$PSScriptRoot\SizeFixtures.ps1" -Root $Root -Family $family @parameters
        Assert-Warm (!$LASTEXITCODE) "record $family"
    }

    $env:PUSHPIN_VALUE = 'caller'
}

function Invoke-ComparedLaunch {
    param(
        [string]$Path,
        [string]$Engine,
        [string]$Kind,
        [string]$Phase
    )

    $slot = if ($Phase -eq 'Ready') { Wait-DesktopReady $Engine }
    $probe = Start-WarmProbe $Path
    $start = $probe.StartTicks
    $reply = Receive-WarmProbe $probe
    Assert-Warm ($reply.Code -eq 37 -and !$reply.Error) "exit $($reply.Code) stderr $($reply.Error) file $Path"
    if ($Kind -eq 'Result') {
        $receipt = ConvertFrom-WarmXml $reply.Out
        Assert-Warm ($receipt.Complete -and $receipt.ExitCode -eq 37) "structured result $Path"
        $answer = [string]$receipt.Output
    } else {
        $answer = $reply.Out.Trim()
    }

    $worker, $entered, $value = $answer.Split('/')
    Assert-Warm ($value -eq 'frozen' -and [long]$entered -gt $start -and $env:PUSHPIN_VALUE -eq 'caller') "saved environment $answer"
    $elapsed = [math]::Round(([long]$entered - $start) * 1000.0 / [Diagnostics.Stopwatch]::Frequency, 3)
    if ($slot) {
        $null = Assert-DesktopHit $slot $worker 37 $Kind
    }

    [pscustomobject]@{
        Code = $reply.Code
        Worker = $worker
        Expected = $slot.Worker
        EntryMs = $elapsed
        EndMs = $reply.Ms
    }
}

function Invoke-FileCompression {
    param([string]$Path, [string]$Algorithm)

    if ($Algorithm -notin 'NTFS', 'XPRESS8K', 'LZX') {
        throw 'Unknown file compression mode.'
    }

    $pathInfo = Get-Item -LiteralPath $Path
    if ($pathInfo.DirectoryName -ne $Root -or $pathInfo.Extension -ne '.exe' -or $pathInfo.LinkType) {
        throw 'Compress only a new isolated task copy.'
    }

    $parameters = @('/C', '/F')
    if ($Algorithm -ne 'NTFS') {
        $parameters += "/EXE:$Algorithm"
    }

    $parameters += $pathInfo.FullName
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $messages = & "$env:SystemRoot\System32\compact.exe" @parameters 2>&1
    $code = $LASTEXITCODE
    $clock.Stop()
    $size = $null
    foreach ($line in $messages) {
        if ("$line" -match 'stored in ([0-9,]+) bytes') {
            $size = [long]$Matches[1].Replace(',', '')
        }
    }

    [pscustomobject]@{
        Status = $code
        ToolBytes = $size
        Ms = [math]::Round($clock.Elapsed.TotalMilliseconds, 2)
    }
}
