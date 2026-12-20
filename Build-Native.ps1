#Requires -Version 7.3
# Build the common application code once and link the four Windows manifests.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$src = "$PSScriptRoot\src"
$stage = "$PSScriptRoot\lab\build"
$project = "$src\Pushpin.Launcher.csproj"
$programs = [Environment]::GetFolderPath('ProgramFilesX86')
$rc = Get-ChildItem -Path "$programs\Windows Kits\10\bin\*\x64\rc.exe" -File | Sort-Object {
    [version]$_.Directory.Parent.Name
} -Descending | Select-Object -First 1
if (!$rc) {
    throw 'Windows SDK resource compiler missing.'
}

$cache = if ($env:NUGET_PACKAGES) {
    $env:NUGET_PACKAGES
} else {
    "$env:USERPROFILE\.nuget\packages"
}

$env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
$env:DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = '0'
$env:DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE = 'true'
$env:TEMP = $env:TMP = "$PSScriptRoot\lab"
$env:DOTNET_CLI_HOME = "$PSScriptRoot\lab\dotnet"
$env:NUGET_PACKAGES = $cache
$env:DOTNET_NOLOGO = '1'
$artifacts = "$PSScriptRoot\lab\sdk"
& dotnet restore $project --source $cache --artifacts-path $artifacts -r win-x64 --nologo
if ($LASTEXITCODE) {
    throw 'Offline Native AOT restore failed. Populate the SDK package cache first.'
}

$slot = [byte[]]::new(262144)
[Text.Encoding]::ASCII.GetBytes('PwshPushpin.TaskResource/3').CopyTo($slot, 0)
[IO.File]::WriteAllBytes("$stage\TaskResource.bin", $slot)

foreach ($kind in 'Detached', 'Legacy') {
    foreach ($level in 'User', 'Admin') {
        $id = "$kind-$level"
        $manifest = [xml][IO.File]::ReadAllText("$src\Pushpin.Launcher.manifest")
        $subsystem = 'CONSOLE'
        if ($kind -eq 'Legacy') {
            $subsystem = 'WINDOWS'
            $node = $manifest.GetElementsByTagName('application', 'urn:schemas-microsoft-com:asm.v3')[0]
            $null = $node.ParentNode.RemoveChild($node)
        }

        if ($level -eq 'Admin') {
            $manifest.GetElementsByTagName('requestedExecutionLevel', 'urn:schemas-microsoft-com:asm.v3')[0].SetAttribute('level', 'requireAdministrator')
        }

        $manifest.Save("$stage\$id.manifest")
        [IO.File]::WriteAllLines("$stage\$id.rc", @("1 24 `"$id.manifest`"", '301 RCDATA "TaskResource.bin"'), [Text.Encoding]::ASCII)
        Push-Location -LiteralPath $stage
        try {
            & $rc.FullName /nologo "/fo$id.res" "$id.rc"
            if ($LASTEXITCODE) {
                throw "Resource build failed for $id."
            }
        } finally {
            Pop-Location
        }

        & dotnet publish $project --no-restore --artifacts-path $artifacts --nologo -r win-x64 -c Release "-p:Variant=$id" "-p:NativeBinary=$stage\$id.exe" "-p:LinkerSubsystem=$subsystem"
        if ($LASTEXITCODE -or ![IO.File]::Exists("$stage\$id.exe")) {
            throw "Cannot build native launcher $id."
        }
    }
}
