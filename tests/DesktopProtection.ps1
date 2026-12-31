param([Parameter(Mandatory)][string]$Root)
. "$PSScriptRoot\DesktopCommon.ps1" $Root

$env:CALL_FILE = "$Root\count.txt"
$task = New-Starter -Prewarm {
    [IO.File]::AppendAllText($env:CALL_FILE, "$PID,")
    $PID
    exit 37
} -Snapshot Light -OutputMode Result -OutputFile .\fixed.exe

$package = [PwshPushpin.Runtime.Package]::Open($task.FullName)
$type = $package.GetType().Assembly.GetType('PwshPushpin.Runtime.DesktopIdentity')
$identity = $type.GetField('Current', [Reflection.BindingFlags]'NonPublic,Static').GetValue($null)
$wire = $package.GetType().Assembly.GetType('PwshPushpin.Runtime.PrewarmWire')
$version = $wire.GetField('Version', [Reflection.BindingFlags]'NonPublic,Static').GetRawConstantValue()
$name = $type.GetMethod('Key', [Reflection.BindingFlags]'NonPublic,Instance').Invoke($identity, @('pwsh.exe')) + '.groups.1.task'

function Connect-TestChannel {
    $options = [IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly
    $pipe = [IO.Pipes.NamedPipeClientStream]::new('.', $name, [IO.Pipes.PipeDirection]::InOut,
        $options, [Security.Principal.TokenImpersonationLevel]::Identification)
    $pipe.Connect(3000)
    $pipe
}

function Send-AssignmentHeader {
    param($Pipe, [string]$Case)
    $path = [Text.Encoding]::UTF8.GetBytes($task.FullName)
    $header = [byte[]]::new(72)
    $header[0] = $version
    $header[1] = 3
    $header[2] = $header[3] = $header[4] = 4
    $header[5] = $path.Length -band 255
    $header[6] = $path.Length -shr 8
    [Text.Encoding]::ASCII.GetBytes($package.TaskId).CopyTo($header, 8)
    switch ($Case) {
        'Version' { $header[0] = 99 }
        'Reserved' { $header[7] = 1 }
        'Flags' { $header[1] = 227 }
        'Handles' { $header[2] = 0 }
        'UnknownTask' { $header[8] = 88 }
        'Incomplete' { $Pipe.Write($header, 0, 12); return }
        'WrongMode' { $header[1] = 1 }
        'Idle' { return }
    }

    $message = [byte[]]($header + $path)
    $Pipe.Write($message, 0, $message.Length)
}

try {
    Start-DesktopPool pwsh
    $ready = Get-DesktopStatus pwsh
    foreach ($trial in 'Version', 'Reserved', 'Flags', 'Handles', 'UnknownTask', 'Incomplete', 'WrongMode', 'Idle') {
        "Admission trial $trial"
        $channel = Connect-TestChannel
        try {
            Send-AssignmentHeader $channel $trial
            if ($trial -ne 'Incomplete') {
                $buffer = [byte[]]::new(1)
                $read = $channel.ReadAsync($buffer, 0, 1)
                Assert-Warm ($read.Wait(5500) -and ($read.Result -eq 0 -or $buffer[0] -eq 0)) "$trial rejected"
            }
        } finally {
            $channel.Dispose()
        }

        $after = Get-DesktopStatus pwsh
        Assert-Warm ($after.Worker -eq $ready.Worker -and $after.Hits -eq '0' -and $after.Starts -eq '1' -and
            ![IO.File]::Exists($env:CALL_FILE)) "$trial preserved the ready worker"
    }

    foreach ($point in 'Preparing', 'Ready') {
        $channel = Connect-TestChannel
        try {
            Send-AssignmentHeader $channel 'Drop'
            Assert-Warm ($channel.ReadByte() -eq 0x50) 'admission confirms preparation only'
            if ($point -eq 'Ready') {
                Assert-Warm ($channel.ReadByte() -eq 0x52) 'valid assignment reached the commit gate'
            }
        } finally {
            $channel.Dispose()
        }

        $replaced = Wait-DesktopReady pwsh
        Assert-Warm ($replaced.Worker -ne $ready.Worker -and $replaced.Hits -eq '0' -and
            [int]$replaced.Starts -eq (1 + [int]$ready.Starts) -and ![IO.File]::Exists($env:CALL_FILE)) "disconnect at $point retires the staged worker without execution"
        $ready = $replaced
    }

    $r = ConvertFrom-WarmXml (Invoke-WarmProbe $task.FullName).Out
    $null = Assert-DesktopHit $replaced $r.ProcessId 37 'Result'
    Assert-Warm ([IO.File]::ReadAllText($env:CALL_FILE) -ceq "$($r.ProcessId),") 'the next authorized call executes once'
} finally {
    Stop-DesktopPool
}

"PASS desktop admission and pre-commit abandonment $script:checks"
