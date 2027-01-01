# PwshPushpin for Windows x64

PwshPushpin saves a PowerShell command and its local execution context in one EXE. Run the EXE on the same machine under the Windows account that created it. It can run without the management module, but the recorded PowerShell installation, tools, and other dependencies must still be available.

Use **PowerShell 7.3 or later** (`pwsh`) to create and manage tasks. The optional editor requires ConsoleHost with **PSReadLine 2.4.5**. You can supply a script block or a custom reader without loading the editor. Creating tasks from script blocks needs no compiler or background service once the module is installed.

**Keep task files private.** The EXE contains readable command and function text. The snapshot may also contain sensitive environment or variable values. Distribute the management module separately from your tasks.

## Start with a local task

Open a fresh `pwsh` session. PowerShell loads installed modules on first use.

```powershell
New-Starter -Help
Get-Module PwshPushpin | Select-Object Version, Path
```

Use a working directory where the example files do not already exist. The following task reads a captured variable, sets a process environment variable, and returns a PowerShell object.

```powershell
$project = 'demo'
New-Starter {
    $env:PUSHPIN_DEMO = $project
    [pscustomobject]@{ Project = $project; Directory = $PWD.Path }
} -OutputFile .\demo.exe

$project = 'other'
Get-Starter .\demo.exe
Get-Starter .\demo.exe -Command
```

Run the EXE directly to show its output in the console. With the default `Command` output mode, redirecting the output gives you the formatted command output. The EXE can run without loading PwshPushpin in the caller.

```powershell
.\demo.exe
$LASTEXITCODE
```

Run the same task through `Invoke-Starter` to inspect the returned PowerShell object, exit status, and environment changes. This executes the task a second time.

```powershell
$result = Invoke-Starter .\demo.exe
$result.Output
$result.ExitCode
$result.EnvironmentChanges
Get-Starter $result -Command
```

The `Project` property in `$result.Output` contains `demo`. Its environment changes appear in the report and the calling process keeps its original environment. Generated EXEs have no task argument interface.

`New-Starter` returns a `FileInfo` on success. Its default destination is `.\pushpin.exe`. The parent directory must exist. At an existing destination, creation can replace a recognized Pushpin task. Use `-WhatIf` to preview the destination before opening the editor, running a reader, capturing a snapshot, or writing a file.

## Commands and help

| Public command | What it does |
| --- | --- |
| `New-Starter` | Create a task from a script block, a reader, or an interactive draft. |
| `Get-Starter` | Inspect task metadata without running it. Add `-Command` to read the source, including comments and line breaks. |
| `Set-Starter` | Save new window settings or update the launcher. |
| `Invoke-Starter` | Run a task and return a report by default. A module alias invokes a private script to propagate the exit code. |

The module keeps helper functions and variables private. If an existing command conflicts with a public name, import stops without replacing the existing binding. `Get-PushpinInfo` and its shorthand `sti` are available only in a retained debug shell.

All four commands provide offline help without an EXE or a draft.

```powershell
New-Starter -Help
Get-Starter -Help
Set-Starter -Help
Invoke-Starter -Help
Get-Help New-Starter -Parameter Snapshot
```

`Get-Starter` accepts a path, a `FileInfo`, or a result object, including through the pipeline. When given a result, it verifies that the file still exists and has the same task ID.

## Choose the PowerShell engine

The default engine is the full path of the `pwsh.exe` that creates the task. Use `-Engine powershell` for Windows PowerShell 5.1, `-Engine pwsh` for PowerShell 7, or an absolute path to a local installation of either executable.

```powershell
New-Starter { $PSVersionTable.PSVersion.ToString() } -OutputFile .\core.exe
New-Starter { $PSVersionTable.PSVersion.ToString() } -Engine powershell -OutputFile .\desktop.exe
.\core.exe
(Invoke-Starter .\desktop.exe).Output
```

A patch installed at the recorded path takes effect on the next run. If the engine moves, recreate the task with its new path. The script and modules must support the chosen engine. Profiles are skipped by default. `-LoadProfile` opts into running the target profile, which can change the restored state.

`-RunAsAdministrator` records the elevation requirement in the EXE manifest. To use `Invoke-Starter` or the editor's trial keys with such a task, start from an elevated shell.

## Optional prewarming

The standard EXE has no manager client. Enabling prewarm wraps one complete standalone EXE in a single file. The outer launcher reads the saved task as data and tries the selected group. It can start the engine itself if dispatch is unavailable before commitment. It never extracts or launches the embedded EXE. The Compact layer adds about 65 KiB for a matching base or 150 KiB for an earlier published base, plus the group metadata. The smaller layer reads five embedded resources from the verified base. The batch host reuses the complete execution script already present in the direct runner. The original base retains its size. To change that base, use `-UpdateRuntime` explicitly and save a new file.

```powershell
$manager = Get-Starter -Manager
& $manager start
New-Starter { Get-Date } -Prewarm -OutputFile .\clock.exe
.\clock.exe
& $manager status | ConvertFrom-Csv |
    Select-Object Scope, Group, Purpose, Engine, State, ReadyCount, Hits, Miss
& $manager stop
```

