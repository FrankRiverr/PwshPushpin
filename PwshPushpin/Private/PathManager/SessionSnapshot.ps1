function Get-PushpinReservedNames {
    param([string[]]$Preferences)

    $automatic = @(
        '_ PSItem args input this null true false Host HOME PID PSHOME PWD ExecutionContext'
        'PSCommandPath PSScriptRoot MyInvocation PSBoundParameters PSCmdlet PSVersionTable'
        'PSEdition PSStyle PSUICulture PSCulture IsWindows IsLinux IsMacOS IsCoreCLR'
        'PSDefaultParameterValues OutputEncoding LASTEXITCODE Error StackTrace NestedPromptLevel'
        'PROFILE Matches foreach switch ShellId MaximumHistoryCount PSSenderInfo PSDEBUGContext'
        'Event EventArgs EventSubscriber Sender ConsoleFileName EnabledExperimentalFeatures'
        'PSSessionConfigurationName PSSessionApplicationName PSImplicitRemotingSession'
        'HealthServiceNameService'
    ) -split ' '

    $skip = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    foreach ($key in $automatic + $Preferences) {
        $null = $skip.Add($key)
    }

    , $skip
}

function Get-PushpinFileSystemDrives {
    $drives = @{}

    foreach ($drive in $ExecutionContext.SessionState.Drive.GetAll()) {
        if ($drive.Provider.Name -eq 'FileSystem' -and $drive.Root -ne ($drive.Name + ':\') -and $drive.Name -match '^[\w.-]+$') {
            if ($drive.Credential -and $drive.Credential.UserName) {
                continue
            }

            $drives[$drive.Name] = $drive.Root
        }
    }

    $drives
}

function Get-PushpinSessionSettings {
    param($Caller, $Task, $Graph)

    $options = @{}

    $preferenceNames = 'ErrorActionPreference', 'WarningPreference', 'VerbosePreference', 'DebugPreference', 'InformationPreference',
    'ProgressPreference', 'ConfirmPreference', 'WhatIfPreference', 'PSNativeCommandUseErrorActionPreference',
    'PSNativeCommandArgumentPassing', 'PSModuleAutoLoadingPreference', 'FormatEnumerationLimit', 'ErrorView', 'OFS'

    foreach ($name in $preferenceNames) {
        $pref = Find-PushpinBinding $Caller $name '' $null
        if ($pref) {
            $value = $pref.Value
            if ($value -is [Enum]) {
                $value = $value.ToString()
            }

            $options[$name] = ConvertTo-PushpinValue $value $Graph
        }
    }

    $defaults = @{}

    $boundDefaults = Find-PushpinBinding $Caller 'PSDefaultParameterValues' '' $null
    if ($boundDefaults -and $boundDefaults.Value) {
        foreach ($entry in $boundDefaults.Value.GetEnumerator()) {
            try {
                $defaults[$entry.Key] = ConvertTo-PushpinValue $entry.Value $Graph
            } catch {
                Add-PushpinDiagnostic $Task "Unsupported default parameter '$($entry.Key)'."
            }
        }
    }

    $encoding = Find-PushpinBinding $Caller 'OutputEncoding' '' $null

    @{
        Options  = $options
        Defaults = $defaults
        CodePage = $encoding.Value.CodePage
        Reserved = Get-PushpinReservedNames $preferenceNames
    }
}

function Get-PushpinVariableData {
    param($Task, $Caller, $References, [string]$Snapshot = 'Auto')

    $graph = New-PushpinGraph
    $settings = Get-PushpinSessionSettings $Caller $Task $graph
    $skip = $settings.Reserved
    if ($Snapshot -eq 'Full') {
        $records = Get-PushpinFullRecords $Caller $References[0] $Task $graph $skip
        $choice = Get-PushpinFullSnapshot $Task
    } else {
        $needs = Get-PushpinSnapshotRequirements $References $Task
        $records = Get-PushpinVariableRecords $Caller $needs $Task $graph $skip
        $choice = Select-PushpinSnapshot $Snapshot $Task $needs $records
        if ($choice.AllVariables) {
            Add-PushpinGlobalVariables $records $graph $skip
        }
    }

    $payload = @{
        Version         = 5
        SnapshotRequest = $choice.Request
        SnapshotTier    = $choice.Tier
        Records         = @($records.Values)
        Nodes           = $graph.Nodes.ToArray()

        Options         = $settings.Options
        Defaults        = $settings.Defaults
        Drives          = Get-PushpinFileSystemDrives
        Applications    = $References[0].Applications
        LoadedModules   = $References[0].LoadedModules
        Imports         = $References[0].Imports
        Assemblies      = $choice.Files

        Encoding        = $settings.CodePage
        InputCodePage   = [Console]::InputEncoding.CodePage
        OutputCodePage  = [Console]::OutputEncoding.CodePage
        Culture         = [Globalization.CultureInfo]::CurrentCulture.Name
        UICulture       = [Globalization.CultureInfo]::CurrentUICulture.Name
    }

    if ($Snapshot -eq 'Full') {
        $payload.RemovedCommands = $References[0].RemovedCommands.ToArray()
    }

    $Task.Compact = ($Snapshot -ne 'Full' -and !$Task.LoadProfile -and !$Task.Modules.Count -and !$Task.Aliases.Count -and !$choice.Files.Count -and
        !$payload.Applications.psbase.Count -and !($records.Values.Scope -contains 'local'))
    [Management.Automation.PSSerializer]::Serialize($payload, 16)
}
