function Assert-Guest {
    param([bool]$Condition, [string]$Message)

    if (!$Condition) {
        throw $Message
    }
}

function Confirm-GuestEnvironment {
    param([string]$Name, [bool]$Administrator)

    $system = Get-CimInstance -ClassName Win32_ComputerSystem -Property Name, Manufacturer, Model
    Assert-Guest ($IsWindows -and $Name -eq $system.Name -and $Name -eq $env:COMPUTERNAME -and
        $system.Manufacturer -eq 'Microsoft Corporation' -and $system.Model -eq 'Virtual Machine') 'Use the agreed Hyper-V guest.'
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    $raised = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    Assert-Guest (!$identity.IsSystem -and $identity.User.IsAccountSid() -and $raised -eq $Administrator) 'Unexpected Windows account or elevation.'
    if (!$Administrator) {
        Assert-Guest ([Diagnostics.Process]::GetCurrentProcess().SessionId -gt 0) 'Run the user phase in the guest desktop.'
    }
}

function Get-GuestNativeImageRoot {
    $directory = Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin\'
    $ngen = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\ngen.exe'
    $entries = & $ngen display /nologo
    Assert-Guest (!$LASTEXITCODE) 'Cannot read the x64 .NET Framework native image cache.'

    foreach ($entry in $entries) {
        if ($entry.Trim().StartsWith($directory, [StringComparison]::OrdinalIgnoreCase)) {
            $entry.Trim()
        }
    }
}

function Get-GuestRegistrations {
    $scheduler = New-Object -ComObject Schedule.Service
    $scheduler.Connect()
    foreach ($entry in $scheduler.GetFolder('\').GetTasks(1)) {
        if ($entry.Name -like 'PwshPushpin.Login.*') {
            $entry
        }
    }
}

# A disabled, triggerless task lets both installers test name collisions without running an action.
function New-GuestConflict {
    param([string]$Name)

    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    Assert-Guest ($Name.StartsWith('PwshPushpin.Login.') -and $Name.EndsWith(".$sid")) 'Unexpected test registration name.'
    $marker = "PwshPushpin test fixture $([guid]::NewGuid().ToString('N'))"
    $scheduler = New-Object -ComObject Schedule.Service
    $scheduler.Connect()
    $folder = $scheduler.GetFolder('\')
    $definition = $scheduler.NewTask(0)
    $definition.RegistrationInfo.Source = $marker
    $definition.Principal.UserId = $sid
    $definition.Principal.LogonType = 3
    $definition.Principal.RunLevel = 0
    $definition.Settings.Enabled = $false
    $definition.Settings.AllowDemandStart = $false
    $action = $definition.Actions.Create(0)
    $action.Path = Join-Path $env:SystemRoot 'System32\whoami.exe'
    $created = $folder.RegisterTaskDefinition($Name, $definition, 2, $sid, $null, 3, $null)
    [pscustomobject]@{ Name = $Name; Folder = $folder; Source = $marker; Xml = $created.Xml }
}

function Confirm-GuestConflict {
    param($Conflict, [switch]$Remove)

    $task = $Conflict.Folder.GetTask($Conflict.Name)
    Assert-Guest ($task.Definition.RegistrationInfo.Source -ceq $Conflict.Source -and !$task.Enabled -and
        $task.Definition.Triggers.Count -eq 0 -and $task.Xml -ceq $Conflict.Xml) 'The unrelated task was changed.'
    if ($Remove) {
        $Conflict.Folder.DeleteTask($Conflict.Name, 0)
    }
}

function Test-GuestRegistration {
    param([string]$Controller, [bool]$Expected)

    $entries = @(Get-GuestRegistrations)
    Assert-Guest ($entries.Count -eq [int]$Expected) "Unexpected registration count $($entries.Count)."
    $text = & $Controller registration
    $pattern = if ($Expected) { '^Registered: PwshPushpin\.Login\.' } else { '^Not registered\.' }
    Assert-Guest (!$LASTEXITCODE -and ($text -join '') -match $pattern) "Wrong registration status. $text"
    if (!$Expected) {
        return
    }

    $entry = $entries[0]
    $definition = $entry.Definition
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $file = Join-Path (Split-Path -Parent $Controller) 'Pushpin.Startup.exe'
    Assert-Guest ($entry.Enabled -and $entry.Name.EndsWith(".$sid") -and $definition.Principal.LogonType -eq 3 -and
        $definition.Principal.RunLevel -eq 0 -and $definition.Triggers.Count -eq 1 -and
        $definition.Triggers.Item(1).Type -eq 9 -and $definition.Actions.Count -eq 1 -and
        $definition.Actions.Item(1).Type -eq 0 -and $definition.Actions.Item(1).Path -eq $file -and
        $definition.Actions.Item(1).Arguments -ceq 'login') 'Unexpected task principal, trigger or executable.'
}

function Set-GuestRegistration {
    param([string]$Controller, [bool]$Enable)

    $action = if ($Enable) { 'register' } else { 'unregister' }
    foreach ($n in 1..2) {
        $null = & $Controller $action
        Assert-Guest (!$LASTEXITCODE) "Failed to $action in the guest."
        Test-GuestRegistration $Controller $Enable
    }
}

function Confirm-CleanGuest {
    param([string]$Path)

    Assert-Guest (!(Test-Path -LiteralPath $Path) -and !(Get-Module PwshPushpin) -and
        !(Get-Process -Name Pushpin.Controller -ErrorAction SilentlyContinue) -and
        !(Get-Module -ListAvailable PwshPushpin) -and @(Get-GuestRegistrations).Count -eq 0) 'Use a clean guest with no existing Pushpin module, process or tasks.'
}

function Test-GuestLogon {
    param([string]$Controller, [switch]$AlreadySignedIn)

    $task = @(Get-GuestRegistrations)[0]
    $when = $task.LastRunTime
    if ($AlreadySignedIn) {
        $when = (Get-CimInstance -ClassName Win32_OperatingSystem -Property LastBootUpTime).LastBootUpTime
    } else {
        $null = $task.Run($null)
    }

    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Milliseconds 200
        $status = @(& $Controller status 2>$null | ConvertFrom-Csv)
        $updated = @(Get-GuestRegistrations)[0]
        if ($updated.LastRunTime -gt $when -and $updated.State -eq 3 -and $status.Count -eq 2 -and
            @($status | Where-Object State -ne 'Ready').Count -eq 0) {
            break
        }
    } while ($timer.Elapsed.TotalSeconds -lt 45)

    Assert-Guest ($status.Count -eq 2 -and $updated.State -eq 3 -and $updated.LastTaskResult -eq 0 -and
        $updated.LastRunTime -gt $when -and $status[0].Controller -eq $status[1].Controller -and
        ($status.Engine -join '/') -eq 'pwsh/powershell' -and @($status | Where-Object {
            $_.State -ne 'Ready' -or $_.Group -ne '1' -or $_.Capacity -ne '1'
        }).Count -eq 0) "Task start did not create the default ready pools. Last result $($updated.LastTaskResult)."
    $manager = [Diagnostics.Process]::GetProcessById([int]$status[0].Controller)
    Assert-Guest ($manager.MainModule.FileName -eq $Controller) 'Another installation owns the desktop.'
    $manager
}
