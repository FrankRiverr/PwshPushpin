param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\SlotCommon.ps1" $Root
Initialize-SlotProbe

function Write-Fixture {
    param([string]$File, [string]$Text)

    [IO.File]::WriteAllText($File, $Text, [Text.UTF8Encoding]::new($true))
}

$fixture = [IO.Directory]::CreateDirectory("$Root\config files").FullName
$other = [IO.Directory]::CreateDirectory("$Root\alternate 目录").FullName
$config = "$fixture\manager.json"
$preset = "$fixture\terminal.psd1"
$settings = @{
    pwshPath = $script:coreExe
    idleSeconds = 90
    terminalGroup = 'desk'
    groups = @(
        @{ id = '1'; pwsh = 1; environment = 'inherit' }
        @{ id = 'desk'; pwsh = 1; environment = 'windows'; terminal = @{ prepareInput = $true; preset = 'terminal.psd1' } }
    )
}
Write-Fixture $config ($settings | ConvertTo-Json -Depth 8)
Write-Fixture $preset @'
@{
    Modules = @('.\Example.psm1')
    Profile = 'Warm'
    ProfileFiles = @('Profile.ps1')
    Preload = 'Prepare.ps1'
    OnAttach = 'Attach.ps1'
}
'@
Write-Fixture "$fixture\Example.psm1" "function Get-ExampleValue { 'sample' }"
Write-Fixture "$fixture\Profile.ps1" '$global:ExampleProfile = "ready"'
Write-Fixture "$fixture\Prepare.ps1" @'
$env:PATH = "$PSScriptRoot\tools;$env:PATH"
$env:PREPARED_VALUE = 'ready'
'@
Write-Fixture "$fixture\Attach.ps1" '$global:CurrentFolder = $PWD.Path'
$check = @'
$valid = $env:PREPARED_VALUE -eq 'ready' -and $global:CurrentFolder -ceq $PWD.Path -and
    $global:ExampleProfile -eq 'ready' -and (Get-ExampleValue) -eq 'sample' -and !$env:PUSHPIN_CLIENT_ONLY
$checksum = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($env:Path)))
[Console]::WriteLine("CHECK-$PID-$valid-$env:WT_SESSION")
[Console]::WriteLine($PWD.Path)
[Console]::WriteLine($checksum)
[Console]::WriteLine('SLOT_RECEIVED')
'@
Write-Fixture "$other\Check.ps1" $check
Write-Fixture "$PWD\Check.ps1" $check

$env:PUSHPIN_CLIENT_ONLY = 'keep-in-caller'
$stale = "$Root\not-in-windows"
$env:PATH = "$stale;$env:PATH"
$flags = "terminal --config `"$config`" --metrics"
try {
    Start-ConfiguredPool $config
    $task = Wait-SlotCapacity pwsh -Group 1
    Assert-Warm ($task.Purpose -eq 'Task') 'default group is reserved for tasks'
    foreach ($step in 'cold', 'warm', 'other', 'stale', 'updated') {
        $before = Wait-SlotCapacity pwsh -Group desk
        $warm = $step -in 'warm', 'other', 'updated'
        $directory = if ($step -eq 'other') { $other } else { $PWD.Path }
        $env:WT_SESSION = [guid]::NewGuid().ToString('N')
        $path = [SlotTerminalProbe]::Fresh($stale)
        if (!$path.StartsWith("$PSHOME;", [StringComparison]::Ordinal)) {
            $path = "$PSHOME;$path"
        }

        $expected = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes("$fixture\tools;$path")))
        $arguments = $flags
        if ($step -eq 'cold') {
            $arguments += ' --cold'
        } elseif ($step -eq 'other') {
            $arguments += ' --group DESK'
        } elseif ($step -eq 'stale') {
            Write-Fixture "$fixture\Profile.ps1" '$global:ExampleProfile = "ready" # second revision'
        }

        $probe = [SlotTerminalProbe]::RunFixture($script:ctl, $arguments, $directory)
        $after = Wait-SlotCapacity pwsh -Group desk
        $screen = $probe.Output -replace '\e\[[0-9;?]*[a-zA-Z]', ''
        $match = [regex]::Match($screen, "CHECK-(\d+)-True-$env:WT_SESSION")
        Assert-Warm (!$probe.Error -and $probe.NaturalExit -eq 37 -and $match.Success -and $screen.Contains($directory) -and
            $screen.Contains($expected) -and [SlotTerminalProbe]::FreshPath -and [SlotTerminalProbe]::OldEntryRemoved) "$step terminal state, directory, profile, module and Windows PATH"
        Assert-Warm (([int]$match.Groups[1].Value -eq [int]$before.Worker) -eq $warm -and
            [int]$after.TerminalHits -eq [int]$before.TerminalHits + [int]$warm) "$step terminal worker and hit counter"
        Assert-Warm ((Wait-SlotCapacity pwsh -Group 1).Worker -eq $task.Worker) 'terminal cannot take a task reservation'
        [pscustomobject]@{
            Step = $step
            Hit = $warm
            PromptMs = $probe.FirstPromptReceivedMs
            InputMs = $probe.FirstInputAckMs
            ApplyUs = $after.ApplyUs
        } | Export-Csv "$Root\terminal.csv" -NoTypeInformation -Append
    }
} finally {
    Stop-DesktopPool
}

"PASS grouped terminal presets, fresh Windows environment and stale-file fallback $script:checks"