`start` starts the controller for this desktop or reports matching active settings. Each worker verifies its local reservation against the controller and process identity before reporting readiness. A worker serves exactly one task. The controller replaces it in the background. A slot belongs to a group and an engine, so any number of compatible EXEs can share the default workers. The default is one `pwsh` and one `powershell` worker in task group `1`. A stopped controller has no idle workers. `stop` lets assigned work finish. Running tasks and interactive terminals can delay shutdown.

If a pool cannot start, `start` returns exit code 2 and the other pools can still accept work. Check `State` for each engine. For example, the `Restricted` execution policy can prevent Windows PowerShell from running local script files. Pushpin never changes the policy. Use `& $manager start pwsh` for a PowerShell 7 pool alone.

`StageUs` measures preparation of the last committed assignment in microseconds. For a saved task, `BindUs` covers delivery to the waiting process, `DecodeUs` covers reading and decoding the snapshot and `RestoreUs` covers environment and working-directory restoration. The decoder reports the protected data transfer, Windows data protection call and data parsing separately as `ReadUs`, `UnprotectUs` and `ParseUs`. These intervals include pipe scheduling time. `Busy` counts offers rejected when no standby was available. `Miss` summarizes the latest pool issue. A failed handoff also records `FailureStep`, `FailureReason`, `FailureStepUs` and `FailureTotalUs`. The two times cover the failed step and the whole assignment up to the failure. These fields omit exception messages, task data and paths. They describe the last dispatch failure even after later successes.

### Standard and elevated desktops

An ordinary prewarm EXE follows the token of the process that launches it. Start the manager in the desired desktop. Each controller owns its own workers and idle timer. A standard controller cannot run an elevated request. If the matching controller has no ready worker, the EXE runs with the caller's existing rights. Pushpin never requests elevation for a prewarm handoff.

```powershell
$manager = Get-Starter -Manager
& $manager status | ConvertFrom-Csv | Select-Object Scope, Group, Engine, State, Worker, Hits
& $manager status --scope current
```

From an elevated prompt, `status` also queries the linked standard desktop when Windows provides a matching split token. The extra rows are read-only. A standard prompt sees only its own controller. `start`, `stop`, `run` and `terminal` always stay in the caller's scope. Status returns exit code 3 when the requested scope has no visible controller. The new `Scope` field follows the existing CSV columns.

The controller compares the Windows account, desktop session, logon ID, elevation and integrity of each peer. Elevated peers must also match the controller's token privileges. Session zero, AppContainers, low integrity, UIAccess and unsupported tokens use ordinary execution. `-RunAsAdministrator` still requests elevation through the EXE manifest and cannot be combined with `-Prewarm`.

### Start elevated workers on demand

With the MSI installed, run these commands in an already elevated PowerShell window. The option is off by default. Enabling it records consent for this Windows account and this installed controller build. The marker contains a build digest. It contains no command, token or credentials.

```powershell
$manager = Get-Starter -Manager
& $manager on-demand enable
& $manager on-demand status
.\clock.exe
& $manager status --scope current | ConvertFrom-Csv
```

The first eligible request with no matching endpoint starts PowerShell normally and asks the pinned controller to prepare future workers in parallel. Pushpin never queues the first command for replay. Subsequent requests can use a ready slot. `--cold` and `Invoke-Starter -Prewarm:$false` skip activation. An idle elevated controller exits after 600 seconds by default. A positive `idleSeconds` overrides this value. Status polling does not reset the timer.

```powershell
& $manager on-demand disable
& $manager stop
```

Disabling prevents future activation. Stopping drains the current scope without changing consent. An MSI repair, upgrade or uninstall clears the opt-in. The optional logon task continues to run at standard privilege only.

Elevated prewarming requires a protected controller and PowerShell 7 installation under Program Files. The per-user source installation supports standard workers. Elevated task launches still have their ordinary fallback. Run `& $manager config-path` from the elevated desktop to see its separate configuration path. Use a protected local file with `environment` set to `inherit` or omit the setting. Elevated pools reject `--fresh`, user-writable configuration, terminal presets and editor preloading. A plain terminal pool can still attach. Protect every EXE, script and dependency that you choose to run from an administrator session.

### Choose the launcher

| Operation | Effect |
| --- | --- |
| `New-Starter { ... } -OutputFile .\task.exe` | Create a standard EXE. |
| `New-Starter { ... } -Group builds -OutputFile .\task.exe` | Enable prewarm and use the named group. |
| `Set-Starter .\task.exe -Prewarm -OutputFile .\warm.exe` | Save a prewarm copy with the original task ID and base bytes. |
| `Set-Starter .\warm.exe -UpdateDecorator -InPlace` | Refresh only the prewarm client. The base, task ID and group stay intact. |
| `Set-Starter .\warm.exe -Group 2 -InPlace` | Change only the outer group. The task ID stays the same. |
| `Set-Starter .\warm.exe -Prewarm:$false -InPlace` | Remove the layer and recover the standalone EXE. |
| `Invoke-Starter .\task.exe -Prewarm` | Try the manager once and collect a result. |
| `Invoke-Starter .\warm.exe -Prewarm:$false` | Force ordinary startup for one invocation. |
| `& $manager run .\task.exe --group builds` | Try a task group with the EXE's own output policy. |
| `& $manager run .\warm.exe --cold` | Skip the manager for this invocation. |

