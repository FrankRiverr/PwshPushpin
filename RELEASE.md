# Building and releasing PwshPushpin

The Windows x64 installer, setup adapter, module and editor use the version from [the module manifest](PwshPushpin/PwshPushpin.psd1). A servicing release can keep an earlier launcher set with its matching runtime DLL. Use a disposable Windows guest for installation tests.

Run the commands from the root of a clean checkout in x64 `pwsh`. Stop on any nonzero exit code.

## Prepare the build machine

Use Windows x64, PowerShell 7.3 or later, Git, and the .NET 10 SDK. For a full runtime build, also install the Windows SDK, the MSVC x64 tools, Windows PowerShell 5.1, and the 64-bit .NET Framework 4 C# compiler.

The editor build requires both a clean PSReadLine v2.4.5 source tree and the matching installed module. The examples use `..\PSReadLine-2.4.5` for the upstream directory containing `License.txt` and `PSReadLine\`. The build applies the patch to a working copy. If the installed module is outside `$PSHOME\Modules\PSReadLine`, pass its directory to the editor build with `-InstalledModule`.

The build uses the local NuGet cache. Prepare the win-x64 Native AOT packages, `System.Security.Cryptography.ProtectedData` 8.0.0, `PowerShellStandard.Library` 5.1.0, `Microsoft.CSharp` 4.7.0, and their dependencies. On a connected build machine, use the following commands to populate the cache.

```powershell
dotnet restore .\src\Pushpin.Controller.csproj -r win-x64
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

The build produces only Compact task launchers. Native AOT is used for the shared manager. Keep the matching module build for editing saved tasks. The following test uses a temporary profile and checks installation, command discovery, direct execution, reports and removal. It verifies that saved tasks still run after uninstall.

```powershell
pwsh -NoProfile -File .\tests\Run.ps1 -Suite CurrentUser
```

Run the controller policy checks after the build generates the template catalog. These checks use synthetic desktop identities and do not start a controller. The guest tests below cover real Windows access tokens and installed launchers.

```powershell
dotnet build .\tests\ControllerRules.csproj --source $cache --artifacts-path .\lab\sdk\rules -c Release
dotnet .\lab\sdk\rules\bin\ControllerRules\release_win-x64\ControllerRules.dll
```

### Build a matching launcher set

Build the controller, runtime DLL and eight templates together for 1.1.2. The new controller uses a separate desktop protocol. The `-LauncherModule` servicing path rejects older binaries for this version. [LauncherLayout.psd1](src/Build/LauncherLayout.psd1) records prior template identities and the compatible servicing versions. An existing client stays pinned to its own controller until its prewarm layer is refreshed.

```powershell
.\tests\Test-PrewarmImages.ps1
.\tests\Run.ps1 -Suite DecoratorRefresh -ReferenceModule $originalModule -CompactModule $previousModule
```

Use the published 1.0.0 module as `$originalModule` and a published 1.1.0 or 1.1.1 module as `$previousModule`. Review the package hashes before running either build.

