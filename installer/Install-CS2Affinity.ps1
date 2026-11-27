# ============================================================================
#  Install-CS2Affinity.ps1
# ============================================================================
#
#  One-click setup for the CS2 affinity/priority watcher.
#
#  What it does:
#    1. Requests administrator rights (needed to create the task and enable
#       Process Creation auditing).
#    2. Deploys cs2-affinity.exe and cs2-affinity.cs to:
#         %LOCALAPPDATA%\CS2Affinity
#    3. Finds cs2.exe automatically (Steam registry + library folders).
#    4. Saves the current "Process Creation" auditing state, then enables it
#       if needed (event 4688). The uninstaller restores the saved state.
#    5. Creates/updates the scheduled task "CS2 Set Affinity".
#
#  Run it with Install-CS2Affinity.cmd (double-click), not by right-clicking
#  this .ps1 file. The .cmd launcher uses the correct PowerShell settings.
#
#  This script is safe to run again. It overwrites the old task and files.
# ============================================================================

#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'

$TaskName       = 'CS2 Set Affinity'
$InstallDir     = Join-Path $env:LOCALAPPDATA 'CS2Affinity'
$SetupDir       = $PSScriptRoot
$SourceExe      = Join-Path $SetupDir 'cs2-affinity.exe'
$SourceCs       = Join-Path $SetupDir 'cs2-affinity.cs'
$DestExe        = Join-Path $InstallDir 'cs2-affinity.exe'
$DestCs         = Join-Path $InstallDir 'cs2-affinity.cs'
$LogFile        = Join-Path $InstallDir 'affinity.log'
$Transcript     = Join-Path $env:TEMP 'CS2Affinity-Setup.log'
$AuditGuid      = '{0CCE922B-69AE-11D9-BED3-505054503030}'
$AuditStateFile = Join-Path $InstallDir 'audit-state.txt'