`Get-Starter .\task.exe` reports the stored `Prewarm` and `Group` fields. The command-line options above belong to the module and manager. Generated EXEs still take no task arguments. Original 1.0.0 EXEs always start normally when called directly. The manager and module also recognize the released 1.0.0 user templates. Rebuilds with different hashes require a matching module for inspection or conversion.

Eligible saved tasks use `Auto` or `Hidden`, a recognized user template, the matching local engine and the same Windows execution scope as the selected manager. Current-console requests, independent windows, retained shells, profile loading, direct object streaming and unsupported handle arrangements retain their normal launch paths. `-InSession` stays in the caller. Administrator templates cannot opt into prewarm. A controller in a standard session cannot grant elevation.

A missing, busy, incompatible or unavailable group falls back to a new process before commitment. The manager sends the saved, still-protected session data to its verified worker over the local assignment pipe. The worker uses the same Windows data protection checks and session decoder as an ordinary process. The script and function files remain available to the normal PowerShell file loader. The worker stages the environment and prepares its console before it receives permission to execute. After the client attempts to send that permission, a lost connection reports uncertain completion. Check the side effects before repeating a command. The launcher never automatically replays a committed operation. Use the worker PID and the change in `Hits` to distinguish a real handoff from fallback.

### Wrap and restore an existing EXE

Run these commands from a current module under the Windows account that created the task. The editor checks the base launcher, saved command, launch settings, environment and session data. It does not run the command, rediscover its dependencies or capture the current shell. The original engine and working directory still need to be available at execution.

```powershell
Get-Starter .\task.exe |
    Select-Object TaskId, RuntimeId, RuntimeCatalog, BaseDigest, DecoratorTemplate, DecoratorCatalog, Group, PrewarmRestriction

# One invocation through a running manager. Leave the old EXE intact.
Invoke-Starter .\task.exe -Prewarm

# Give a copy its own prewarm client for direct launches, including Explorer.
Set-Starter .\task.exe -Prewarm -OutputFile .\warm.exe
Set-Starter .\warm.exe -Prewarm:$false -OutputFile .\standalone.exe

# The original and the recovered EXE have the same SHA-256.
(Get-FileHash .\task.exe).Hash -ceq (Get-FileHash .\standalone.exe).Hash
```

Adding, changing or removing the layer preserves the original task ID, runtime ID and complete base file. This also works for a published 1.0.0 user EXE. A separate reference or backup is optional. The old module can inspect and edit the recovered file. It cannot open the wrapped file. An unrecognized rebuild with the same version number does not qualify.

Changing the window policy preserves the task ID. Removing the layer then returns that edited base. An explicit `-UpdateRuntime` selects the current Compact template. A different base creates a new task ID. The existing group and prewarm settings are retained unless explicitly changed.

Use `-RuntimeFrom .\other.exe` to select a recognized current template of the same elevation. The other task's command, engine, snapshot and prewarm settings are ignored. A manifest path such as `-RuntimeFrom .\current\PwshPushpin.psd1` locates a matching sibling template without loading the other module. The loaded library verifies the bytes against its own catalog.

An existing published base can keep its identity during a policy or group edit. The writer refuses to create a new base from an older template. To run a Full task without the manager, use `-Prewarm:$false`.

To keep a separate backup during an in-place edit, choose an unused path and preview the change first.

```powershell
Set-Starter .\task.exe -InPlace -Prewarm -BackupFile .\before.exe -WhatIf
Set-Starter .\task.exe -InPlace -Prewarm -BackupFile .\before.exe
```

The backup is a verified copy of the original bytes and can contain sensitive information. Reapplying the same settings in place leaves the EXE unchanged.

`BaseDigest` is the SHA-256 of the complete standalone file. `RuntimeId` identifies its template. `RuntimeCatalog` indicates which catalog matched. `DecoratorId` identifies the optional outer template. `DecoratorCatalog` is `Published` for an earlier supported layer. `PrewarmRestriction` describes settings that can prevent a direct handoff. A blank restriction does not guarantee an idle worker. Check the actual process ID and the controller's hit counter. A standard file may still use a worker on an explicit request through `Invoke-Starter` or the manager.

For a 1.1.0 or 1.1.1 prewarm EXE, the original client remains pinned to the earlier controller. Direct execution falls back to normal startup when only the newer controller is running. Use `Set-Starter .\warm.exe -UpdateDecorator -InPlace -BackupFile .\previous.exe` to keep a complete backup and refresh the client. A second refresh of a current layer leaves the file unchanged. Run this operation separately from changes to the group, window policy or base.

### Start at logon

Both installation methods leave registration off on a clean install unless selected. Choose **Start the prewarm manager at logon for the current user** in setup, set `PUSHPIN_PREWARM=1` for a quiet MSI installation, or add `-Prewarm` to `Install-CurrentUser.ps1`. Use the following commands after installation.

```powershell
$manager = Get-Starter -Manager
& $manager register
& $manager registration
& $manager unregister
```

