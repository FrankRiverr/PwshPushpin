param([Parameter(Mandatory)][string]$Root)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
$script:count = 0

function Confirm-Result([bool]$Valid, [string]$Case) {
    if (!$Valid) {
        throw "Failed $Case."
    }

    $script:count++
}

function Confirm-Rejection([scriptblock]$Action, [string]$Case) {
    $ok = $false
    try {
        $null = & $Action
    } catch {
        $ok = $true
    }

    Confirm-Result $ok $Case
}

function Get-TestHash([string]$File) {
    (Get-FileHash -LiteralPath $File).Hash
}

Confirm-Result (!(Get-Module PwshPushpin, PSReadLine, UserModules)) 'clean start'
$env:Path = "$Root\模拟 tools;$env:Path"
$env:LIB = 'fixed-lib'
$env:INCLUDE = 'fixed-include'
$env:DEMO = 'record'
$env:EMPTY_VALUE = ''
$libPath = $env:Path
$scriptValue = @{Test = @(17, 'sample') }

$work = $PWD.Path
$task = {
    # Matrix, nested expression, env and arguments
    $sequence = 1..5 | ForEach-Object { $_ * 3 }

    [pscustomobject]@{Numbers=$sequence -join ','; Test=$scriptValue.Test[1]; Demo=$env:DEMO; Path=$env:PATH
        Include=$env:INCLUDE; Lib=$env:LIB; Location=$PWD.Path; Data='A "测试" & B'; Args=$args.Count }

    $env:DEMO = 'after'
    $env:LIB = $null
    $env:NEW_VALUE = 'child'
    cmd.exe /d /c 'exit 37'
    'done'
}