function Write-Step([string]$Message) {
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Ok([string]$Message) {
    Write-Host "    $Message" -ForegroundColor Green
}

function Write-Warn([string]$Message) {
    Write-Host "    $Message" -ForegroundColor Yellow
}

function Test-SamePath([string]$A, [string]$B) {
    try {
        $fullA = [System.IO.Path]::GetFullPath($A).TrimEnd('\')
        $fullB = [System.IO.Path]::GetFullPath($B).TrimEnd('\')
        return ($fullA -ieq $fullB)
    } catch {
        return $false
    }
}

function Get-RegValue([string]$Path, [string]$Name) {
    try {
        $item = Get-ItemProperty -Path $Path -Name $Name -ErrorAction Stop
        return [string]$item.$Name
    } catch {
        return $null
    }
}

# Windows paths are case-insensitive, but the 4688 event query compares the
# path as text (case-sensitive). This walks the path one folder at a time and
# rebuilds it using the real capitalization stored on disk, so the trigger
# matches the path Windows writes to the Security log.
function Get-ActualCasePath([string]$Path) {
    try {
        $full = [System.IO.Path]::GetFullPath($Path)

        # Make the drive letter uppercase (C:\ instead of c:\).
        if ($full -match '^[a-zA-Z]:') {
            $full = $full.Substring(0, 1).ToUpper() + $full.Substring(1)
        }

        $root = [System.IO.Path]::GetPathRoot($full)
        $current = $root
        $remainder = $full.Substring($root.Length)

        foreach ($part in $remainder.Split('\')) {
            if ([string]::IsNullOrWhiteSpace($part)) { continue }

            $match = Get-ChildItem -LiteralPath $current -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -ieq $part } |
                Select-Object -First 1

            if ($match) {
                $current = Join-Path $current $match.Name
            } else {
                $current = Join-Path $current $part
            }
        }

        return $current
    } catch {
        return $Path
    }
}

# Read the current "Process Creation" auditing setting from Windows.
# auditpol with /r prints one CSV row; "Inclusion Setting" is the value we
# care about ("No Auditing", "Success", "Failure" or "Success and Failure").
# Returns $null if the setting cannot be read.
function Get-AuditSetting {
    try {
        $rows = & auditpol.exe /get /subcategory:$AuditGuid /r 2>$null | ConvertFrom-Csv
        if ($LASTEXITCODE -ne 0) { return $null }

        $row = @($rows)[0]
        if (-not $row) { return $null }

        return [string]$row.'Inclusion Setting'
    } catch {
        return $null
    }
}

# ----------------------------------------------------------------------------
#  FIND cs2.exe
# ----------------------------------------------------------------------------
#  Strategy:
#    1. Read Steam's install path from the registry.
#    2. Read every library folder from steamapps\libraryfolders.vdf.
#    3. Check the standard CS2 path inside each library.
#    4. If none match, show a file picker so the user can select cs2.exe.
function Find-CS2Path {
    $roots = @()
    $roots += Get-RegValue 'HKCU:\Software\Valve\Steam' 'SteamPath'
    $roots += Get-RegValue 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam' 'InstallPath'
    $roots += Get-RegValue 'HKLM:\SOFTWARE\Valve\Steam' 'InstallPath'
    $roots += 'C:\Program Files (x86)\Steam'

    $libraries = @()
    foreach ($root in $roots) {
        if ([string]::IsNullOrWhiteSpace($root)) { continue }

        $root = $root.Replace('/', '\').TrimEnd('\')
        if (-not (Test-Path $root)) { continue }

        $libraries += $root

        $vdf = Join-Path $root 'steamapps\libraryfolders.vdf'
        if (Test-Path $vdf) {
            $content = Get-Content -Path $vdf -Raw -ErrorAction SilentlyContinue
            if ($content) {
                foreach ($match in [regex]::Matches($content, '"path"\s+"([^"]+)"')) {
                    $library = $match.Groups[1].Value.Replace('\\', '\').Replace('/', '\').TrimEnd('\')
                    if (Test-Path $library) { $libraries += $library }
                }
            }
        }
    }

    $libraries = @($libraries | Select-Object -Unique)
    $relative = 'steamapps\common\Counter-Strike Global Offensive\game\bin\win64\cs2.exe'

    foreach ($library in $libraries) {
        $candidate = Join-Path $library $relative
        if (Test-Path $candidate) {
            return (Resolve-Path $candidate).Path
        }
    }

    # Fallback: let the user pick the file manually.
    Write-Warn "cs2.exe was not found in the detected Steam libraries."
    Write-Warn "A file picker will open. Select:"
    Write-Warn "  ...\Counter-Strike Global Offensive\game\bin\win64\cs2.exe"

    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Title = 'Select cs2.exe'
    $dialog.Filter = 'cs2.exe|cs2.exe|Executable files (*.exe)|*.exe'
    $dialog.CheckFileExists = $true

    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        if ([System.IO.Path]::GetFileName($dialog.FileName) -ine 'cs2.exe') {
            throw "The selected file is not cs2.exe."
        }
        return $dialog.FileName
    }

    return $null
}

# ----------------------------------------------------------------------------
#  REQUEST ADMINISTRATOR RIGHTS
# ----------------------------------------------------------------------------
#  Creating a scheduled task and changing the audit policy both require admin.
#  If this window is not elevated, relaunch this same script with RunAs.
$identity  = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
$isAdmin   = $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host ""
    Write-Host "Administrator rights are required. Requesting elevation..." -ForegroundColor Yellow
    try {
        $elevatedArgs = @(
            '-NoProfile',
            '-ExecutionPolicy', 'Bypass',
            '-File', "`"$PSCommandPath`""
        )
        if ($NoPause) { $elevatedArgs += '-NoPause' }

        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $elevatedArgs | Out-Null
    } catch {
        Write-Host ""
        Write-Host "Elevation was cancelled or failed: $($_.Exception.Message)" -ForegroundColor Red
        if (-not $NoPause) { Read-Host "Press Enter to close" }
        exit 1
    }
    exit 0
}

# ----------------------------------------------------------------------------
#  MAIN INSTALLATION
# ----------------------------------------------------------------------------
$script:failed = $false
$script:transcriptStarted = $false

try {
    # Keep a copy of everything shown in this window for troubleshooting.
    try {
        Start-Transcript -Path $Transcript -Force | Out-Null
        $script:transcriptStarted = $true
    } catch { }

    try { $Host.UI.RawUI.WindowTitle = 'CS2 Affinity Setup' } catch { }

    Write-Host ""
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host "  CS2 Affinity + Priority - Setup" -ForegroundColor Cyan
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host ""

    if (-not (Test-Path $SourceExe) -and -not (Test-Path $SourceCs)) {
        throw "Neither cs2-affinity.exe nor cs2-affinity.cs was found next to this installer.`nExpected folder: $SetupDir"
    }

    if (Get-Process -Name 'cs2' -ErrorAction SilentlyContinue) {
        throw "CS2 is currently running. Close the game and run the installer again."
    }

    # Locate the game before changing anything. If CS2 is not installed yet,
    # the installer stops here without touching the existing setup.
    Write-Step "Locating cs2.exe..."
    $cs2Path = Find-CS2Path
    if (-not $cs2Path) {
        throw "Could not find cs2.exe. Install Steam and CS2 first, then run this installer again."
    }
    $cs2Path = Get-ActualCasePath $cs2Path
    if (-not (Test-Path $cs2Path)) {
        throw "The detected CS2 path does not exist: $cs2Path"
    }
    Write-Ok $cs2Path

    # Stop an old watcher before replacing its exe.
    Write-Step "Stopping any existing watcher..."
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Get-Process -Name 'cs2-affinity' -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 700
    Write-Ok "Ready to update files."

    # Create the destination folder.
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null

    # Deploy the exe. If the exe is missing from the setup folder, compile it
    # from the included .cs source instead (the .NET compiler is built in).
    Write-Step "Deploying the watcher..."
    if (Test-Path $SourceExe) {
        if (-not (Test-SamePath $SourceExe $DestExe)) {
            Copy-Item -Path $SourceExe -Destination $DestExe -Force
        }
        Write-Ok "cs2-affinity.exe"
    } else {
        Write-Warn "cs2-affinity.exe not found; compiling from cs2-affinity.cs..."
        $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
        if (-not (Test-Path $csc)) {
            $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe'
        }
        if (-not (Test-Path $csc)) {
            throw "The .NET C# compiler (csc.exe) was not found."
        }

        & $csc /nologo /target:winexe /optimize+ "/out:$DestExe" $SourceCs
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $DestExe)) {
            throw "Compiling cs2-affinity.exe failed."
        }
        Write-Ok "Compiled cs2-affinity.exe"
    }

    # Keep the source next to the exe for reference.
    if (Test-Path $SourceCs) {
        if (-not (Test-SamePath $SourceCs $DestCs)) {
            Copy-Item -Path $SourceCs -Destination $DestCs -Force
        }
        Write-Ok "cs2-affinity.cs (reference)"
    }

    # Enable the event that the scheduled task listens for.
    #
    # Before changing the setting, save its current value in the install
    # folder. The uninstaller reads this file and puts the original value
    # back, so a PC that did not have 4688 auditing enabled does not keep it
    # enabled forever.
    #
    # The file is written only on the first install. Re-running the installer
    # must not overwrite the original value with the already-enabled one.
    Write-Step "Checking Process Creation auditing (event 4688)..."
    $currentAudit = Get-AuditSetting

    if (-not (Test-Path $AuditStateFile)) {
        if ($null -ne $currentAudit) {
            Set-Content -Path $AuditStateFile -Value $currentAudit -Encoding ASCII
            Write-Ok "Original audit state saved: $currentAudit"
        } else {
            Write-Warn "Could not read the current audit state."
            Write-Warn "The uninstaller will leave auditing unchanged."
        }
    } else {
        Write-Ok "Keeping the original audit state saved earlier."
    }

    if ($currentAudit -match 'Success') {
        Write-Ok "Process Creation auditing is already enabled."
    } else {
        $auditOutput = & auditpol.exe /set /subcategory:$AuditGuid /success:enable 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Warn "Could not enable auditing: $auditOutput"
            Write-Warn "The task may not trigger until Process Creation auditing is enabled."
            Write-Warn "If a Group Policy controls this setting, ask your administrator."
        } else {
            Write-Ok "Process Creation auditing enabled."
        }
    }

    # Build the task XML. The query watches the Security log for event 4688
    # whose NewProcessName is exactly the detected cs2.exe path.
    Write-Step "Creating scheduled task '$TaskName'..."

    $userSid = $identity.User.Value
    $escapedExe = [System.Security.SecurityElement]::Escape($DestExe)

    if ($cs2Path.Contains("'") -and $cs2Path.Contains('"')) {
        throw "The CS2 path contains both single and double quotes; cannot build the event query."
    }

    # XPath string literals can use single or double quotes. Pick whichever
    # quote character does not appear in the path.
    if ($cs2Path.Contains("'")) {
        $pathLiteral = '"' + $cs2Path + '"'
    } else {
        $pathLiteral = "'" + $cs2Path + "'"
    }

    $queryTemplate = @'
<QueryList><Query Id="0" Path="Security"><Select Path="Security">
*[System[Provider[@Name='Microsoft-Windows-Security-Auditing'] and EventID=4688]]
and
*[EventData[Data[@Name='NewProcessName'] and (Data=__CSPATH__)]]
</Select></Query></QueryList>
'@
    $query = $queryTemplate.Replace('__CSPATH__', $pathLiteral)
    $escapedQuery = [System.Security.SecurityElement]::Escape($query)

    $xmlTemplate = @'
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Keeps CS2 off physical core 0 and at High priority while it runs.</Description>
    <URI>\__TASKNAME__</URI>
  </RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>__QUERY__</Subscription>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>__USER__</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>false</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>__EXE__</Command>
    </Exec>
  </Actions>
</Task>
'@

    $xml = $xmlTemplate.Replace('__TASKNAME__', [System.Security.SecurityElement]::Escape($TaskName))
    $xml = $xml.Replace('__QUERY__', $escapedQuery)
    $xml = $xml.Replace('__USER__', $userSid)
    $xml = $xml.Replace('__EXE__', $escapedExe)

    Register-ScheduledTask -TaskName $TaskName -TaskPath '\' -Xml $xml -Force | Out-Null
    Write-Ok "Task registered."

    # Verify the important parts before declaring success.
    Write-Step "Verifying the installation..."
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop
    $action = @($task.Actions)[0]
    $trigger = @($task.Triggers)[0]

    if ($action.Execute -ne $DestExe) {
        throw "Task action verification failed. Expected '$DestExe', got '$($action.Execute)'."
    }
    if (-not $trigger.Subscription -or -not $trigger.Subscription.Contains($cs2Path)) {
        throw "Task trigger verification failed. It does not contain the detected CS2 path."
    }
    if (-not $task.Settings.Enabled) {
        throw "The task was created but is not enabled."
    }

    Write-Ok "Task action : $($action.Execute)"
    Write-Ok "Task state  : $($task.State)"

    Write-Host ""
    Write-Host "Installation complete." -ForegroundColor Green
    Write-Host ""
    Write-Host "  Installed exe : $DestExe"
    if (Test-Path $DestCs) {
        Write-Host "  Source        : $DestCs"
    }
    Write-Host "  CS2 path      : $cs2Path"
    Write-Host "  Log file      : $LogFile"
    $uninstallCmd = Join-Path $SetupDir 'Uninstall-CS2Affinity.cmd'
    if (Test-Path $uninstallCmd) {
        Write-Host "  Uninstaller   : $uninstallCmd"
    }
    Write-Host ""
    Write-Host "Launch CS2 normally. The watcher starts automatically and exits"
    Write-Host "15 seconds after the game closes."
    Write-Host ""
    Write-Host "To remove it later, run Uninstall-CS2Affinity.cmd from this setup folder."
    Write-Host ""
    Write-Host "Verify while CS2 is running:"
    Write-Host "  Get-Process cs2 | Select-Object Id, PriorityClass, ProcessorAffinity"
    Write-Host ""
    Write-Host "Expected: PriorityClass = High, ProcessorAffinity = 65532"
    Write-Host "(on a 16-thread CPU with SMT on)."
    Write-Host ""
    Write-Host "Setup log: $Transcript" -ForegroundColor DarkGray

} catch {
    Write-Host ""
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Setup log: $Transcript" -ForegroundColor Yellow
    $script:failed = $true
} finally {
    if ($script:transcriptStarted) {
        try { Stop-Transcript | Out-Null } catch { }
    }
    if (-not $NoPause) {
        Read-Host "Press Enter to close"
    }
}

if ($script:failed) { exit 1 }
exit 0