The logon task runs for the registering user in an interactive session at normal privilege. Registration affects future sign-ins. Use `start` or `stop` separately to change the current session. If you disable the task in Windows Task Scheduler, `registration` reports `Disabled`. Upgrades preserve that choice. Run `register` to enable it again. The MSI installs the module for all users. Each user chooses their own logon setting. The matching uninstaller removes its registrations. Use the uninstaller before removing any module directory by hand. Setup leaves your configuration, presets and saved EXEs in place.

### Configure groups

`& $manager config-path` prints the default file under `%LOCALAPPDATA%\PwshPushpin`. Create the directory if necessary. A missing default file uses the built-in task group. This example defines independent task and terminal groups.

```json
{
  "idleSeconds": 0,
  "terminalGroup": "desk",
  "groups": [
    { "id": "1", "pwsh": 1, "powershell": 1 },
    { "id": "builds", "pwsh": 2 },
    { "id": "desk", "pwsh": 1, "terminal": { "prepareInput": true } }
  ]
}
```

IDs are case-insensitive. Use 1–48 ASCII letters, digits, underscores or hyphens, starting with a letter, digit or underscore. Each group has at least one worker. Counts specify the target number of idle workers. The number of active tasks can exceed that target. The controller limits concurrent preparation across groups. Size the configuration for available memory. `idleSeconds` is the inactivity limit for the whole controller, with `0` keeping standard pools available and using the default 600 seconds for elevated pools. Set `pwshPath` to the location of a local `pwsh.exe` if the system installation cannot be discovered.

Validate a configuration before starting. Validation parses group settings and checks paths. Profile and module behavior is checked when workers start. Stop a running controller before changing groups. Wait for active tasks to finish before starting another controller.

```powershell
& $manager validate --config .\prewarm.json
& $manager start --config .\prewarm.json
& $manager terminal --config .\prewarm.json --group desk
```

A custom configuration path applies to that invocation. For automatic logon and ordinary `terminal` calls, use the default file. `serve` keeps the manager in the foreground for diagnostics. An unavailable terminal group takes the ordinary interactive path. `--cold` always opens a fresh interactive process.

### Prepare an interactive terminal

A group with a `terminal` object accepts interactive `pwsh` requests only. The manager runs in the invoking console and forwards the exit code. Each request supplies its current working directory and refreshed Windows environment. Set `"environment": "inherit"` on the group to use the calling environment, or use `terminal --inherit` for one call. A saved EXE always uses its captured environment. Engine settings that must be present at process startup can force a cold launch.

Add `"preset": "desktop.psd1"` inside `terminal` to customize preparation. Paths in the JSON file resolve against its directory. Paths in the preset resolve against the preset directory. For example, the following preset imports modules during preparation and runs a script after the console is attached.

```powershell
@{
    Modules = @('MyModule')
    Profile = 'Attach'
    OnAttach = 'Refresh.ps1'
}
```

`Profile` accepts `None` (default), `Warm` or `Attach`. Use `ProfileFiles` for an ordered list of local scripts. Otherwise the standard profile paths are used. `Preload` runs after warm profiles. `OnStandby` runs only during prewarming and can return one `[Action]` to invoke after `OnAttach`. `Watch` adds files whose modification invalidates a standby. Set interactive preferences or update history through a trusted hook. The controller has no module-specific startup branches.

Only use trusted presets. Imports, warm profiles and preparation hooks execute when a slot is filled, even if it is never used. This can happen repeatedly. Keep commands that write files, use credentials or depend on a live terminal in the task or an attachment hook. Changes to arbitrary module state, live jobs, external services and network connections remain outside the snapshot guarantee.

## Capture the right state

`-Snapshot Auto` analyzes the command and the current session without running the task. It selects the lowest suitable tier from `Light` through `Max`. Inspect `SnapshotRequest` and `Snapshot` to compare the requested and selected tiers.

| Tier | What it adds |
| --- | --- |
| `Light` | Process environment, working directory, supported preferences, launch settings, and recognized application paths. |
| `Medium` | Referenced data, functions, aliases, and file-backed modules. |
| `Max` | Supported file-backed .NET assemblies and selected simple static fields. |
| `Full` | All eligible session data, visible functions and aliases, loaded file-backed modules, and supported .NET state, regardless of which commands the task mentions. Explicit selection only. |

Specifying `Light` or `Medium` stops creation when a detected dependency requires more. Explicit `Medium` and `Max` also try to capture eligible global data. Dynamic variable lookup can broaden that capture. Dynamic commands and direct calls to `.ps1` scripts generally select `Max` under `Auto`.

```powershell
$a = @{ Count = 1 }
$b = $a
New-Starter {
    $a.Count++
    $b.Count
} -Snapshot Auto -OutputFile .\count.exe

.\count.exe
$info = Get-Starter .\count.exe
$info | Select-Object SnapshotRequest, Snapshot, DependencyCount, Diagnostics
$info.LoadedModules
$info.RequiredModules
$info.SavedFunctions
```

This task prints `2` because both variables refer to the same saved container. `LoadedModules` records the inventory at creation. `RequiredModules` lists the modules selected for restoration.