$exe = New-Starter $task -OutputFile '.\主程序 app.exe'
$info = Get-Starter $exe
Confirm-Result ((Get-Module PwshPushpin).Path.StartsWith("$Root\模块\PwshPushpin\")) 'autoload'
Confirm-Result (((Get-Module PwshPushpin).ExportedCommands.Keys | Sort-Object) -join ',' -eq 'Get-Starter,Invoke-Starter,New-Starter,Set-Starter') 'public API'
Confirm-Result ($info.PSObject.TypeNames[0] -ceq 'PwshPushpin.Info' -and $info.PushpinPath -ceq $exe.FullName) 'task identity'
Confirm-Result (!(Get-Command Read-ScriptDraft, Get-PushpinPlan, Get-PushpinOutcome, Read-PushpinPackage, Get-SessionEnvironmentSnapshot, Save-CommandBindings -ListImported -ErrorAction Ignore)) 'private helpers'
Confirm-Result ($info.FormatVersion -eq 3 -and $info.TaskStorage -eq 'Resource' -and $info.Engine -eq "$PSHOME\pwsh.exe" -and !$info.LoadProfile -and $info.WindowMode -eq 'Auto') 'engine and defaults'
Confirm-Result (!$info.Environment -and !$info.Script -and !$info.Command) 'summary'
Confirm-Result ((Get-Starter $exe -Command) -ceq $task.ToString()) 'exact script text'
$raw = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($exe.FullName))
Confirm-Result ($raw.Contains($task.ToString()) -and !$raw.Contains('fixed-include')) 'script embedded, state protected'
Confirm-Result ($env:Path -ceq $libPath -and $env:DEMO -eq 'record') 'caller at creation'
$env:Path = "$PSHOME;$env:SystemRoot\System32;$env:WINDIR"
$env:LIB = $env:INCLUDE = $env:DEMO = 'caller'
$scriptValue.Test[1] = 'outer'
$pathNow = $env:Path
$hash = Get-TestHash $exe.FullName
$debug = Set-Starter $exe.FullName -KeepOpen -OutputFile .\debug.exe
$debugInfo = Get-Starter $debug
Confirm-Result ($debugInfo.KeepOpen -and $debugInfo.WindowMode -eq 'NewConsole' -and $info.TaskId -ceq $debugInfo.TaskId) 'new console and unchanged task'
Confirm-Result ((Get-TestHash $exe.FullName) -ceq $hash) 'untouched original'
$debugHash = Get-TestHash $debug.FullName
$null = Set-Starter $debug.FullName -InPlace -WindowMode Hidden -WhatIf
Confirm-Result ($debugHash -ceq (Get-TestHash $debug.FullName)) 'whatif'
Confirm-Rejection { Set-Starter $exe.FullName -WindowMode Hidden -KeepOpen -InPlace } 'policy conflict'
Confirm-Rejection { Set-Starter $exe.FullName -WindowMode Auto -CreateWindow -InPlace } 'conflicting windows'
Confirm-Rejection { Set-Starter $exe.FullName -KeepOpen -OutputFile $exe.FullName } 'overwrite without InPlace'
Confirm-Rejection { Invoke-Starter $exe.FullName -WindowMode Current -StandardInput 'test' } 'interactive redirection conflict'
Push-Location -LiteralPath "$Root\移动后"
try {
    $r = Invoke-Starter $debug.FullName -WindowMode hidden
    $status = $LASTEXITCODE
    if (!$r.Complete) {
        throw "No result $($r.ReportError) $($r.StandardError)"
    }

    Confirm-Result ($status -eq 37 -and $r.ExitCode -eq 37 -and !$r.Succeeded -and $r.LauncherExitCode -eq 37) 'native status'
    Confirm-Result ($r.Output.Count -eq 2 -and $r.Output[1] -ceq 'done') 'output collection'
    $msg = $r.Output[0]
    Confirm-Result ($msg.Numbers -ceq '3,6,9,12,15' -and $msg.Test -ceq 'sample') 'arrays, maps and pipelines'
    Confirm-Result ($msg.Demo -ceq 'record' -and $msg.Path -ceq $libPath -and $msg.Location -ceq $work) 'cwd and environment snapshot'
    Confirm-Result ($msg.Lib -eq 'fixed-lib' -and $msg.Include -eq 'fixed-include') 'toolchain'
    Confirm-Result ($msg.Data -ceq 'A "测试" & B' -and !$msg.Args) 'quoting'
    Confirm-Result (($r.EnvironmentChanges | Where-Object Name -eq DEMO).After -eq 'after' -and
        ($r.EnvironmentChanges | Where-Object Name -eq LIB).Kind -eq 'Removed' -and
        ($r.EnvironmentChanges | Where-Object Name -eq NEW_VALUE).Kind -eq 'Added') 'child delta'
    Confirm-Result ($r.TaskId -ceq $info.TaskId -and (Get-Starter $r -Command) -ceq $task.ToString()) 'identity'
    Confirm-Result ($r.RequestedWindowMode -eq 'Hidden' -and $r.ActualWindowMode -eq 'Hidden' -and $r.DefaultWindowMode -eq 'NewConsole') 'only this run'
    Confirm-Result ((Get-TestHash $debug.FullName) -eq $debugHash -and (Get-Starter $debug).KeepOpen) 'override did not persist'
    Confirm-Result ($env:Path -ceq $pathNow -and $env:DEMO -eq 'caller' -and $PWD.Path -eq "$Root\移动后") 'no parent mutation'
} finally {
    Pop-Location
}

$null = Set-Starter $debug.FullName -WindowMode Hidden -InPlace
$edit = Get-Starter $debug
Confirm-Result ($edit.WindowMode -eq 'Hidden' -and !$edit.KeepOpen -and $edit.TaskId -ceq $info.TaskId) 'in-place policy'
$source = "# 说明`r`n[Console]::In.ReadToEnd()`ncmd.exe /d /c 'exit 55'`nexit 19`n"
$stdin = New-Starter -Reader { $source } -OutputFile .\stdin.exe
Confirm-Result ((Get-Starter $stdin -Command) -ceq $source) 'text reader'
$result = Invoke-Starter $stdin.FullName -StandardInput '测试 input'
Confirm-Result ($result.Output[0] -ceq '测试 input' -and $result.ExitCode -eq 19 -and $LASTEXITCODE -eq 19 -and $result.LastNativeExitCode -eq 55) 'unicode stdin and exit precedence'
$bytes = New-Starter { [Console]::OpenStandardInput().ReadByte(); cmd.exe /d /c 'exit 66'; exit 0 } -OutputFile .\bytes.exe
$result = Invoke-Starter $bytes.FullName -StandardInput ([byte[]]@(255, 0, 124))
Confirm-Result ($result.Output[0] -eq 255 -and $result.Succeeded -and $LASTEXITCODE -eq 0) 'binary input and explicit zero'
$cancel = New-Starter -Reader { return } -OutputFile .\cancel.exe
Confirm-Result ($null -eq $cancel -and !(Test-Path .\cancel.exe)) 'cancel'
Confirm-Rejection { New-Starter -Reader { 'a'; 'b' } -OutputFile .\invalid.exe } 'multiple outputs'
Confirm-Rejection { New-Starter -Reader { 'if (' } -OutputFile .\invalid.exe } 'invalid syntax'
Confirm-Rejection { New-Starter -Reader { '  ' } -OutputFile .\invalid.exe } 'empty'
Confirm-Result (!(Test-Path .\invalid.exe)) 'no generation on failure'
$addon = [IO.Directory]::CreateDirectory("$Root\模块\ExampleReader")
[IO.File]::WriteAllText("$addon\ExampleReader.psm1", "function Read-Example { 'Write-Output 123' }")
$fromName = New-Starter -Reader 'ExampleReader\Read-Example' -OutputFile .\custom.exe
Confirm-Result ((Get-Starter $fromName -Command) -eq 'Write-Output 123') 'reader as module'
$admin = New-Starter { 'not executed' } -RunAsAdministrator -OutputFile .\admin.exe
$copy = Set-Starter $admin.FullName -WindowMode NewWindow -OutputFile .\named.exe
Confirm-Result ((Get-Starter $copy).RunAsAdministrator -and (Get-Starter $copy).TaskId -ceq (Get-Starter $admin).TaskId) 'preserve admin metadata'
$sentinel = New-Starter { [IO.File]::WriteAllText("$PWD\unexpected.txt", 'bad') } -OutputFile .\sentinel.exe
$null = Get-Starter $sentinel -Command
$null = Set-Starter $sentinel.FullName -WindowMode Current -InPlace
Confirm-Result (!(Test-Path .\unexpected.txt)) 'management does not execute'

foreach ($area in 'launcher', 'format', 'marker', 'command', 'data', 'header', 'padding', 'checksum', 'policy') {
    $bytes = [IO.File]::ReadAllBytes($exe.FullName)
    $slot = [PwshPushpin.Runtime.Package]::ResourceOffset($bytes)
    if ($slot -le 0) {
        throw 'Missing task resource.'
    }

    $taskEnd = $slot + 48 + [BitConverter]::ToInt32($bytes, $slot + 40)
    $at = switch ($area) {
        'launcher' {
            500
        }

        'format' {
            $slot + 48
        }

        'marker' {
            $slot
        }

        'command' {
            $slot + 128
        }

        'data' {
            $taskEnd - 30
        }

        'header' {
            $slot + 40
        }

        'padding' {
            $slot + 262143
        }

        'checksum' {
            $taskEnd + 4
        }

        'policy' {
            $taskEnd + 32 + 4
        }
    }

    $bytes[$at] = $bytes[$at] -bxor 1
    [IO.File]::WriteAllBytes("$PWD\corrupt.exe", $bytes)
    Confirm-Rejection { Get-Starter .\corrupt.exe } "tampered $area"
}

Confirm-Rejection { Invoke-Starter .\corrupt.exe } 'invalid file never invoked'
Confirm-Rejection { Set-Starter .\corrupt.exe -InPlace -KeepOpen } 'invalid file never edited'
Confirm-Rejection { New-Starter { 1 } -OutputFile .\corrupt.exe } 'refuse unrelated file'
Confirm-Rejection { Get-Starter "$PSHOME\pwsh.exe" } 'unrelated'
$null = New-Starter { 'replacement' } -OutputFile $exe.FullName
Confirm-Result ((Get-Starter $r -Command) -ceq $task.ToString()) 'sibling retains independent identity'
$null = New-Starter { 'replacement' } -OutputFile $debug.FullName
Confirm-Rejection { Get-Starter $r -Command } 'stale result'
Confirm-Result (!(Get-Module UserModules, PSReadLine) -and !('PwshPushpin.ScriptReader.DraftInput' -as [type])) 'noninteractive without reader'
Confirm-Result (!(Get-ChildItem -LiteralPath $env:TEMP -Filter 'PwshPushpin-*')) 'cleanup'
"Batch passed with $count checks on $($PSVersionTable.PSVersion)."
exit 0
