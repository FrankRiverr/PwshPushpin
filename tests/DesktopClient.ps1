param([string]$Root, [string]$Engine, [string]$Kind, [string]$Label)
$ErrorActionPreference = 'Stop'
$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
[Console]::WriteLine('PS Shell>')
try {
    $null = [Reflection.Assembly]::LoadFrom("$Root\DesktopConsoleProbe.dll")
    $task = "$Root\任务 dir\$Engine-$Kind.exe"
    $env:MARK = "client-$PID"
    $env:WT_SESSION = "client-$PID"
    $before = "$([Console]::InputEncoding.CodePage)/$([Console]::OutputEncoding.CodePage)"
    if ($Label.StartsWith('mixed-')) {
        $ctl = "$Root\模块\PwshPushpin\Private\Launcher\Pushpin.Controller.exe"
        $slot = & $ctl status | ConvertFrom-Csv | Where-Object Engine -eq $Engine
    }

    $nativeBefore = [DesktopConsoleProbe]::State()
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $result = $null
    if ($Kind -in 'Command', 'Prompt', 'Current', 'Hidden') {
        & $task
    } elseif ($Kind -eq 'TextPipe') {
        $result = 'hello-through-pipe' | & $task
    } elseif ($Kind -eq 'Invoke') {
        $result = Invoke-Starter $task
    } elseif ($Kind -eq 'Pipe') {
        $result = 'pipeline-data' | & $task
    } else {
        $result = & $task
    }

    $code = $LASTEXITCODE
    $watch.Stop()
    $nativeAfter = [DesktopConsoleProbe]::State()
    $after = "$([Console]::InputEncoding.CodePage)/$([Console]::OutputEncoding.CodePage)"
    $data = [ordered]@{
        Caller = $PID
        Expected = $slot.Worker
        Controller = $slot.Controller
        Code = $code
        Ms = [math]::Round($watch.Elapsed.TotalMilliseconds, 2)
        Marker = $env:MARK
        Native = "$nativeBefore -> $nativeAfter"
        Before = $before
        After = $after
        Worker = $result.ProcessId
        Complete = $result.Complete
        Value = [string]($result.Output -join '/')
        Raw = if ($result -and !$result.Complete) { ([string]$result).Substring(0, [math]::Min(([string]$result).Length, 160)) }
    }
    [IO.File]::WriteAllText("$Root\$Label.json", ($data | ConvertTo-Json -Compress))
} catch {
    [IO.File]::WriteAllText("$Root\$Label.error", $_.Exception.ToString())
} finally {
    [Console]::WriteLine('DESKTOP_DONE')
    [Threading.Thread]::Sleep(200)
}
