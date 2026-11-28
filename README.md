# CS2 Affinity Watcher

[![Build and publish release](https://github.com/1stcorazon/cs2-affinity-watcher/actions/workflows/release.yml/badge.svg)](https://github.com/1stcorazon/cs2-affinity-watcher/actions/workflows/release.yml)

A lightweight Windows watcher that keeps **Counter-Strike 2** off physical CPU core 0 and sets the game to **High priority**.

No Process Lasso. No service. No GUI. Just one small watcher that runs while CS2 is running.

## Why this exists

CS2 changes its own CPU affinity while it starts up. A one-time script that sets affinity and exits can be undone by the game a few seconds later.

This watcher stays alive for the game session, checks every 2 seconds, and puts the setting back if CS2 changes it. It exits 15 seconds after CS2 closes.

## Features

- **SMT-aware** — excludes every thread of physical core 0:
  - SMT on: usually logical CPUs `0` and `1`
  - SMT off: usually logical CPU `0` only
- **High priority** — sets and maintains `PriorityClass = High`
- **Lightweight** — roughly 20–25 MB RAM and effectively 0% CPU while idle
- **Runs only with the game** — starts when `cs2.exe` starts, exits 15 seconds after it closes
- **Auto-detects Steam/CS2** during installation
- **Clean uninstall** — the uninstaller restores the auditing setting it changed
- **Logs changes only** — no disk churn when nothing changes
- **No injection, no game-file changes, no telemetry, no network access**

## Requirements

- Windows 10 or Windows 11 (64-bit)
- .NET Framework 4.8 (included with Windows 10/11)
- Steam and Counter-Strike 2 installed
- Administrator rights for the one-time installer
  - Needed to create the scheduled task and enable Process Creation auditing

## Install

1. Download **`CS2Affinity-Setup.zip`** from the [Releases](../../releases/latest) page. Releases are built and published by GitHub Actions.
2. Extract the ZIP.
3. Double-click **`Install-CS2Affinity.cmd`**.
4. Click **Yes** on the UAC prompt.
5. Launch CS2 normally through Steam.

The installer will:

1. Find `cs2.exe` using the Steam registry and library folders.
2. Copy `cs2-affinity.exe` and `cs2-affinity.cs` to:
   ```
   %LOCALAPPDATA%\CS2Affinity
   ```
3. Save the current **Process Creation** auditing state, then enable it if needed (Security event `4688`).
4. Create or update the scheduled task:
   ```
   CS2 Set Affinity
   ```
5. Verify the task action and trigger.

> If CS2 is already running, close it before running the installer.

## Verifying releases

Release ZIPs are built and published by **GitHub Actions** from the tagged source, not from a developer PC. The workflow is public: [`.github/workflows/release.yml`](.github/workflows/release.yml).

Each release includes `CS2Affinity-Setup.zip.sha256`. To check a download:

```powershell
Get-FileHash .\CS2Affinity-Setup.zip -Algorithm SHA256
Get-Content .\CS2Affinity-Setup.zip.sha256
```

The hashes must match. The release page also links the workflow run and commit that produced the asset.

This removes the "developer's PC was compromised at upload time" risk. It does not make the build trustless: someone with write access to the repository could still change the workflow. Building from source remains the strongest check.

## Security

See [SECURITY.md](SECURITY.md) for the release trust model and how to report a problem.

## Verify it is working

While CS2 is running, open PowerShell:

```powershell
Get-Process cs2 | Select-Object Id, PriorityClass, ProcessorAffinity
```

On a 16-thread CPU with SMT on, expect:

```
PriorityClass      ProcessorAffinity
High               65532
```

`65532` = `0xFFFC` = logical CPUs 2–15 allowed, CPUs 0 and 1 blocked.

The mask is detected from the CPU, so it can differ on other systems. With SMT off on the same CPU it becomes `0xFE` (`254`).

Check the log:

```powershell
Get-Content "$env:LOCALAPPDATA\CS2Affinity\affinity.log" -Tail 20
```

A normal log looks like:

```
watcher started (mask=0xFFFC, cpus=16, core0=0x3, smt=on)
PID 1234: priority -> High
PID 1234: affinity -> 0xFFFC
watcher stopped (cs2 exited)
```

## How it works

1. The scheduled task listens for Windows Security event **4688** for the exact `cs2.exe` path.
2. When CS2 starts, the task launches `cs2-affinity.exe` in the current user session.
3. The watcher asks Windows for the CPU topology using
   `GetLogicalProcessorInformationEx(RelationProcessorCore)`.
4. It finds the physical core that contains logical CPU 0 and builds an affinity mask that excludes all of that core's threads.
5. Every 2 seconds it checks:
   - Is CS2 still at `High` priority?
   - Is CS2 still using the expected affinity mask?
6. If either changed, it sets it back and writes a log line.
7. After CS2 closes, it waits 15 seconds (in case the game restarts), then exits.

The watcher sets its own priority to `BelowNormal` so it never competes with the game.

## Build from source

The same `build.ps1` used by the GitHub Actions release workflow compiles the watcher with the C# compiler included in Windows:

```powershell
powershell -ExecutionPolicy Bypass -File .\build.ps1
```

The output is:

```
dist\CS2Affinity-Setup.zip
```

You can also compile the watcher manually:

```powershell
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe `
  /nologo /target:winexe /optimize+ `
  /out:cs2-affinity.exe `
  src\cs2-affinity.cs
```

The installer can also compile the exe from `cs2-affinity.cs` if the exe is missing.

## Uninstall

Double-click **`Uninstall-CS2Affinity.cmd`** and approve the UAC prompt. It will:

1. Stop the watcher.
2. Delete the **`CS2 Set Affinity`** task.
3. Restore the Process Creation auditing setting saved during installation.
4. Delete:
   ```
   %LOCALAPPDATA%\CS2Affinity
   ```

If the saved state file is missing (for example, the install folder was deleted by hand), the uninstaller leaves auditing unchanged and tells you. You can then disable it manually:

```powershell
auditpol /set /subcategory:"{0CCE922B-69AE-11D9-BED3-505054503030}" /success:disable
```

Only do that if you know nothing else on the PC relies on Process Creation auditing.

## Notes and caveats

- **Process Creation auditing is system-wide.** It logs every new process to the Windows Security log, not just CS2. This is how the `4688` trigger works. The task itself filters for the exact `cs2.exe` path. The installer saves the original setting and the uninstaller restores it.
- **The trigger uses the exact CS2 path found during installation.** If you move CS2 to a different Steam library later, run the installer again.
- **The exe is CI-compiled and unsigned.** Release builds are produced by GitHub Actions, but the exe is still unsigned, so Windows SmartScreen may warn the first time. The full source is included so you can inspect it or build it yourself.
- **This is not a performance guarantee.** It applies the same affinity/priority settings Process Lasso was applying. Results vary by system.
- **No injection or game-file modification.** It only uses standard Windows process APIs to change affinity and priority. Not affiliated with Valve.
- **Use at your own risk.** Test it and decide whether it helps your system.

## License

MIT — see [LICENSE](LICENSE).
