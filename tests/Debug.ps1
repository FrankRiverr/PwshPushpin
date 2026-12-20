param([Parameter(Mandatory)][string]$Root, [switch]$Terminal, [switch]$Desktop, [string]$AppDirectory, [string]$ProfileDirectory)

$ErrorActionPreference = 'Stop'
if ($env:TEMP -ne "$Root\temp") {
    throw 'Isolated test required.'
}

$env:PSModulePath = "$Root\模块;$PSHOME\Modules"
if ($Terminal) {
    if ([Environment]::GetFolderPath('LocalApplicationData') -ne $AppDirectory) {
        throw 'No Windows Terminal app alias in the caller.'
    }

    $env:LOCALAPPDATA = "$Root\local"
    $env:USERPROFILE = "$Root\user"
}

$proof = "$PWD\after.json"
$parent = "$PWD\received.txt"
$opts = if ($Desktop) {
    @{Engine = 'powershell' }
} else {
    @{}
}

$exe = New-Starter {
    $sessionValue = 164
    $env:PUSHPIN_DEBUG_CHECK = 'retained'

    function Read-TrialValue {
        $sessionValue + 1
    }

    function global:prompt {
        try {
            $ErrorActionPreference = 'Stop'
            $limit = [datetime]::UtcNow.AddSeconds(8)

            while (![IO.File]::Exists("$PWD\received.txt") -and [datetime]::UtcNow -lt $limit) {
                Start-Sleep -Milliseconds 80
            }

            $proofData = [ordered]@{
                Status          =(sti).ExitCode
                Native          =((sti).LastNativeExitCode -eq 29)
                Source          =((sti Command).Contains('sessionValue=164'))
                OriginalCommand =(Get-PushpinInfo Command)
                Variable        =($sessionValue -eq 164)
                Function        =((Read-TrialValue) -eq 165)
                Environment     =((sti Env PUSHPIN_DEBUG_CHECK) -eq 'retained')
                Changes         =(@(sti Changes | Where-Object Name -eq PUSHPIN_DEBUG_CHECK).Count -eq 1)
                Directory       =((sti Location) -eq $PWD.Path)
                Modules         =(@(sti Modules).Count -gt 0)
                Path            =(@(sti Path -At Start).Count -gt 0)
                ParentReturned  =([IO.File]::ReadAllText("$PWD\received.txt") -eq '41')
                SessionReleased =(![IO.Directory]::Exists($global:__pushpinRuntime.Root))
            }

            [IO.File]::WriteAllText("$PWD\after.json", ($proofData | ConvertTo-Json))
        } catch {
            [IO.File]::WriteAllText("$PWD\error.txt", [string]$_)
        } finally {
            # A prompt runs as an internal pipeline. End this isolated test
            # process explicitly, and have the controller verify its real code.
            [Environment]::Exit(7)
        }
    }

    'retained-task-output'
    cmd.exe /d /c 'exit 29'
    exit 41
} @opts -KeepOpen -OutputMode Result -OutputFile '.\retained.exe'
$original = Get-Starter $exe
if (!$original.KeepOpen -or $original.WindowMode -ne 'NewConsole') {
    throw 'Expected a retained console.'
}

$result = if ($Terminal) {
    $local = $env:LOCALAPPDATA
    $userRoot = $env:USERPROFILE
    try {
        $env:USERPROFILE = $ProfileDirectory
        $env:LOCALAPPDATA = $AppDirectory
        if ([Environment]::GetFolderPath('LocalApplicationData') -ne $AppDirectory) {
            throw 'System app alias location mismatch.'
        }

        Invoke-Starter $exe.FullName -WindowMode NewWindow -KeepOpen
    } finally {
        $env:LOCALAPPDATA = $local; $env:USERPROFILE = $userRoot
    }
} else {
    & $exe.FullName
}

$code = $LASTEXITCODE
if (!$result.ProcessId -or $result.ProcessId -eq $PID) {
    throw 'Missing independent debug process.'
}

$child = [Diagnostics.Process]::GetProcessById([int]$result.ProcessId)
try {
    $null = $child.Handle
    [IO.File]::WriteAllText($parent, [string]$code)
    if (!$child.WaitForExit(15000)) {
        throw 'Debug test process did not exit.'
    }

    if ($child.ExitCode -ne 7) {
        throw "Debug test process returned $($child.ExitCode) instead of 7."
    }

    "Verified process $($child.Id) exited with $($child.ExitCode)."
} finally {
    $child.Dispose()
}

"Task complete=$($result.Complete) retained=$($result.WindowRetained) launcher=$code status=$($result.ExitCode) message=$($result.ReportError)"
if (!$result.Complete -or !$result.WindowRetained -or $code -ne 41 -or $result.ExitCode -ne 41 -or $result.LastNativeExitCode -ne 29 -or
    !$result.Interactive -or $result.Output.Count -or $env:PUSHPIN_DEBUG_CHECK) {
    $result | Select-Object Output, Errors, ReportError | Format-List
    throw 'Retained console result failed.'
}

$limit = [datetime]::UtcNow.AddSeconds(12)

while (![IO.File]::Exists($proof) -and ![IO.File]::Exists("$PWD\error.txt") -and [datetime]::UtcNow -lt $limit) {
    Start-Sleep -Milliseconds 100
}

if ([IO.File]::Exists("$PWD\error.txt")) {
    throw [IO.File]::ReadAllText("$PWD\error.txt")
}

if (![IO.File]::Exists($proof)) {
    throw 'No post-task console proof.'
}

$checks = ConvertFrom-Json -AsHashtable -InputObject ([IO.File]::ReadAllText($proof))
if ($checks.OriginalCommand -cne (Get-Starter $exe -Command)) {
    throw 'Command is not the original source.'
}

$checks.OriginalCommand = $true
if ($checks.Values -contains $false -or $checks.Status -ne 41) {
    throw ($checks | ConvertTo-Json -Compress)
}

if ($LASTEXITCODE -ne 41) {
    throw 'Session close changed task status.'
}

"Debug prompt passed $($checks.Count) checks. Parent received 41 before prompt commands and exit 7."
exit 0
