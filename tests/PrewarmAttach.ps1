param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\SlotCommon.ps1" $Root
Initialize-SlotProbe

$folder = [IO.Directory]::CreateDirectory("$Root\attach 目录").FullName
$config = Join-Path $folder 'manager.json'
$settings = @{
    pwshPath = $script:coreExe
    terminalGroup = 'interactive'
    groups = @(
        @{ id = 'interactive'; pwsh = 1; environment = 'inherit'; terminal = @{ preset = 'terminal.psd1' } }
    )
}

function Write-AttachFile {
    param([string]$File, [string]$Body)
    [IO.File]::WriteAllText((Join-Path $folder $File), $Body, [Text.UTF8Encoding]::new($true))
}

Write-AttachFile 'manager.json' ($settings | ConvertTo-Json -Depth 8)
Write-AttachFile 'terminal.psd1' @'
@{
    Profile = 'Attach'
    ProfileFiles = @('First.ps1','Second.ps1')
    Preload = 'Prepare.ps1'
    OnStandby = 'Standby.ps1'
    OnAttach = 'Attached.ps1'
}
'@
Write-AttachFile 'Prepare.ps1' '$global:HookOrder = "P"'
Write-AttachFile 'Standby.ps1' @'
$global:HookOrder += 'S'
[Action]{ $global:HookOrder += 'X' }
'@
Write-AttachFile 'First.ps1' @'
$global:HookOrder += '1'
$global:EntryDirectory = $PWD.Path
$global:EntryValue = $env:PUSHPIN_ATTACH_VALUE
'@
Write-AttachFile 'Second.ps1' '$global:HookOrder += "2"'
Write-AttachFile 'Attached.ps1' '$global:HookOrder += "A"'
Write-AttachFile 'Check.ps1' @'
$ok = $global:EntryDirectory -ceq $PSScriptRoot -and $global:EntryValue -ceq $env:PUSHPIN_ATTACH_VALUE
[Console]::WriteLine("ORDER-$PID-$ok-$global:HookOrder-$global:EntryValue")
[Console]::WriteLine('SLOT_RECEIVED')
'@

$env:PUSHPIN_ATTACH_VALUE = 'startup'
try {
    Start-ConfiguredPool $config
    foreach ($step in 'cold', 'warm', 'changed') {
        $before = Wait-SlotCapacity pwsh -Group interactive
        $env:PUSHPIN_ATTACH_VALUE = $step
        $arguments = "terminal --config `"$config`""
        $order = 'PS12AX'
        if ($step -eq 'cold') {
            $arguments += ' --cold'
            $order = 'P12A'
        } elseif ($step -eq 'changed') {
            Write-AttachFile 'Second.ps1' '$global:HookOrder += "3"'
            $order = 'PS13AX'
        }

        $probe = [SlotTerminalProbe]::RunFixture($script:ctl, $arguments, $folder)
        $after = Wait-SlotCapacity pwsh -Group interactive
        $screen = $probe.Output -replace '\e\[[0-9;?]*[a-zA-Z]', ''
        $match = [regex]::Match($screen, "ORDER-(\d+)-True-$order-$step")
        $observed = [regex]::Match($screen, 'ORDER-[a-zA-Z0-9-]+').Value
        Assert-Warm (!$probe.Error -and $probe.NaturalExit -eq 37 -and $match.Success) "hook order, directory and caller environment at $step. Saw $observed"
        $warm = $step -ne 'cold'
        Assert-Warm (([int]$match.Groups[1].Value -eq [int]$before.Worker) -eq $warm -and
            [int]$after.TerminalHits -eq [int]$before.TerminalHits + [int]$warm) "terminal handoff at $step"
    }
} finally {
    Stop-DesktopPool
}

"PASS attach profile, ordered hooks and inherited environment $script:checks"