### Restoration in an isolated process

| State | What the task restores |
| --- | --- |
| Environment and paths | All process environment variables, the file-system working directory, and supported custom file-system drives. The runtime rechecks the environment after importing modules. |
| Preferences | Output and error preferences, native argument passing, module autoloading, supported default parameters, encoding, and culture. Shared-console encoding stays unchanged. If the script needs strict mode, call `Set-StrictMode` inside the task. |
| Data | Supported scalars, one-dimensional arrays, string-keyed dictionaries, and objects with data properties. Shared references and cycles are preserved. The limit for nested new containers is eight levels. |
| Functions and aliases | Statically resolvable functions and their dependencies, aliases, and eligible outer data. Exported module functions come from their original modules. |
| Modules | Selected paths, versions, GUIDs, prefixes, and some explicitly referenced script variables. Private initialization, dynamic imports, and the original order of colliding exports may differ. |

A directly referenced unsupported value can stop creation. Use `-StrictSnapshot` to turn detected snapshot warnings into errors. Static analysis cannot prove that a command will work or identify every dynamic dependency. Create and release live connections, jobs, and similar resources inside the task, or pass plain data instead. A job name in the child refers to that child's own job table.

### Capturing the session with Full

Choose `Full` when the commands needed later are unknown at creation time. This example keeps an unused helper available in the new console.

```powershell
function Get-WorkspaceLabel { $global:WorkspaceLabel }
$global:WorkspaceLabel = 'build'
New-Starter { 'Ready' } -Snapshot Full -WindowMode NewConsole -KeepOpen -OutputFile .\workspace.exe
$info = Get-Starter .\workspace.exe
$info | Select-Object Snapshot, VariableCount, SavedFunctions, SavedAliases, RequiredModules, Diagnostics
```

Run `.\workspace.exe` and enter `Get-WorkspaceLabel` after the task finishes. The helper should print `build`. `-KeepOpen` controls the window lifetime independently of the snapshot.

Full checks task syntax and records the original source. It skips dependency analysis of the task and function bodies. It does not search `PATH`, inspect external scripts, or pin individual application paths. Commands resolve in the restored session. Module and assembly files still undergo integrity checks.

Full copies eligible global and caller data through a shared object graph. It records visible standalone functions and aliases, changes to built-in commands, loaded module files, supported script-module data, and the active export selections. PwshPushpin itself is excluded. A module can run initialization code when the child imports it. Importing unrelated modules can increase startup time.

Session-only modules, closures, live objects, private commands hidden from the recorder, and editor key bindings are outside this guarantee. Recreate any required runtime hooks in the task. Review `Diagnostics` for detected omissions. `-StrictSnapshot` stops creation on these warnings, but cannot establish that two sessions are identical. Full requires an isolated process and can store unused secrets. Keep the EXE private.

### Files and external programs

The analyzed tiers record SHA-256 digests for recognized applications, external script commands, and module files. PwshPushpin verifies those files before starting the engine. After restoring modules, aliases and functions, it checks that each recorded external name still resolves to the expected kind of command and file. This check runs once. A task can change `PATH`, define a function or activate another environment during execution.

A module import can bring back an alias that was absent when you recorded the task. An isolated worker can withdraw an ordinary alias that it traced to that import. A remaining conflict stops execution before the task starts. Check `Get-Command <name> -All` in the recording session and regenerate the task after correcting any unintended binding.

For `python .\build.py`, Python is the command and `.\build.py` is its argument. The interpreter reads the script at run time. The snapshot does not freeze data files, services, network state, device availability, permissions, or program results.

```powershell
New-Starter { python .\build.py } -OutputFile .\build.exe
Get-Starter .\build.exe -Command
```

The example assumes Python is available in the creating session and `build.py` exists in the saved working directory. If both `python` and `python.exe` resolve directly to the same application, either spelling can use `Light`. If an alias or wrapper takes precedence, the task records that entry point. The wrapper still owns its configuration and any further command lookup. A custom reader executes its own code during creation.

## Output, input, and exit codes

`-OutputMode` controls what a generated EXE sends through redirection, assignment, or a pipeline. Choose it when creating the task. With a normal attached terminal, the default window policy lets the command use the console directly.

| Output mode | Behavior when redirected |
| --- | --- |
| `Command` (default) | Forwards standard streams. The host formats PowerShell objects for display. Use this for command-line text or native data streams. |
| `Object` | In noninteractive mode, the engine sends PowerShell objects as XML. A PowerShell pipeline can consume them. Redirecting to a file may expose XML. |
| `Result` | Returns a single report containing `Output`, `Events`, `EnvironmentChanges`, and `ExitCode`. Choose this for `$r = .\job.exe`. |

```powershell
New-Starter { Get-ChildItem -File } -OutputMode Object -OutputFile .\files.exe
.\files.exe | Where-Object Length -gt 1024 | Select-Object Name, Length

New-Starter {
    'begin'
    Write-Warning 'check'
    'end'
} -OutputMode Result -OutputFile .\job.exe

$r = .\job.exe
$r.Events
Invoke-Starter .\job.exe -Replay
```

