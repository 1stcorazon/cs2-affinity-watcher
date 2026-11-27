CS2 AFFINITY + PRIORITY - SETUP PACKAGE
=======================================

WHAT THIS IS
------------
This folder installs a small background watcher that keeps Counter-Strike 2
(cs2.exe) off physical CPU core 0 and sets the game to High priority.

It replaces Process Lasso for this purpose. The watcher is very light:
- It only runs while CS2 is running.
- It checks every 2 seconds.
- It exits 15 seconds after the game closes.

FILES IN THIS FOLDER
--------------------
Install-CS2Affinity.cmd   Double-click this to install.
Install-CS2Affinity.ps1   The installer itself. Windows does not run .ps1 files
                          on double-click (and blocks scripts by default), so
                          the .cmd starts it with the policy bypassed.
cs2-affinity.exe          The watcher that gets deployed.
cs2-affinity.cs           The source code, for reference.
Uninstall-CS2Affinity.cmd Double-click this to uninstall.
Uninstall-CS2Affinity.ps1 The uninstaller itself.
README.txt                This file.

REQUIREMENTS
------------
- Windows 10 or Windows 11 (64-bit).
- Steam and Counter-Strike 2 already installed.
- Administrator rights (the installer asks for them).
- .NET Framework 4.8 (already included in Windows 10/11).

HOW TO INSTALL
--------------
1. Double-click: Install-CS2Affinity.cmd
2. Click "Yes" on the Windows UAC prompt.
3. Wait for "Installation complete."
4. Launch CS2 normally through Steam.

The installer is safe to run again. It replaces the old files and task and
keeps the audit state it saved the first time.

WHAT THE INSTALLER DOES
-----------------------
1. Stops any old watcher.
2. Copies cs2-affinity.exe and cs2-affinity.cs to:
      %LOCALAPPDATA%\CS2Affinity
3. Finds cs2.exe automatically using the Steam registry and library folders.
   If it cannot find the game, it opens a file picker so you can select:
      ...\Counter-Strike Global Offensive\game\bin\win64\cs2.exe
4. Saves the current Windows "Process Creation" auditing setting to:
      %LOCALAPPDATA%\CS2Affinity\audit-state.txt
   Then enables it (Security event 4688) if it is not already enabled.
   This is required for the scheduled task to know when CS2 starts. The
   saved value lets the uninstaller put the setting back exactly as it was.
5. Creates or updates the scheduled task:
      CS2 Set Affinity
   The task runs the watcher in your user session when cs2.exe starts.

HOW TO VERIFY
-------------
While CS2 is running, open PowerShell and run:

    Get-Process cs2 | Select-Object Id, PriorityClass, ProcessorAffinity

Expected on a 16-thread CPU with SMT on:

    PriorityClass      ProcessorAffinity
    High               65532

65532 = 0xFFFC = logical CPUs 2-15 allowed, CPUs 0 and 1 blocked.

You can also check the watcher's log:

    Get-Content "$env:LOCALAPPDATA\CS2Affinity\affinity.log" -Tail 20

A normal log looks like:

    watcher started (mask=0xFFFC, cpus=16, core0=0x3, smt=on)
    PID 1234: priority -> High
    PID 1234: affinity -> 0xFFFC
    watcher stopped (cs2 exited)

The mask is detected from the CPU. It is not hardcoded, so it also works if
SMT is disabled later (it will use a different mask, usually 0xFE).

NOTES
-----
- The watcher sets High priority itself, so you do NOT need "-high" in the
  Steam launch options.
- The task trigger uses the exact cs2.exe path found during installation.
  If you move CS2 to a different Steam library later, run this installer again.
- Process Creation auditing logs every new process to the Windows Security
  log, not just CS2. This is how the 4688 trigger works. It is a normal
  Windows feature, and the installer records its original value so the
  uninstaller can put it back.
- cs2-affinity.exe is locally compiled and unsigned. Windows SmartScreen may
  warn the first time. The source (cs2-affinity.cs) is included so you can
  inspect it or compile it yourself.

HOW TO UNINSTALL
----------------
1. Double-click: Uninstall-CS2Affinity.cmd
2. Click "Yes" on the Windows UAC prompt.
3. Type Y to confirm.
4. Wait for "Uninstall complete."

The uninstaller:
- Stops the watcher.
- Deletes the scheduled task "CS2 Set Affinity".
- Restores the Process Creation auditing setting saved during installation.
- Deletes %LOCALAPPDATA%\CS2Affinity.

If the saved audit state is missing (for example, the install folder was
deleted by hand), the uninstaller leaves auditing unchanged and tells you.
You can then disable it manually with:

    auditpol /set /subcategory:"{0CCE922B-69AE-11D9-BED3-505054503030}" /success:disable

Only do that if you know nothing else on the PC uses Process Creation
auditing.
