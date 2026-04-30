<#
.SYNOPSIS
    Uninstalls Wso.AsyncSfd from the local device.
.DESCRIPTION
    Removes all deployed files, the AsyncSfd Monitor scheduled task, and all
    registry keys written by Install.ps1.  Safe to run multiple times.
    Compatible with Windows PowerShell 5.1.
.NOTES
    Version : 1.0
    Author  : Chase Bradley
    Updated : 2026-04-30
    Requires: Windows PowerShell 5.1, elevation
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param()

$ErrorActionPreference = 'SilentlyContinue'

$LogFile = Join-Path $PSScriptRoot 'Uninstall.log'

function Write-UninstallLog {
    param([string]$Message, [string]$Level = 'INFO')
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') [$Level] $Message"
    Write-Host $line
    Add-Content -LiteralPath $LogFile -Value $line -ErrorAction SilentlyContinue
}

Write-UninstallLog 'AsyncSfd uninstall started.'

# ---------------------------------------------------------------------------
# 1. Scheduled task
# ---------------------------------------------------------------------------
$taskPath = '\AirWatch MDM\'
$taskName = 'AsyncSfd Monitor'

if (Get-ScheduledTask -TaskPath $taskPath -TaskName $taskName -ErrorAction SilentlyContinue) {
    if ($PSCmdlet.ShouldProcess("$taskPath$taskName", 'Unregister-ScheduledTask')) {
        Unregister-ScheduledTask -TaskPath $taskPath -TaskName $taskName -Confirm:$false
        Write-UninstallLog "Removed scheduled task: $taskPath$taskName"
    }
} else {
    Write-UninstallLog "Scheduled task not found (already removed): $taskPath$taskName"
}

# ---------------------------------------------------------------------------
# 2. Deployed files
# ---------------------------------------------------------------------------
$filesToRemove = @(
    'C:\ProgramData\AirWatch\Extensions\AsyncInstaller\AsyncSfd.ps1',
    'C:\ProgramData\AirWatch\Extensions\AsyncInstaller\AsyncSfd_Monitor.ps1',
    'C:\ProgramData\AirWatchMDM\AppDeploymentCache\AsyncSfd.cmd'
)

foreach ($file in $filesToRemove) {
    if (Test-Path -LiteralPath $file) {
        if ($PSCmdlet.ShouldProcess($file, 'Remove-Item')) {
            Remove-Item -LiteralPath $file -Force
            Write-UninstallLog "Removed file: $file"
        }
    } else {
        Write-UninstallLog "File not found (already removed): $file"
    }
}

# Remove the install directory if it is now empty
$installDir = 'C:\ProgramData\AirWatch\Extensions\AsyncInstaller'
if ((Test-Path -LiteralPath $installDir) -and
    ((Get-ChildItem -LiteralPath $installDir -Force | Measure-Object).Count -eq 0)) {
    if ($PSCmdlet.ShouldProcess($installDir, 'Remove-Item')) {
        Remove-Item -LiteralPath $installDir -Force
        Write-UninstallLog "Removed empty directory: $installDir"
    }
}

# ---------------------------------------------------------------------------
# 3. Registry — installer tracking keys
# ---------------------------------------------------------------------------
$regPaths = @(
    'HKLM:\Software\AirWatch\Extensions\AsyncSFD',       # Install.ps1 tracking key
    'HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd'        # Runtime per-install records
)

foreach ($regPath in $regPaths) {
    if (Test-Path -LiteralPath $regPath) {
        if ($PSCmdlet.ShouldProcess($regPath, 'Remove-Item -Recurse')) {
            Remove-Item -LiteralPath $regPath -Recurse -Force
            Write-UninstallLog "Removed registry key: $regPath"
        }
    } else {
        Write-UninstallLog "Registry key not found (already removed): $regPath"
    }
}

# Remove base Extensions key from CurrentlyInstalled list (leave the key itself intact)
$baseKey = 'HKLM:\Software\AirWatch\Extensions'
if (Test-Path -LiteralPath $baseKey) {
    $current = (Get-ItemProperty -LiteralPath $baseKey -ErrorAction SilentlyContinue).CurrentlyInstalled
    if ($current) {
        $updated = ($current -split ';' | Where-Object { $_ -ne 'AsyncSFD' }) -join ';'
        if ($PSCmdlet.ShouldProcess($baseKey, "Update CurrentlyInstalled → '$updated'")) {
            New-ItemProperty -Path $baseKey -Name 'CurrentlyInstalled' -Value $updated -Force | Out-Null
            Write-UninstallLog "Removed 'AsyncSFD' from CurrentlyInstalled list."
        }
    }
}

Write-UninstallLog 'AsyncSfd uninstall completed.'
exit 0
