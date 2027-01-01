# PwshPushpin

Save a PowerShell command as a Windows EXE. Run it later with the working directory, environment variables, and supported session state that were active when you created it.

**Keep generated EXEs private.** They contain readable commands and can reference local tools and private data. Run them on the same machine under the account that created them.

## Choose a setup

Use 64-bit PowerShell 7.3 or later (`pwsh`) on Windows x64 to manage tasks. The interactive editor also needs ConsoleHost with PSReadLine 2.4.5 loaded. A saved task can [run in Windows PowerShell 5.1](PwshPushpin/GUIDELINES.md#choose-the-powershell-engine).

Every new task uses a Compact x64 launcher and the local [.NET Framework 4.8 runtime](https://learn.microsoft.com/en-us/dotnet/framework/install/on-windows-and-server). The EXE contains its own command, snapshot and runner files. Prewarming is optional. The manager is installed once and shared across eligible tasks.

### Install the MSI for all users

Download the Windows x64 MSI and its matching `.sha256` file from the same [GitHub release](https://github.com/FrankRiverr/PwshPushpin/releases). The MSI is unsigned. Confirm the source before checking the file. To build the installer locally, follow the [release guide](RELEASE.md#build-the-installer).

```powershell
$package = '.\PwshPushpin-1.1.2-win-x64.msi'
$digest = Get-Content -LiteralPath "$package.sha256" -Raw -ErrorAction Stop
$expected = ($digest.Trim() -split '\s+')[0]
if ((Get-FileHash -LiteralPath $package -Algorithm SHA256 -ErrorAction Stop).Hash -ne $expected) {
    throw 'Package checksum mismatch.'
}
```

Double-click the verified MSI, review the destination, and choose **Install**. Setup requires administrator approval and installs to `%ProgramFiles%\PowerShell\Modules\PwshPushpin\1.1.2`. Leave **Start the prewarm manager at logon** unchecked for the default installation or check it for the installing user. When logon startup is selected, setup checks for conflicting tasks before starting the installation transaction.

The MSI also asks .NET Framework to precompile shared startup code. This can add time to setup. Both ordinary and prewarmed tasks can benefit. The manager can stay off. To uninstall, open **Settings > Apps > Installed apps**.

### Build from source for the current user

[Prepare the build machine](RELEASE.md#prepare-the-build-machine) and [build the runtime and editor](RELEASE.md#build-the-runtime-locally). Open `pwsh -NoProfile` at the repository root. Preview the destination before installing.

```powershell
.\installer\Install-CurrentUser.ps1 -WhatIf
.\installer\Install-CurrentUser.ps1
```

Add `-Prewarm` to the install command to register the manager at logon. The script uses `PowerShell\Modules\PwshPushpin\1.1.2` under your Windows Documents folder, even when redirected. It needs no administrator rights, skips machine-wide precompilation and stops if that version already exists. Keep the matching checkout for [current-user removal](PwshPushpin/GUIDELINES.md#uninstall).

### Verify installation

Run `New-Starter -Help` in a fresh `pwsh` session. Both methods leave your profile and `$env:PSModulePath` unchanged. A current-user copy can take precedence over the MSI. [Check which copy loaded](PwshPushpin/GUIDELINES.md#powershell-loads-an-unexpected-copy).

## Create and run a task

Start in a new, empty working directory. Capture a value, then change it in the current shell.

```powershell
$project = 'demo'
New-Starter {
    $env:PUSHPIN_DEMO = $project
    "Hello $project"
} -OutputFile .\hello.exe

$project = 'changed'
```

**Run the EXE directly** to see the command's output or interact with it in a terminal. This path works without the PwshPushpin module installed. The recorded PowerShell engine and external tools must still be available.

```powershell
.\hello.exe         # Hello demo
$LASTEXITCODE       # 0
```

**Use `Invoke-Starter`** when your PowerShell script needs a report. With the default window mode, the command returns a result object after the task finishes.

```powershell
$result = Invoke-Starter .\hello.exe
$result.Output              # Hello demo
$result.ExitCode            # 0
$result.EnvironmentChanges  # Includes PUSHPIN_DEMO
```

These examples execute the task twice. Each run uses its own process and leaves the caller's environment unchanged. For a report from direct PowerShell assignment, create the task with `-OutputMode Result`. See [output modes and interactive commands](PwshPushpin/GUIDELINES.md#output-input-and-exit-codes).

## Write a task interactively

Omit the script block to open the built-in REPL in the same terminal.

```powershell
New-Starter -OutputFile .\trial.exe
```

Type `Get-Date` at `>>>`. Press **F5** to run the draft, **F9** to save it, or **F10** to discard it. Discarding the draft cannot undo its side effects. See the [editor guide](PwshPushpin/GUIDELINES.md#write-a-task-in-the-editor) for more keys.

## Use two Conda environments

Suppose one step needs Python 3.10 and the next needs Python 3.11. In another empty directory, start a PowerShell session with Conda's PowerShell hook loaded and no active environment. Create two local environments with Python and its dependencies. If you need to load Conda in a fresh `pwsh -NoProfile` session, first run `. "$condaRoot\shell\condabin\conda-hook.ps1"` with `$condaRoot` set to your Conda installation directory.

```powershell
conda create --yes --no-default-packages --prefix .\env-a python=3.10
conda create --yes --no-default-packages --prefix .\env-b python=3.11
```

Activate each environment once to capture its interpreter and paths.

```powershell
conda activate (Resolve-Path .\env-a).Path
New-Starter {
    python -c 'import sys, pathlib; n = 6 * 7; pathlib.Path("value.txt").write_text(str(n)); print(sys.version.split()[0], n)'
} -OutputFile .\step-a.exe
conda deactivate

conda activate (Resolve-Path .\env-b).Path
New-Starter {
    python -c 'import sys, pathlib; n = int(pathlib.Path("value.txt").read_text()); print(sys.version.split()[0], n + 1)'
} -OutputFile .\step-b.exe
conda deactivate
```

Run both EXEs from the original shell. Step A writes `42` to `value.txt` in the captured directory. Step B reads that file at run time and adds one.

```powershell
.\step-a.exe        # 3.10.x 42
.\step-b.exe        # 3.11.x 43
```

To time the pair, run it again in the same shell. This replaces `value.txt` and reads the new value.

```powershell
(Measure-Command {
    $first = .\step-a.exe
    $second = .\step-b.exe
}).TotalMilliseconds
```

Keep both environments installed. The EXEs capture the paths and configuration, while the Python interpreters and files remain on disk. Use `Get-Command python` before recording to check which command PowerShell will run. If a wrapper wins, its own configuration remains an external dependency.

## Use the optional manager

```powershell
$manager = Get-Starter -Manager
& $manager start
New-Starter { Get-Date } -OutputFile .\clock.exe -Prewarm
.\clock.exe
& $manager status | ConvertFrom-Csv | Select-Object Scope, Group, Engine, ReadyCount, Hits
& $manager stop
```

The default group shares one standby per engine across compatible tasks in the same Windows sign-in. Each worker runs once. If the manager is missing or busy, the EXE starts PowerShell directly. After the manager commits to a task, the launcher never retries it automatically. Try `Invoke-Starter .\hello.exe -Prewarm` to request a worker without changing the file.

Use `& $manager register` or `& $manager unregister` to change the logon setting for the current user. See [optional prewarming](PwshPushpin/GUIDELINES.md#optional-prewarming) for grouping, terminal presets, fallback and removal.

An ordinary EXE launched from an elevated prompt uses only elevated workers. Start the manager in that prompt, or opt in to [on-demand startup](PwshPushpin/GUIDELINES.md#start-elevated-workers-on-demand) with the MSI installed. The logon task stays at standard privilege. Use `& $manager status --scope current` to see only the current scope.

### Refresh a prewarm EXE

After upgrading from 1.1.0 or 1.1.1, existing EXEs still run independently. Refresh the outer launcher to use this manager. The standalone EXE, task ID, script, snapshot and group stay intact.

```powershell
Set-Starter .\clock.exe -UpdateDecorator -InPlace -BackupFile .\clock-before.exe
```

### Upgrade an existing 1.0.0 task

Your existing EXEs keep working. Use the original Windows account to edit a task. The following commands create separate copies of a standard user task named `original.exe`.

```powershell
# Preserve the original task ID and every byte of the standalone base.
Set-Starter .\original.exe -Prewarm -OutputFile .\compatible.exe
Set-Starter .\compatible.exe -Prewarm:$false -OutputFile .\recovered.exe
(Get-FileHash .\original.exe).Hash -ceq (Get-FileHash .\recovered.exe).Hash

# Use the Compact base and issue a new task ID.
Set-Starter .\original.exe -UpdateRuntime -OutputFile .\small.exe
Set-Starter .\original.exe -UpdateRuntime -Prewarm -OutputFile .\small-warm.exe
```

`-Prewarm` alone retains the original size plus the compatibility layer. `-UpdateRuntime` rewrites the base with the current build and retains the recorded command and supported snapshot. Keep the matching module build for future edits. See the [compatibility rules](PwshPushpin/GUIDELINES.md#wrap-and-restore-an-existing-exe).

## Four public commands

| Command | Purpose |
| --- | --- |
| `New-Starter` | Create a task from a script block, the editor, or a custom reader. |
| `Get-Starter` | Inspect a task, read its source with `-Command`, or locate the manager with `-Manager`. |
| `Set-Starter` | Change window settings, change the prewarm policy or replace the launcher. |
| `Invoke-Starter` | Run the task and collect output, environment changes, and exit status. |

Back in the directory containing `hello.exe`, inspect the command and copy it with a different window policy without running either task.

```powershell
Get-Starter .\hello.exe -Command
Set-Starter .\hello.exe -WindowMode Hidden -OutputFile .\quiet.exe
```

Each command accepts `-Help` without a task path. Generated EXEs take no task arguments. To change a command or its inputs, edit the source and run `New-Starter` again.

## What the snapshot covers

`-Snapshot Auto` selects the smallest supported tier for the dependencies the analyzer can see. You can request `Light`, `Medium`, `Max` or `Full` explicitly. Creation stops if a known dependency needs a higher tier.

Creation normally inspects the command without running it. A custom reader runs its own code. PwshPushpin checks the effective command for each recorded external name at task entry. A script can then change `PATH` or activate another environment. External programs and files must still be available at run time. Live connections, jobs, and arbitrary module internals cannot be reconstructed reliably.

By default the task runs in a separate PowerShell process. Use `Invoke-Starter -InSession` only when you intend to keep changes in the calling session. See the [user guide](PwshPushpin/GUIDELINES.md) for snapshot limits, input, output, debugging, and exit codes.

## License

PwshPushpin is licensed under the [Mozilla Public License 2.0](LICENSE). The module includes the [PSReadLine 2.4.5 license](PwshPushpin/Private/ScriptReader/License.txt) alongside the editor.
