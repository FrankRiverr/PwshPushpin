# Building and releasing PwshPushpin

This repository publishes stable releases of PwshPushpin for Windows x64. The editor and MSI use the same `ModuleVersion` as the [module manifest](PwshPushpin/PwshPushpin.psd1). The examples use `1.0.0`.

Run the commands from the root of a clean checkout in x64 `pwsh`. Stop on any nonzero exit code.

## Prepare the build machine

Use Windows x64, PowerShell 7.3 or later, Git, and the .NET 10 SDK. For a full runtime build, also install the Windows SDK, the MSVC x64 tools, Windows PowerShell 5.1, and the 64-bit .NET Framework 4 C# compiler.

The editor build requires both a clean PSReadLine v2.4.5 source tree and the matching installed module. The examples use `..\PSReadLine-2.4.5` for the upstream directory containing `License.txt` and `PSReadLine\`. The build applies the patch to a working copy. If the installed module is outside `$PSHOME\Modules\PSReadLine`, pass its directory to the editor build with `-InstalledModule`.

The build uses the local NuGet cache. Prepare the win-x64 Native AOT packages, `System.Security.Cryptography.ProtectedData` 8.0.0, `PowerShellStandard.Library` 5.1.0, `Microsoft.CSharp` 4.7.0, and their dependencies. On a connected build machine, use the following commands to populate the cache.

```powershell
dotnet restore .\src\Pushpin.Launcher.csproj -r win-x64
dotnet restore .\src\ScriptReader\Pushpin.ScriptReader.csproj
```

## Build the runtime locally

```powershell
$cache = $env:NUGET_PACKAGES
if (!$cache) {
    $cache = "$HOME\.nuget\packages"
}

pwsh -NoProfile -File .\src\ScriptReader\Build.ps1 -Upstream ..\PSReadLine-2.4.5 -Packages $cache
pwsh -NoProfile -File .\Build.ps1
```

For a local installation, follow the [current-user setup](README.md#build-from-source-for-the-current-user). The following test uses a temporary profile and checks installation, command discovery, direct execution, reports and removal. It verifies that saved tasks still run after uninstall.

```powershell
pwsh -NoProfile -File .\tests\Run.ps1 -Suite CurrentUser
```

Native AOT builds can produce different bytes. Review the [runtime identity](#task-format-and-runtime-identity) before releasing new templates.

## Check the source

Run this check before committing. It reads the working copies of Git-tracked files, checks PowerShell syntax, and flags binary content, local paths, and private key markers. Stage new files first so the check includes them. Review the staged diff separately.

```powershell
pwsh -NoProfile -File .\Test-Release.ps1 -SourceOnly
```

## Build the installer

Build the runtime and editor first. Rebuild the editor whenever `ModuleVersion` changes. The MSI and the current-user installer assemble the same files from [PackageFiles.txt](installer/PackageFiles.txt). Packaging requires the Windows Installer service and version 5.0.2 of both the WiX CLI and its UI extension.

```powershell
$env:DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = 'false'
dotnet tool install wix --tool-path .\lab\tools --version 5.0.2 --allow-roll-forward
$wix = (Resolve-Path .\lab\tools\wix.exe).Path
& $wix extension add WixToolset.UI.wixext/5.0.2
$ui = (Resolve-Path .\.wix\extensions\WixToolset.UI.wixext\5.0.2\wixext5\WixToolset.UI.wixext.dll).Path
.\installer\Build-Msi.ps1 -Wix $wix -WixUI $ui
```

The builder stages the module in a fresh directory and records a digest of its sorted paths and file hashes. It validates the MSI with WiX, checks the dialogs and upgrade rules, then uses `msiexec /a` to verify the embedded files without registering the product. Separate processes check discovery of all four public commands and a sample task with exit code `37`. A passing build writes the MSI and its SHA-256 file to `dist\windows`.

## Test the release

Keep the checksum beside the MSI. Use a machine with Windows console support for the pseudoterminal tests.

```powershell
$msi = '.\dist\windows\PwshPushpin-1.0.0-win-x64.msi'
pwsh -NoProfile -File .\Test-Release.ps1 -Msi $msi
```

The release test checks the package, extracts a fresh administrative image, and runs 15 suites in separate PowerShell processes. Each suite checks its own copy against the module digest before loading it. Compare the final MSI digest with `lab\release-*\passed.json`. Verify publisher identity separately.

### Additional checks

For targeted tests, get the verified module directory from the same MSI. Run the F6 debug-window test on an interactive desktop. Check UAC elevation and manually closing a retained window separately.

```powershell
$image = .\installer\Test-Packages.ps1 -Msi $msi -PassThru
.\tests\Run.ps1 -Suite TrialDebug -ModuleDirectory $image.Directory -ExpectedDigest $image.Digest
```

For optional Python coverage, set `$prefix` to an environment directory. Repeat for each environment. The test changes `PATH` and `CONDA_PREFIX` in an isolated process, compares the interpreter path for direct and saved invocations, and checks that the caller's environment is unchanged.

```powershell
.\tests\Run.ps1 -Suite Bindings -ModuleDirectory $image.Directory -ExpectedDigest $image.Digest -PythonPrefix $prefix
```

### Test installation and upgrades

Use a clean Windows x64 virtual machine for the installation tests.

1. Test cancellation and installation. Reopen PowerShell and check discovery of all four commands. Repeat with a current-user copy earlier on the search path.
2. When a previous release is available, upgrade from it. Verify that setup replaces the old MSI installation, preserves current-user copies and blocks downgrades.
3. Test locked files, rollback, repair, and uninstall. Confirm that saved tasks and user settings survive.

## Task format and runtime identity

Version 1.0.0 uses launch and session payload version 2 and snapshot version 5. The outer container remains version 3. Regenerate tasks from incompatible builds with `New-Starter` before using the updated management commands. A local build can inspect tasks created with its own templates or the pinned templates for this release. The template must match the recorded elevation level.

`PwshPushpin/Private/Core/Runtime.lock.psd1` lists SHA-256 digests for the four native templates, `Pushpin.Runtime.dll`, and `Templates.json`. Update these digests from the verified build before publishing. Keep the `Legacy` templates for Windows versions that need a console launcher. Both Windows launch paths use the same task format.

Run the `Batch` and `Trials` suites to check task integrity, edits, and template identity. Use a fresh `pwsh` process when switching builds.

## Installation lifecycle

Windows Installer manages the machine-wide files. The source scripts manage one current-user version at a time. Neither installation starts a background process or registers a logon task. Test both uninstall paths and confirm that other versions and saved tasks remain intact.

## Publication checklist

1. Confirm the version, release notes, dependencies and licensing. Include the MPL-2.0 text from `LICENSE` and the [PSReadLine notice](PwshPushpin/Private/ScriptReader/License.txt). Review the WiX UI redistribution requirements.
2. Check for private paths, generated tasks, environment snapshots, personal settings, build caches and test output. Keep documentation, help and diagnostics in English. Preserve Unicode test values for paths, input and display width.
3. Match the release test record to the final MSI. If signing changes a file, regenerate the affected checksums and verify the final artifacts again. Pause publication and investigate any security alert.
4. Follow the [quick start](README.md#create-and-run-a-task) in a clean directory. Complete the [installation and upgrade checks](#test-installation-and-upgrades) and test removal of the current-user build.
5. Prepare a GitHub release draft from the tested source revision. Attach the Windows x64 MSI and its matching SHA-256 file. Keep `lab`, test EXEs, personal snapshots and signing keys private. Document the required PowerShell and editor versions, snapshot tiers and the lasting effects of `-InSession`.