`Invoke-Starter` normally returns a full report regardless of the saved output mode. With `-Replay`, the command replays captured PowerShell events after completion instead of returning the report. Each event has a zero-based `Sequence`, the name of a `Stream` property, and an `Index` into that property. Use `$r.($event.Stream)[$event.Index]` to retrieve its value.

Native bytes are stored separately in `StandardOutputBytes` and `StandardErrorBytes`. Replay writes those streams after the PowerShell events. It cannot reconstruct the exact timing between the two pipes. Large reports consume memory. For large listings or exports, consider running the EXE directly.

Reports serialize ordinary .NET objects to one level of depth. Deeper properties may become strings. In a disposable session, file objects include common file fields and omit the expensive per-file `VersionInfo` lookup. Select specific nested values in the task if you need them.

### Interactive commands

For a prompt or a terminal UI, run the EXE directly in the console or use `Invoke-Starter .\demo.exe -WindowMode Current`. The `Current`, `NewConsole`, and `NewWindow` modes leave input, screen redraws, and output in the terminal. Their reports contain status, environment changes, and available errors. They cannot reproduce the screen in `Output`.

For noninteractive input, use `-StandardInput` with `Auto` or `Hidden`. It accepts a UTF-8 string or a byte array. It does not add command-line arguments.

```powershell
New-Starter { [Console]::In.ReadToEnd() } -OutputFile .\read.exe
(Invoke-Starter .\read.exe -WindowMode Hidden -StandardInput 'hello').Output
```

### Exit status

- An explicit `exit` in the task takes priority. On a normal return, the last native exit code is used when available. An unhandled exception returns `1`. A number written to output remains data.
- `Invoke-Starter` sets `$LASTEXITCODE` to the launcher status. A valid completed report includes the task's `ExitCode`. If no valid report arrives, `ExitCode` is null and `LauncherExitCode` indicates failure. Check `Complete`, `ReportError`, and `Errors` before trusting a result.
- For ordinary scripts, `LastNativeExitCode` can differ from an explicit task exit. Scripts with `param`, `using`, or named statement blocks may run without the extra status marker, leaving this field empty.

## Windows and debugging

| Window mode | Use it for |
| --- | --- |
| `Auto` (default) | Follow the launch context. An Explorer double-click does not explicitly request a console. A captured invocation normally runs without an interactive terminal. |
| `Current` | Share the caller's terminal while running in a separate process. |
| `Hidden` | Run a noninteractive task without opening a window. |
| `NewConsole` | Request a separate console rendered by the system's configured terminal host. `-CreateWindow` is a shortcut. |
| `NewWindow` | Request a Windows Terminal window. Only this mode requires the `wt.exe` application alias. |

`Invoke-Starter` overrides window settings for one run. `Set-Starter` saves them. Choose either `-CreateWindow` or `-WindowMode`. Selecting a mode clears `KeepOpen` unless you request it again. Use `-KeepOpen:$false` to override a saved setting.

```powershell
Invoke-Starter .\demo.exe -KeepOpen
Set-Starter .\demo.exe -KeepOpen -OutputFile .\debug.exe
Set-Starter .\debug.exe -WindowMode Hidden -InPlace -WhatIf
```

`-KeepOpen` chooses `NewConsole` when it needs an independent console. When choosing a mode explicitly, pair `-KeepOpen` with `NewConsole` or `NewWindow`. The task returns its status when it finishes. You can continue running PowerShell commands in the retained shell. Closing it later with `exit` does not change the returned status.

Run these commands inside the retained shell. If `sti` is already in use, spell out `Get-PushpinInfo`.

```powershell
sti help
sti command
sti path -At Start
sti env INCLUDE
sti modules
sti changes
sti errors
```

For `Location`, `Path`, `Modules`, and `Env`, use `-At Start`, `-At End` (default), or `-At Now` to compare the recorded state with the live debug session.

## Run in the calling session

Use `-InSession` only when the task should change your current PowerShell session. `-WindowMode Current` shares the terminal while preserving process isolation.

```powershell
New-Starter { $env:PUSHPIN_STAGE = 'review' } -OutputFile .\stage.exe
Invoke-Starter .\stage.exe -InSession -WhatIf
```

`-WhatIf` inspects the task without applying its environment or running it. Omit `-WhatIf` only when you want those changes. `-InSession` returns script output directly and keeps the caller's interactive preferences.

Saved process variables overwrite matching entries. Extra caller entries remain. If a recorded external name resolves differently, the command restores the prior directory and affected environment entries before reporting the conflict. It preserves your aliases and functions. Once the script starts, changes to the environment, directory and explicit `$global:` variables can persist even if the script fails. Ordinary local variables stay in script scope.

This mode requires a compatible current-format task for the same `pwsh` executable, with `Auto` or `Current` and no retained window. Use isolated execution for tasks that require module or function restoration, external DLLs, a profile, elevation, incompatible variable scopes, or an explicit `exit`. A command that initializes its own resources can do so inside the task.

## Write a task in the editor

