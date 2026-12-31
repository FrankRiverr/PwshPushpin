param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

function Get-ReferenceDigest {
    param([string]$Name)

    $content = [PwshPushpin.Runtime.Package].Assembly.GetManifestResourceStream($Name)
    if (!$content) {
        throw "Missing independent reference $Name."
    }

    try {
        [Convert]::ToBase64String([Security.Cryptography.SHA256]::HashData($content))
    } finally {
        $content.Dispose()
    }
}

function Confirm-Runner {
    param([IO.FileInfo]$File, [string]$Mode, [string]$Expected)

    $reply = Invoke-WarmProbe $File.FullName
    Assert-Warm ($reply.Code -eq 37 -and !$reply.Error) "runner probe $($File.Name) $($reply.Error)"
    if ($Mode -eq 'Result') {
        $result = ConvertFrom-WarmXml $reply.Out
        Assert-Warm ($result.Complete -and $result.ExitCode -eq 37) 'complete batch receipt'
        $text = [string]$result.Output[0]
    } else {
        $text = $reply.Out.Trim()
    }

    Assert-Warm ($text -ceq $Expected) "runner bytes $($File.Name)"
}

$source = {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [IO.File]::ReadAllBytes([IO.Path]::Combine($PSScriptRoot, $env:RUNNER_SAMPLE))
        [Convert]::ToBase64String($sha.ComputeHash($bytes))
    } finally {
        $sha.Dispose()
    }

    exit 37
}

foreach ($engine in 'pwsh', 'powershell') {
    foreach ($mode in 'Result', 'Command') {
        $batch = $mode -eq 'Result'
        $env:RUNNER_SAMPLE = if ($batch) { 'Execute.ps1' } else { 'Run.ps1' }
        $resource = if ($batch) { 'Execute.ps1' } else { 'Direct.ps1' }
        $id = "$engine-$mode"
        $plain = New-Starter $source -Engine $engine -OutputMode $mode -LoadProfile:(!$batch) -OutputFile ".\$id-plain.exe"
        $expected = Get-ReferenceDigest $resource
        $wrapped = Set-Starter $plain.FullName -Prewarm -OutputFile ".\$id-warm.exe" -WarningAction SilentlyContinue
        New-PublishedTask -Case Runner -Engine $engine -Mode $mode -OutputFile ".\$id-published.exe"
        $compatible = Set-Starter ".\$id-published.exe" -Prewarm -OutputFile ".\$id-compat.exe" -WarningAction SilentlyContinue
        $env:RUNNER_SAMPLE = 'caller'

        foreach ($file in $plain, $wrapped, $compatible) {
            Confirm-Runner $file $mode $expected
        }

        Assert-Warm ($env:RUNNER_SAMPLE -ceq 'caller') 'untouched caller'
    }
}

"PASS batch and direct runner bytes in both engines across three launcher layouts $script:checks"