Review the [runtime identity](#task-format-and-runtime-identity) before releasing new templates.

## Check the source

Run this check before committing. It reads the working copies of Git-tracked files, checks PowerShell syntax, and flags binary content, local paths, and private key markers. Stage new files first so the check includes them. Review the staged diff separately.

```powershell
pwsh -NoProfile -File .\Test-Release.ps1 -SourceOnly
```

## Build the installer

Build the runtime and editor first. Rebuild the editor whenever `ModuleVersion` changes. The MSI and the current-user installer use the same [reviewed file list](installer/PackageFiles.txt). All standalone and prewarm templates are required. Packaging requires the Windows Installer service and version 5.0.2 of both the WiX CLI and its UI extension.

```powershell
$env:DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = 'false'
dotnet tool install wix --tool-path .\lab\tools --version 5.0.2 --allow-roll-forward
$wix = (Resolve-Path .\lab\tools\wix.exe).Path
& $wix extension add WixToolset.UI.wixext/5.0.2
$ui = (Resolve-Path .\.wix\extensions\WixToolset.UI.wixext\5.0.2\wixext5\WixToolset.UI.wixext.dll).Path
.\installer\Build-Msi.ps1 -Wix $wix -WixUI $ui -BuildOnly
```

`-BuildOnly` performs compilation, ICE validation and read-only table checks on the build host. Run the extraction and behavioral checks in an isolated Windows guest.

The builder stages the module in a fresh directory and records a digest of its sorted paths and file hashes. It validates the MSI with WiX, checks the dialogs and upgrade rules, then, when `-BuildOnly` is omitted, uses `msiexec /a` to verify the embedded files without registering the product. Separate processes check discovery of all four public commands and a sample task with exit code `37`. A passing build writes the MSI and its SHA-256 file to `dist\windows`.

## Test the release

Keep the checksum beside the MSI. Use a machine with Windows console support for the pseudoterminal tests.

```powershell
$msi = '.\dist\windows\PwshPushpin-1.1.2-win-x64.msi'
pwsh -NoProfile -File .\Test-Release.ps1 -Msi $msi
```

The release test checks the package, extracts a fresh administrative image, and runs 16 suites in separate PowerShell processes. Each suite checks its own copy against the module digest before loading it. Compare the final MSI digest with `lab\release-*\passed.json`. Verify publisher identity separately.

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

The standalone task uses format 3 and policy 2. An optional `PwshPushpin.Prewarm/1` envelope stores one complete user EXE and a protected group setting bound to both image hashes. The standalone limit is 64 MiB. The outer layer has an additional 16 MiB budget. Nested layers and administrator bases are invalid.

`StandaloneStarter` owns ordinary execution. `PrewarmDecorator` wraps the same `IStarter` and delegates only after a safe decline. A committed dispatch cannot be retried through the ordinary path. The launcher reads the base as data. It never runs or extracts a second EXE. Ordinary fallback uses the current implementation of the standalone execution contract. Removing the layer recovers the actual base, including the published 1.0.0 runtime where applicable.

[LauncherLayout.psd1](src/Build/LauncherLayout.psd1) defines the Windows platform thresholds, targets and role names. The [catalog generator](src/Build/Write-LauncherCatalog.ps1) supplies the same role definitions to the manager and module. [Runtime.lock.psd1](PwshPushpin/Private/Core/Runtime.lock.psd1) identifies the published 1.0.0 bases. The manager is built first and reads the matching user templates beside it. The module embeds all eight current digests at build time. Editing `Templates.json` cannot authorize a different template.

Each Windows platform has a user base, an administrator base, a shared prewarm layer for current user tasks and a compatibility layer for published user tasks. Only the compatibility layer contains the original resource reader. The editor and manager can read both storage formats. Run `tests\Test-PrewarmImages.ps1` to verify the template set, embedded resources, platform, elevation and identities.

`src/Get-RunnerCatalog.ps1` reads the managed resources of both Compact user templates at build time. It checks each resource against the named build input. A matching shared layer reads these bounded ranges from an authenticated base. The compatibility layer carries its own runners for published 1.0.0, 1.1.0 and 1.1.1 bases. Both Compact paths reuse the plaintext batch script embedded in the direct runner. The compiler input includes the unique byte range of the entire UTF-8 body, checked by the build. When batch mode needs its own file, the runner restores the original UTF-8 preamble and emits that body. The `DesktopRunnerFiles` suite compares both emitted scripts with independent module resources.

The writer can store a Deflate block in `PwshPushpin.Session/3` before applying the usual account protection. This changes only the variable field. The source, launch plan and outer format are unchanged. Only a matching current base can receive the new record. Small or poorly compressible snapshots retain the original `Session/2` representation. Existing published tasks preserve their original session data when the policy or layer changes. New tasks and explicit upgrades always use the current Compact base. The size check covers the expanded session as well as the on-disk container.

Run the `Decorator`, `Batch` and `Trials` suites to check task integrity and edits. Use `LauncherCatalog`, `PrewarmLegacy`, `DesktopRunnerFiles`, `DesktopCompression` and `DesktopStorage` with `-ReferenceModule` pointing to the published module for compatibility coverage. Use a fresh `pwsh` process when switching builds.

## Installation lifecycle

Windows Installer manages the machine-wide files. The source scripts manage one current-user version at a time. Both offer per-user logon registration and default to off. The machine package checks opt-in task ownership before installation, requests registration at commit, preserves existing choices on repair, migrates owned registrations on upgrade and removes them on final uninstall. Stop requests drain active sessions. Keep at least one guest with a normal interactive user available for the prewarm tests.

### Framework precompilation

The all-users MSI runs a synchronous, best-effort [NGen](https://learn.microsoft.com/en-us/dotnet/framework/tools/ngen-exe-native-image-generator) step after the other commit actions. It registers just the verified, versioned `Pushpin.Startup.exe` with the x64 Framework runtime. Its dependencies include the XML and core libraries used by Compact launchers. NGen maintains their shared native images. The MSI never queues a machine-wide update, registers individual framework libraries, or scans user tasks.

Repair retries the same registration. On removal, including replacement during a major upgrade, the MSI unregisters that version's full path. A rolled-back transaction skips both commit actions. The source installer and logon manager never run this step. A failure leaves ordinary JIT execution available. Inspect the verbose MSI log for `PrepareNativeImage` and `RemoveNativeImage` when diagnosing a machine with a slow first launch.

### Guest verification

Use `tests\Stage-Guest.ps1 -Msi $msi -PreviousMsi $previous -ReferenceModule $reference` on the build host. Supply the published 1.0.0 MSI and module. Keep each checksum beside its installer. Pass the 1.1.0 MSI with `-MigrationMsi` to test registration migration.

For the decorator refresh suite, also pass a clean 1.1.0 or 1.1.1 module directory to `Stage-Guest.ps1` with `-CompactModule`. Staging checks the published controller, runtime, catalog and every template against the recorded release. In the guest, add `-CompactModule .\compact` to the `GuestRuntime.ps1` command below. Both generations of saved tasks are exercised with both engines.

The machine suite uses the Windows Installer transaction API to exercise rollback after real file changes. Check the x64 NGen registration after install, repair, rollback and removal. The uninstall audit compares product roots again after restarting. For the servicing comparison, install the published 1.1.0 or 1.1.1 MSI and run `.\tests\GuestConversion.ps1 -ExpectedComputer $name -Phase RecordCompact` on the standard desktop. Upgrade to the 1.1.2 MSI without enabling logon startup. Use a fresh `pwsh -NoProfile` under the same user to run the same command with `-Phase VerifyCompact`. Uninstall the new MSI. Check `lab\servicing\conversion.csv` for paired Light/Result completion times, reserved workers and exit codes. The second phase checks the old client's fallback, refreshes each outer launcher and verifies byte-for-byte base recovery, worker identities and task IDs. Record whether the machine already had native images for shared dependencies.

Reserve a clean x64 Hyper-V guest with PowerShell 7 and Windows PowerShell available. On a new guest, allow first-boot time synchronization to settle before installing prerequisites. Record the guest clock and engine file hashes so that an unexpected change during installation or rollback is visible. Transfer only the staged directory. Compare the verifier script with the host copy and run `.\tests\Test-GuestFixture.ps1 -ManifestSHA256 $hash` before creating any test files there. Use the manifest digest recorded on the build host.

Run the following from the verified directory **inside the guest**. Set `$name` to the reserved computer name, `$msi` and `$previous` to the guest installer paths, and `$reference` to the guest reference directory. Use an elevated guest shell for `GuestMachine` and `GuestElevation`. The remaining phases require a standard interactive desktop. Check the effective script execution policy of each engine before testing.

```powershell
.\tests\GuestDialog.ps1 -ExpectedComputer $name -Msi $msi
.\tests\GuestMachine.ps1 -ExpectedComputer $name -Msi $msi -PreviousMsi $previous -Coexist
.\tests\GuestUser.ps1 -ExpectedComputer $name
.\tests\GuestOwnership.ps1 -ExpectedComputer $name
.\tests\GuestRuntime.ps1 -ExpectedComputer $name -Msi $msi -ReferenceModule $reference
```

The dialog phase checks the actual checkbox and cancels setup with the option selected. It reads the native button state because some guest desktops report all Windows Installer controls as panes. Check the [button state](https://learn.microsoft.com/en-us/windows/win32/controls/bm-getcheck) after each [click](https://learn.microsoft.com/en-us/windows/win32/controls/bm-click). The machine phase tests silent installation, upgrade, downgrade rejection, repair, registration, rejection of a conflicting task before the transaction and removal. Verify the engine directory hashes before and after the conflict and after removal. The read-only logon check runs before [InstallInitialize](https://learn.microsoft.com/en-us/windows/win32/msi/installinitialize-action). The registration action checks ownership again at commit. A [commit action failure](https://learn.microsoft.com/en-us/windows/win32/msi/commit-custom-actions) can still trigger Windows Installer rollback. Include `-MigrationMsi` to check that an earlier registration follows the upgraded binary. Migration covers enabled and manually disabled tasks. The user phase runs the registered action on demand. It also removes a source installation while a saved task is still running. The first attempt deliberately exceeds the 30-second drain limit and must leave the files and registration intact. The second attempt must wait for completion, then remove both. The task must return 37 exactly once per attempt. The ownership phase disables a test registration, enables it through the command line, then checks that a disabled, unrelated task with the same name is left intact. Add `-WithExplorer` to the runtime phase only on a reserved desktop.

On a clean desktop where Windows PowerShell has the `Restricted` execution policy, use `.\tests\GuestRestricted.ps1 -ExpectedComputer $name` to exercise partial startup. Verify that PowerShell 7 can claim its worker, Windows PowerShell declines both launch paths and the policy stays unchanged. Use a test account that can run local scripts under both engines for the full suite.

The runtime suite checks process identity, single and multiple slots, contention, delayed startup, replenishment, interrupted handoffs, multilingual snapshots larger than 1 MiB, interactive consoles and 100 distinct EXEs sharing one standby per engine. Inspect failures before repeating any test that can change guest state.

For a separate tier comparison, pass `-Suites PrewarmLevels` to `GuestRuntime.ps1`. It runs a standard and a prewarm EXE for each engine and snapshot tier. The controller stays ready during both paths. The test checks the captured output, both process IDs and exit codes before recording entry and completion time in `levels.csv`. Exclude round zero. Each tier adds dependencies, so compare paths within a tier.

For an uninstall audit, start with a fresh guest and allow first sign-in setup to finish. Use `tests/GuestUninstall.ps1` with `-ExpectedComputer`, `-Msi` and `-Phase`. Run `UserBefore` on the standard desktop and `MachineBefore` as administrator. Install the MSI, run `UserLive` and `MachineLive`, then remove it with the manager running. Compare `UserAfter` and `MachineAfter` with their baselines. Run `UserSource` on the standard desktop. Restart and run `UserBoot` and `MachineBoot`. Keep the same working tree throughout. Check the live controls and fail on any `DIFF` line. Keep Windows event history and user files intact.

For a real sign-in check, install the machine package with its default settings. In the test user's desktop run `.\tests\GuestSignIn.ps1 -ExpectedComputer $name -Phase Prepare`. Restart the guest, sign back in as that user and run the same script with `-Phase Verify`. While the standard user remains signed in, run `.\tests\GuestElevation.ps1 -ExpectedComputer $name` from the separate guest administrator account. It checks that the existing elevated caller retains its token and cannot operate the standard manager. Uninstall the machine package while the controller is active, then run `-Phase AfterRemoval` as the original user. Use a disposable account and keep the same staged directory across the restart. The final phase executes both saved tasks again. Use a fresh fixture directory when repeating this sequence.

Review `lab\machine-*`, `lab\runtime-*` and `lab\run-*` for logs. The timing suite alternates a standard EXE, a prewarm EXE without a controller and a confirmed handoff. Exclude round zero. Report task entry and process completion separately. Never distribute test working directories.

### Test split-token desktops

Use a disposable guest with UAC enabled. Sign in with one local administrator account. Create an empty local directory for the fixtures. Run `.\tests\GuestScopes.ps1 -ExpectedComputer $name -Root $state -Phase <phase>` in a fresh `pwsh -NoProfile` process for each phase. Both Windows PowerShell and PowerShell 7 must permit local scripts. Use a clean MSI install and no existing Pushpin configuration.

| Phase | Prompt | Check |
| --- | --- | --- |
| Standard | Standard | Create and run the same two EXEs. |
| Elevated | Elevated | Read the standard rows, test isolated cold fallback and both elevated engines. |
| Demand | Elevated | Check opt-in, one execution per call, expiry, reactivation and opt-out. |
| Boundaries | Elevated | Reject unsafe configuration and compare cold and prewarmed interactive terminals in ConPTY. |
| CheckStandard | Standard | Verify that the original workers are intact, then stop them. |
| ElevatedOnly | Elevated | Start only the elevated controller. |
| StandardMiss | Standard | Verify cold fallback and isolation in the other direction. |
| Finish | Elevated | Check the untouched workers and leave the opt-in active. |
| Removed | Standard | After uninstall, verify independent execution on both engines. |

Uninstall the MSI between `Finish` and `Removed`. Check for remaining controllers, standbys, module files, consent markers, login registrations and setup images. The demand phase creates and removes a test configuration below Program Files. Keep the fixtures inside the guest.

### Round-trip a published launcher

Use one disposable desktop account and the same verified fixture directory for all four phases. Each phase needs a fresh `pwsh -NoProfile` process. Run `.\tests\GuestConversion.ps1 -ExpectedComputer $name -Phase <phase>` as that user. Perform the MSI changes separately from a guest administrator account with logon registration off.

1. Install the original 1.0.0 MSI and run `RecordOld`. Keep the reference module from the same release in the staged fixture.
2. Upgrade to this MSI and run `Migrate`. Check exact restoration by SHA-256, explicit runtime replacement, policy restrictions, backups, error paths, Explorer dispatch and paired timings.
3. Uninstall the new version and run `WithoutModule` to test standalone operation and fallback.
4. Reinstall 1.0.0 and run `ReinstallOld` to check its actual inspection and editing support. Uninstall the test package.

Review `lab\conversion\conversion.csv`. Compare only `Timed` rows within each engine. These measure wall time through completion. The fixture also contains local tasks, source and user-specific state. Keep those files inside the test guest.

## Publication checklist

1. Confirm the version, release notes, dependencies and licensing. Include the MPL-2.0 text from `LICENSE` and the [PSReadLine notice](PwshPushpin/Private/ScriptReader/License.txt). Review the WiX UI redistribution requirements.
2. Check for private paths, generated tasks, environment snapshots, personal settings, build caches and test output. Keep documentation, help and diagnostics in English. Preserve Unicode test values for paths, input and display width.
3. Match the release test record to the final MSI. If signing changes a file, regenerate the affected checksums and verify the final artifacts again. Pause publication and investigate any security alert.
4. Follow the [quick start](README.md#create-and-run-a-task) in a clean directory. Complete the [installation and upgrade checks](#test-installation-and-upgrades) and test removal of the current-user build.
5. Prepare a GitHub release draft from the tested source revision. Attach the Windows x64 MSI and its matching SHA-256 file. Keep `lab`, test EXEs, personal snapshots and signing keys private. Document the required PowerShell and editor versions, snapshot tiers and the lasting effects of `-InSession`.