Omit the script block and `-Reader` to open the draft REPL in your terminal. The built-in editor uses an isolated copy of PSReadLine. In ConsoleHost, it inherits supported display options and built-in key bindings from PSReadLine 2.4.5 in Windows editing mode. If you used an earlier editor in this process, open a fresh `pwsh` window before trying a new version.

```powershell
New-Starter -OutputFile .\interactive.exe
```

The entire draft stays editable until you save or discard it. Typing and saving do not execute the task. **Trial keys run real commands.** File writes, changes to services, and other side effects can outlive the trial.

### Edit multiple lines

| Key | Action |
| --- | --- |
| Enter | Insert a newline at the cursor and show `>>>` on the new line. |
| Shift+Enter | Insert a newline at the cursor and show `...` on the new line. |
| Backspace at the start of a line | Remove the preceding newline and join the two lines. |
| Delete at the end of a line | Remove the following newline. |
| Arrow keys | Move through the draft. On a single line, Up and Down browse history. |
| Ctrl+Z | Undo an edit, including a newline and its automatic indentation. |
| Ctrl+A | Select the entire draft. |
| F9 | Validate and save the draft with the requested window settings. |
| F10 | Discard the draft and clean up trial files. |

Enter and Shift+Enter replace any selection with a real LF newline. The prompts are visual cues and stay out of the script. PowerShell syntax determines whether the next line continues the command. In the following example, the trailing pipe continues the pipeline. `Get-Date` starts a separate command.

```text
>>> Write-Output 1 |
... ForEach-Object { $_ + 1 }
>>> Get-Date
```

After a complete command, Shift+Enter still inserts a newline. It never adds a backtick or joins arguments. Pasted lines and recalled history use `>>>` by default. Press Enter between `A` and `B` and then Backspace to return to `AB` with the cursor between the letters. If the draft is blank, incomplete, or syntactically invalid, F9 leaves it open for correction.

Both newline keys copy the current line's leading whitespace. Each unmatched `{` or `@{` before the cursor on that line adds two spaces to the next line. Each unmatched `}` removes two spaces, down to zero. Balanced braces, comments, and braces in strings do not change indentation. The previous line stays as typed. Inserted spaces are part of the script and Backspace removes them one at a time.

By default, the editor copies the shell history and skips the last entry if it matches the current invocation. Use `-DraftHistory:$false` to start without borrowed history. Draft lines stay out of the parent shell's history.

### Complete commands and paths

When Tab is bound to `Complete`, it expands the common prefix first. If several matches remain, a temporary list appears below the input. Esc dismisses it. Typing dismisses it and processes the key. Use Tab or Page Down for the next page and Page Up for the previous page.

`PossibleCompletions` uses the same temporary display. `TabCompleteNext` cycles through matches. `MenuComplete` keeps its selection behavior when the menu fits.

### Try the draft before saving

