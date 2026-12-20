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

function Get-PushpinVariableData {
    param($Task, [object[]]$Frames, $References, [string]$Snapshot = 'Auto')

    $graph = New-PushpinGraph
    $caller = @{
        Frames = $Frames
        Locals = @(foreach ($frame in $Frames) {
                $frame.GetFrameVariables()
            })
    }

    $options = @{}

    $preferenceNames = 'ErrorActionPreference', 'WarningPreference', 'VerbosePreference', 'DebugPreference', 'InformationPreference',
    'ProgressPreference', 'ConfirmPreference', 'WhatIfPreference', 'PSNativeCommandUseErrorActionPreference',
    'PSNativeCommandArgumentPassing', 'PSModuleAutoLoadingPreference', 'FormatEnumerationLimit', 'ErrorView', 'OFS'

    foreach ($name in $preferenceNames) {
        $pref = Find-PushpinBinding $caller $name '' $null
        if ($pref) {
            $value = $pref.Value
            if ($value -is [Enum]) {
                $value = $value.ToString()
            }

            $options[$name] = ConvertTo-PushpinValue $value $graph
        }
    }

    $defaults = @{}

    $boundDefaults = Find-PushpinBinding $caller 'PSDefaultParameterValues' '' $null
    if ($boundDefaults -and $boundDefaults.Value) {
        foreach ($entry in $boundDefaults.Value.GetEnumerator()) {
            try {
                $defaults[$entry.Key] = ConvertTo-PushpinValue $entry.Value $graph
            } catch {
                Add-PushpinDiagnostic $Task "Unsupported default parameter '$($entry.Key)'."
            }
        }
    }

    $encoding = Find-PushpinBinding $caller 'OutputEncoding' '' $null

    $skip = Get-PushpinReservedNames $preferenceNames
    $records = Get-PushpinVariableRecords $caller $References $Task $graph $skip
    $choice = Select-PushpinSnapshot $Snapshot $Task $References $records
    if ($choice.AllVariables) {
        Add-PushpinGlobalVariables $records $graph $skip
    }

    $payload = @{
        Version         = 5
        SnapshotRequest = $choice.Request
        SnapshotTier    = $choice.Tier
        Records         = @($records.Values)
        Nodes           = $graph.Nodes.ToArray()

        Options         = $options
        Defaults        = $defaults
        Drives          = Get-PushpinFileSystemDrives
        Applications    = $References[0].Applications
        LoadedModules   = $References[0].LoadedModules
        Imports         = $References[0].Imports
        Assemblies      = $choice.Files

        Encoding        = $encoding.Value.CodePage
        InputCodePage   = [Console]::InputEncoding.CodePage
        OutputCodePage  = [Console]::OutputEncoding.CodePage
        Culture         = [Globalization.CultureInfo]::CurrentCulture.Name
        UICulture       = [Globalization.CultureInfo]::CurrentUICulture.Name
    }

    $Task.Compact = (!$Task.LoadProfile -and !$Task.Modules.Count -and !$Task.Aliases.Count -and !$choice.Files.Count -and
        !$payload.Applications.psbase.Count -and !($records.Values.Scope -contains 'local'))
    [Management.Automation.PSSerializer]::Serialize($payload, 16)
}
