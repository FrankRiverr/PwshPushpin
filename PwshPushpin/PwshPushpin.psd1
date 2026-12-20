@{
    RootModule = 'PwshPushpin.psm1'
    ModuleVersion = '1.0.0'
    GUID = '2302cb3d-355d-4e4f-b188-1358d5f8d851'
    Author = 'PwshPushpin'
    Description = 'Build and inspect fixed, self-contained Windows PowerShell tasks.'
    PowerShellVersion = '7.3'
    CompatiblePSEditions = @('Core')
    RequiredAssemblies = @('Private\Launcher\Pushpin.Runtime.dll')

    FunctionsToExport = @('New-Starter', 'Get-Starter', 'Set-Starter')
    AliasesToExport = @('Invoke-Starter')
    CmdletsToExport = @()
    VariablesToExport = @()
    PrivateData = @{
        PSData = @{
            ProjectUri = 'https://github.com/FrankRiverr/PwshPushpin'
            LicenseUri = 'https://www.mozilla.org/MPL/2.0/'
        }
    }
}
