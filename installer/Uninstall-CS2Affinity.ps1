# ============================================================================
#  Uninstall-CS2Affinity.ps1
# ============================================================================
#
#  Removes the CS2 affinity/priority watcher and puts the system back the way
#  it was before installation:
#    1. Stops the watcher if it is running.
#    2. Deletes the scheduled task "CS2 Set Affinity".
#    3. Restores the Process Creation auditing (4688) setting that the
#       installer saved in audit-state.txt.
#    4. Deletes %LOCALAPPDATA%\CS2Affinity.
#
#  Run it with Uninstall-CS2Affinity.cmd (double-click).
#
#  If no saved audit state exists (for example, the install folder was deleted
#  by hand), the script leaves the auditing setting alone and tells you how to
#  change it manually.
# ============================================================================

#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'

$TaskName       = 'CS2 Set Affinity'
$InstallDir     = Join-Path $env:LOCALAPPDATA 'CS2Affinity'
$AuditStateFile = Join-Path $InstallDir 'audit-state.txt'
$AuditGuid      = '{0CCE922B-69AE-11D9-BED3-505054503030}'
$Transcript     = Join-Path $env:TEMP 'CS2Affinity-Uninstall.log'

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

# Read the current "Process Creation" auditing setting from Windows.
# Returns $null if it cannot be read.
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
#  REQUEST ADMINISTRATOR RIGHTS
# ----------------------------------------------------------------------------
#  Removing the scheduled task and changing the audit policy both require admin.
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
#  MAIN UNINSTALL
# ----------------------------------------------------------------------------
$script:failed = $false
$script:transcriptStarted = $false
$script:cancelled = $false

try {
    try {
        Start-Transcript -Path $Transcript -Force | Out-Null
        $script:transcriptStarted = $true
    } catch { }

    try { $Host.UI.RawUI.WindowTitle = 'CS2 Affinity Uninstall' } catch { }

    Write-Host ""
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host "  CS2 Affinity + Priority - Uninstall" -ForegroundColor Cyan
    Write-Host "=============================================" -ForegroundColor Cyan
    Write-Host ""

    if (-not $NoPause) {
        Write-Host "This will remove the watcher, the scheduled task, and the"
        Write-Host "installed files. The auditing setting will be restored to"
        Write-Host "the value it had before installation."
        Write-Host ""
        $answer = Read-Host "Type Y to continue"
        if ($answer -notmatch '^(y|yes)$') {
            Write-Host ""
            Write-Host "Cancelled. Nothing was changed." -ForegroundColor Yellow
            $script:cancelled = $true
        }
    }

    if (-not $script:cancelled) {
        if (Get-Process -Name 'cs2' -ErrorAction SilentlyContinue) {
            Write-Warn "CS2 is running. Its affinity/priority will stay as-is until it closes."
        }

        # Stop the watcher before deleting its files.
        Write-Step "Stopping the watcher..."
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        Get-Process -Name 'cs2-affinity' -ErrorAction SilentlyContinue |
            Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 700
        Write-Ok "Watcher stopped."

        # Remove the scheduled task.
        Write-Step "Removing the scheduled task..."
        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($task) {
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
            Write-Ok "Task '$TaskName' removed."
        } else {
            Write-Warn "Task '$TaskName' was not found (already removed)."
        }

        # Restore the audit setting saved by the installer. Do this before the
        # install folder is deleted, because the state file lives inside it.
        Write-Step "Restoring Process Creation auditing..."
        $originalAudit = $null
        if (Test-Path $AuditStateFile) {
            $originalAudit = Get-Content -Path $AuditStateFile -TotalCount 1 -ErrorAction SilentlyContinue
            if ($originalAudit) { $originalAudit = $originalAudit.Trim() }
        }

        if ($originalAudit) {
            if ($originalAudit -match 'Success') {
                Write-Ok "Auditing was already enabled before install; leaving it enabled."
            } else {
                $auditOutput = & auditpol.exe /set /subcategory:$AuditGuid /success:disable 2>&1
                if ($LASTEXITCODE -ne 0) {
                    Write-Warn "Could not restore auditing: $auditOutput"
                    Write-Warn "You can do it manually with:"
                    Write-Warn "  auditpol /set /subcategory:`"$AuditGuid`" /success:disable"
                } else {
                    Write-Ok "Auditing restored to: $originalAudit"
                }
            }
        } else {
            $currentAudit = Get-AuditSetting
            Write-Warn "No saved audit state was found."
            Write-Warn "Leaving Process Creation auditing unchanged (currently: $currentAudit)."
            Write-Warn "To disable it manually, run:"
            Write-Warn "  auditpol /set /subcategory:`"$AuditGuid`" /success:disable"
        }

        # Remove the installed files.
        Write-Step "Removing installed files..."
        if (Test-Path $InstallDir) {
            Remove-Item -LiteralPath $InstallDir -Recurse -Force
            Write-Ok $InstallDir
        } else {
            Write-Warn "Install folder was not found (already removed)."
        }

        Write-Host ""
        Write-Host "Uninstall complete." -ForegroundColor Green
        Write-Host ""
        Write-Host "  Task removed  : $TaskName"
        Write-Host "  Files removed : $InstallDir"
        Write-Host ""
        Write-Host "Uninstall log: $Transcript" -ForegroundColor DarkGray
    }

} catch {
    Write-Host ""
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "Uninstall log: $Transcript" -ForegroundColor Yellow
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