| Key | Where the draft runs |
| --- | --- |
| F5 | A separate process in the current terminal. You can answer `Read-Host` prompts. |
| F6 | A new console with `-KeepOpen`. After the task returns, use `sti help` there or continue editing in the original terminal. |
| F7 | The window settings requested for the final EXE, including `Auto`, `Hidden`, or `-KeepOpen`. A hidden task cannot use an interactive console. |
| Ctrl+F5 | Capture fresh state and immediately run as for F5. |
| Shift+F5 | After you confirm with `Y`, run in the calling session. The limits and persistent effects of [in-session execution](#run-in-the-calling-session) apply. |

The first trial creates a candidate EXE in the temporary directory. F5, F6, and Shift+F5 can derive copies with different window settings from the same task and snapshot. The editor keeps the most recent candidate. If the text still matches, subsequent trials reuse the snapshot and F9 saves the original candidate without running it again.

After you edit the text, the next trial or save captures state again. To include changes from Shift+F5 without editing the text, use Ctrl+F5. **This runs the task again.**

The editor shows the exit code and elapsed time above the restored draft. Shift+F5 reports session execution status only. Trial output stays separate from the file object returned by `New-Starter`. Type `exit` to close an independent debug shell. An interrupted editor may leave `.pushpin-trial-*.exe` files containing command text in the temporary directory.

### Use a custom reader

Supply a parameterless script block or a module command that returns exactly one string to accept, or no output to cancel. The reader itself runs in your session. Use only trusted readers. These examples assume that the file or module already exists.

```powershell
New-Starter -Reader { Get-Content .\task.ps1 -Raw } -OutputFile .\task.exe
New-Starter -Reader 'MyReader\Read-Task' -OutputFile .\another.exe
```

## Update an existing task

Open a fresh `pwsh` session with the current module. Use a new output path to keep the original, or specify `-InPlace` explicitly to replace it. Use `-WhatIf` to preview the change.

```powershell
Set-Starter .\demo.exe -UpdateRuntime -OutputFile .\demo-new.exe
Get-Starter .\demo-new.exe -Command
```

A window-only change preserves the task ID. `-UpdateRuntime` replaces the launcher only when the selected template differs. Replacing the launcher gives the task a new ID and preserves its script, environment, and launch policy.

PwshPushpin recognizes its own task format and trusted launcher templates for the recorded elevation level. To capture a new environment, change the script, or replace a task created with a different format, use `New-Starter`.

## Runtime and file handling

Every new task uses a Compact Windows x64 launcher with the local .NET Framework 4.8 runtime. The optional Native AOT manager is shared across eligible tasks. The module checks the exact launcher and manager builds. Released 1.1.0 and 1.1.1 tasks can use the new manager after a prewarm layer refresh. The EXE contains the task, host scripts, snapshot, and PwshPushpin's own `Pushpin.LocalEngine.dll`. Each isolated run starts the recorded local PowerShell executable with `-File` and uses that engine's .NET runtime. A direct run restores state in the task session. A full noninteractive report uses a PowerShell SDK runspace in the child process to collect streams.

`Get-Starter` exposes the following storage and startup details.

- `VariableCompression` reports `None` or `Deflate`. The Compact writer considers only serialized variable text of at least 64 KiB. It keeps Deflate only if the stored block saves at least 12.5% including its length fields. The writer then applies the normal account protection. The reader checks the expanded size before decoding. Small records keep the original session encoding. Editing the policy of an existing 1.0.0 task preserves its original session data. The script and function source remain readable.
- `CompactDirect` indicates eligibility for a shorter initialization path. The window and output settings also affect the final choice. Modules, PATH checks, aliases, shadowed variables, or a profile can require full initialization.
- `TaskStorage` identifies the format 3 payload location. Compact always uses `Container`, a variable-length trailer. A published 1.0.0 task may use its reserved `Resource` slot or a trailer. The standalone size limit is 64 MiB. `CompactDirect` describes the session initialization path independently of storage.

The launcher creates a temporary directory for the current account and removes its own known files on completion. A forced shutdown can leave files behind. Files created by the task are never recursively cleaned up. The system's script execution policy still applies. `$PSScriptRoot` and `$PSCommandPath` refer to temporary task files. Resolve persistent relative paths from the saved working directory.

Windows DPAPI protects the process environment and captured data values for the creating user. Command and function text remain readable. Keep tasks, complete reports, and history private. Only run trusted files. The MSI and generated tasks are unsigned. Template checks and DPAPI do not establish publisher identity. Compatibility with tasks signed after creation has not been verified.

The machine installer uses the x64 .NET Framework Native Image Generator (NGen) on its own setup adapter. The adapter and the Compact launchers use common framework libraries. Windows can reuse their native images across tasks, even with the prewarm manager off. Setup waits for this step. If it fails, tasks can still run using the regular .NET runtime. Repairing the MSI retries the step.

The current-user installer skips NGen. Creating, editing and running a task never registers its EXE with NGen.

## Troubleshoot installation

### PowerShell loads an unexpected copy

A current-user copy can take precedence over the MSI copy, even at the same version. Compare the [available copies](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_psmodulepath) with the loaded module.

```powershell
Get-Module -ListAvailable PwshPushpin | Select-Object Version, Path
Get-Module PwshPushpin | Select-Object Version, Path
```

To select the MSI copy, import its manifest in a new `pwsh -NoProfile` window. Use a fresh process when switching builds because runtime assemblies can stay loaded.

```powershell
$manifest = Join-Path $env:ProgramFiles 'PowerShell\Modules\PwshPushpin\1.1.2\PwshPushpin.psd1'
Import-Module -Name $manifest
Get-Module PwshPushpin | Select-Object Version, Path
```

This choice lasts for one session. The MSI leaves user copies, profiles, `PATH`, and `PSModulePath` unchanged.

### Setup stops before installation

- **Current user** — Review any existing version directory before replacing it. If the Documents module directory is missing from `$env:PSModulePath`, check the search path in a fresh `pwsh -NoProfile` session.
- **MSI** — A first installation stops if it finds an unmanaged `PwshPushpin.psd1` under `%ProgramFiles%\PowerShell\Modules\PwshPushpin`. Back up that copy and move it outside the module search path before retrying.

### A task reports a missing temporary path

If the missing path is deep inside `TEMP`, try a shorter writable temporary directory.

## Uninstall

Confirm the module path, then close sessions using that copy. Saved task EXEs stay in place. Stop the manager and close any attached terminals before removing this copy. Removal waits for active commands and can ask you to retry. User-created configuration files are preserved.

- **Built from source** — In a fresh `pwsh -NoProfile` session at the matching source root, preview removal with `.\installer\Uninstall-CurrentUser.ps1 -WhatIf`. Run it again without `-WhatIf` to remove the matching current-user version. Use `-Version 1.1.2` to select that version explicitly. If the directory contains unexpected files, the uninstaller stops before removing anything.
- **MSI** — Remove PwshPushpin from **Settings > Apps > Installed apps**. Windows Installer removes the installed files, matching logon tasks and on-demand markers. It asks NGen to unregister the setup adapter for that version. Windows manages shared dependencies that other applications still need.

A source install records which module directories it created in `.source-directories`. Removal keeps pre-existing folders and removes only verified, empty directories after the last version is gone. An older installation without a record can leave empty directories. Windows keeps its own installation history.

## License

PwshPushpin uses the Mozilla Public License 2.0. The module package includes the license in `LICENSE.txt` and the [PSReadLine license](Private/ScriptReader/License.txt) alongside the editor.
