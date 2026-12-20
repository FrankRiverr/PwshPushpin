param([string]$TaskId, [string]$SessionKey, [string]$Mode, [switch]$Echo)

$global:__pushpinRuntime = @{
    Id         = $TaskId
    SessionKey = $SessionKey
    Root       = $PSScriptRoot
    Code       = 1
    Started    = $false
}

try {
    $null = [Reflection.Assembly]::LoadFrom("$PSScriptRoot\Pushpin.LocalEngine.dll")
    [PwshPushpin.LocalEngine.Engine]::PrepareDirect($global:__pushpinRuntime, $ExecutionContext.SessionState)
    if ([IO.File]::Exists("$PSScriptRoot\Functions.ps1")) {
        . "$PSScriptRoot\Functions.ps1"
    }

    $global:__pushpinRuntime.Started = $true
    $global:LASTEXITCODE = $null
    . "$PSScriptRoot\Task.ps1"
    $global:__pushpinRuntime.Ok = $?
    $global:__pushpinRuntime.Code = if ($global:LASTEXITCODE -is [int]) {
        $global:LASTEXITCODE
    } else {
        0
    }

    if ($global:__pushpinRuntime.Code -eq 0 -and (!$global:__pushpinRuntime.Ok -or
            ($global:__pushpinRuntime.ContainsKey('LastStatementOK') -and !$global:__pushpinRuntime.LastStatementOK))) {
        $global:__pushpinRuntime.Code = 1
    }
} catch {
    [Console]::Error.WriteLine([string]$_)
    $global:__pushpinRuntime.Code = 1
}

if (!$global:__pushpinRuntime.Started) {
    exit 1
}

[PwshPushpin.LocalEngine.Engine]::CompleteDirect($global:__pushpinRuntime)
exit $global:__pushpinRuntime.Code
