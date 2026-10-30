<#
.SYNOPSIS
    Manifest-driven installer for WorkspaceOne AsyncSFD.
.DESCRIPTION
    Processes setup.manifest to copy files, create folders/registry keys,
    and register scheduled tasks.  Compatible with Windows PowerShell 5.1.
.PARAMETER UseLogLevel
    Console output verbosity: Error | Warn | Info (default).
.PARAMETER Force
    Overwrite existing files, tasks, and registry entries even when already installed.
.NOTES
    Version : 3.0
    Author  : Chase Bradley
    Updated : 2026-04-30
    Requires: Windows PowerShell 5.1, elevation
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter()]
    [ValidateSet('Error', 'Warn', 'Info')]
    [string]$UseLogLevel = 'Info',

    [switch]$Force
)

Set-StrictMode -Version 1.0
$ErrorActionPreference = 'Stop'

#region --- Globals -----------------------------------------------------------
$script:LogFile  = Join-Path $PSScriptRoot 'Installer.log'
$script:LogBreak = "`r`n`t`t`t`t`t"
#endregion

#region --- Logging -----------------------------------------------------------
function Write-InstallerLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [ValidateSet('Error', 'Warn', 'Verbose')]
        [string]$Level = 'Verbose'
    )

    # Map caller-supplied UseLogLevel to a numeric floor
    $floor = switch ($UseLogLevel) { 'Error' { 2 } 'Warn' { 1 } default { 0 } }
    $rank  = switch ($Level)        { 'Error' { 2 } 'Warn' { 1 } default { 0 } }
    if ($rank -lt $floor) { return }

    $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line  = "$stamp [$($Level.ToUpper())] $Message"
    $color = switch ($Level) { 'Error' { 'Red' } 'Warn' { 'DarkYellow' } default { 'Cyan' } }

    Write-Host -ForegroundColor $color $line
    Add-Content -LiteralPath $script:LogFile -Value $line
}
#endregion

#region --- Path token resolution --------------------------------------------
function Resolve-InstallerPath {
    <#
    .SYNOPSIS  Replaces $Token placeholders in a path string using a dictionary.
    #>
    param(
        [string]$Path,
        [hashtable]$Dictionary
    )

    # Substitute every $Token placeholder in the path from the dictionary
    foreach ($m in [regex]::Matches($Path, '\$([^\\/\s]+)')) {
        $token = $m.Groups[1].Value
        if ($Dictionary.ContainsKey($token)) {
            $Path = $Path.Replace($m.Value, [string]$Dictionary[$token])
        }
    }
    return $Path
}
#endregion

#region --- Helper: hide filesystem items ------------------------------------
function Invoke-HidePaths {
    param(
        [string[]]$HidePaths,
        [hashtable]$PathDictionary
    )

    foreach ($p in $HidePaths) {
        $p = Resolve-InstallerPath -Path $p -Dictionary $PathDictionary
        if (Test-Path -LiteralPath $p) {
            $item = Get-Item -LiteralPath $p -Force
            $item.Attributes = $item.Attributes -bor [System.IO.FileAttributes]::Hidden
            Write-InstallerLog "Hidden attribute set on: $p"
        }
    }
}
#endregion

#region --- Scheduled task registration --------------------------------------
function Register-InstallerTask {
    <#
    .SYNOPSIS
        Creates or replaces a scheduled task that runs a PowerShell script or command.
    .PARAMETER TriggerType
        Comma-separated list of: AtStartup, AtLogon, Repetition
    .PARAMETER IntervalMinutes
        Repetition interval in minutes (only used when TriggerType includes 'Repetition').
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)] [string]$TaskName,
        [string]$TaskPath        = '\AirWatch MDM\',
        [string]$PSFile          = '',
        [string]$PSCommand       = '',
        [string]$TriggerType     = 'AtStartup',
        [int]$IntervalMinutes    = 15,
        [bool]$AutoStart         = $false
    )

    # Idempotency - skip if task exists and -Force was not supplied
    $existing = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing -and -not $Force) {
        Write-InstallerLog "Task '$TaskPath$TaskName' already exists. Use -Force to overwrite." -Level Warn
        return
    }

    $psExe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"

    if (-not [string]::IsNullOrEmpty($PSFile)) {
        $argument = "-NoProfile -ExecutionPolicy Bypass -File `"$PSFile`""
    } elseif (-not [string]::IsNullOrEmpty($PSCommand)) {
        $argument = "-NoProfile -ExecutionPolicy Bypass -Command `"$PSCommand`""
    } else {
        Write-InstallerLog "Register-InstallerTask: Neither PSFile nor PSCommand supplied for task '$TaskName'." -Level Error
        return
    }

    $action    = New-ScheduledTaskAction -Execute $psExe -Argument $argument
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -RunLevel Highest -LogonType ServiceAccount

    $settings  = New-ScheduledTaskSettingsSet `
        -Hidden -StartWhenAvailable `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -Priority 5 -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)

    # Prevent multiple simultaneous instances (IgnoreNew = 3)
    $settings.CimInstanceProperties['MultipleInstances'].Value = 3

    # Build trigger list from the comma-separated TriggerType value
    $triggers = @()
    foreach ($t in ($TriggerType -split ',')) {
        switch ($t.Trim()) {
            'AtStartup'  { $triggers += New-ScheduledTaskTrigger -AtStartup }
            'AtLogon'    { $triggers += New-ScheduledTaskTrigger -AtLogOn }
            'Repetition' {
                $triggers += New-ScheduledTaskTrigger -Once `
                    -At ((Get-Date).AddSeconds(30)) `
                    -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes) `
                    -RepetitionDuration (New-TimeSpan -Days 3650)
            }
        }
    }

    if ($triggers.Count -eq 0) {
        Write-InstallerLog "No valid TriggerType found for '$TaskName'. Defaulting to AtStartup." -Level Warn
        $triggers = @(New-ScheduledTaskTrigger -AtStartup)
    }

    if ($PSCmdlet.ShouldProcess("$TaskPath$TaskName", 'Register-ScheduledTask')) {
        $def = New-ScheduledTask -Action $action -Principal $principal -Settings $settings -Trigger $triggers
        Register-ScheduledTask -InputObject $def -TaskPath $TaskPath -TaskName $TaskName -Force | Out-Null
        Write-InstallerLog "Registered scheduled task: $TaskPath$TaskName"

        if ($AutoStart) {
            Start-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName | Out-Null
            Write-InstallerLog "Started task: $TaskPath$TaskName"
        }
    }
}
#endregion

#region --- Core installer ---------------------------------------------------
function Invoke-Installation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Module
    )

    $moduleName    = $Module.Name
    $baseRegPath   = 'HKLM:\Software\AirWatch\Extensions'
    $moduleRegPath = if ($moduleName -in @('Shared', 'GlobalSettings')) {
        $baseRegPath
    } else {
        "$baseRegPath\$moduleName"
    }

    Write-InstallerLog "====== Starting installation: $moduleName ======"

    $currentVersion = '{0}.{1}' -f $Module.Version, $Module.Build

    # --- Version / registry check --------------------------------------------
    if (Test-Path $moduleRegPath) {
        $prevVersion = (Get-ItemProperty -Path $moduleRegPath -ErrorAction SilentlyContinue).InstalledVersion
        Write-InstallerLog "Previous version detected: $prevVersion"

        if ($prevVersion -and ([System.Version]$prevVersion -ge [System.Version]$currentVersion) -and -not $Force) {
            Write-InstallerLog "Version $prevVersion is current (>= $currentVersion). Skipping. Use -Force to reinstall." -Level Warn
            return 0
        }
    } else {
        New-Item -Path $moduleRegPath -Force | Out-Null
        Write-InstallerLog "Created registry path: $moduleRegPath"
    }

    # Build token dictionary from all string-typed properties on the module object
    $pathDict = @{}
    $Module.PSObject.Properties |
        Where-Object { $_.TypeNameOfValue -eq 'System.String' } |
        ForEach-Object { $pathDict[$_.Name] = $_.Value }

    # --- Process each manifest step ------------------------------------------
    $stepIndex = 0
    foreach ($step in $Module.Manifest) {
        $action = $step.PSObject.Properties.Name
        $stepIndex++
        Write-InstallerLog "Step $stepIndex [$action] - $moduleName"

        # Files (CopyFiles / MoveFiles / RemoveFiles)
        if ($action -like '*Files') {
            $instructions = @($step.$action)
            foreach ($instr in $instructions) {
                $dest = $null
                if ($instr.Destination) {
                    $dest = Resolve-InstallerPath -Path $instr.Destination -Dictionary $pathDict
                    if (-not (Test-Path -LiteralPath $dest)) {
                        New-Item -Path $dest -ItemType Directory -Force | Out-Null
                    }
                }

                $sourceFiles = @()
                if ($instr.From) {
                    $resolved = Resolve-InstallerPath -Path $instr.From -Dictionary $pathDict
                    $sourceFiles = (Get-ChildItem -Path $resolved -Force -ErrorAction Stop).FullName
                } elseif ($instr.Files) {
                    $sourceFiles = $instr.Files
                }

                foreach ($src in $sourceFiles) {
                    $leaf = Split-Path $src -Leaf
                    try {
                        switch ($action) {
                            'CopyFiles'   { Copy-Item   -Path $src -Destination $dest -Force | Out-Null }
                            'MoveFiles'   { Move-Item   -Path $src -Destination $dest -Force | Out-Null }
                            'RemoveFiles' { Remove-Item -Path $src -Force | Out-Null }
                        }
                        Write-InstallerLog "${action}: '$leaf' -> '$dest'"
                    } catch {
                        Write-InstallerLog "${action} failed for '$src': $($_.Exception.Message)" -Level Error
                    }
                }
            }

        # CreatePaths / CreatePath
        } elseif ($action -eq 'CreatePaths' -or $action -eq 'CreatePath') {
            $pathObj  = $step.$action
            $basePath = ''
            if ($pathObj.Path -and (Test-Path $pathObj.Path)) {
                $basePath = $pathObj.Path.TrimEnd('\') + '\'
            }

            $folders = @()
            if ($pathObj.Folders) { $folders += $pathObj.Folders }
            if ($pathObj.Folder)  { $folders += $pathObj.Folder  }

            foreach ($folder in $folders) {
                New-Item -Path "$basePath$folder" -ItemType Directory -Force | Out-Null
                Write-InstallerLog "Created directory: $basePath$folder"
            }

        # CreateRegKeys
        } elseif ($action -eq 'CreateRegKeys') {
            $regTarget = $moduleRegPath
            if ($step.$action.Path) {
                $regTarget = Resolve-InstallerPath -Path $step.$action.Path -Dictionary $pathDict
            }

            if (-not (Test-Path $regTarget)) {
                try {
                    New-Item -Path $regTarget -Force | Out-Null
                    Write-InstallerLog "Created registry key: $regTarget"
                } catch {
                    Write-InstallerLog "Failed to create registry key '$regTarget': $($_.Exception.Message)" -Level Error
                }
            }

            foreach ($regKey in $step.$action.Keys) {
                $keyName  = ($regKey.PSObject.Properties | Select-Object -First 1 -ExpandProperty Name)
                $keyValue = Resolve-InstallerPath -Path $regKey.$keyName -Dictionary $pathDict
                try {
                    New-ItemProperty -Path $regTarget -Name $keyName -Value $keyValue -Force | Out-Null
                    Write-InstallerLog "Set registry value '$keyName' = '$keyValue' at $regTarget"
                } catch {
                    Write-InstallerLog "Failed to set '$keyName' at '$regTarget': $($_.Exception.Message)" -Level Error
                }
            }

        # CreateTask
        } elseif ($action -eq 'CreateTask') {
            $taskObj   = $step.$action
            $taskName  = $taskObj.Name
            $taskPath  = if ($taskObj.Path)         { $taskObj.Path }        else { '\AirWatch MDM\' }
            $psFile    = if ($taskObj.PSFile)        { Resolve-InstallerPath -Path $taskObj.PSFile    -Dictionary $pathDict } else { '' }
            $psCmd     = if ($taskObj.PSCommand)     { Resolve-InstallerPath -Path $taskObj.PSCommand -Dictionary $pathDict } else { '' }
            $interval  = if ($taskObj.TaskInterval)  { [int]$taskObj.TaskInterval }  else { 15 }
            $trigger   = if ($taskObj.TriggerType)   { $taskObj.TriggerType }        else { 'AtStartup' }
            $autoStart = if ($null -ne $taskObj.AutoStart) { [bool]$taskObj.AutoStart } else { $false }

            Write-InstallerLog "Registering task '$taskName' at '$taskPath'."
            try {
                Register-InstallerTask -TaskName $taskName -TaskPath $taskPath `
                    -PSFile $psFile -PSCommand $psCmd `
                    -TriggerType $trigger -IntervalMinutes $interval -AutoStart $autoStart
            } catch {
                Write-InstallerLog "Failed to create task '$taskName': $($_.Exception.Message)" -Level Error
            }

        # HidePaths
        } elseif ($action -eq 'HidePaths') {
            $paths = @()
            if ($step.$action.Paths) { $paths += $step.$action.Paths }
            Invoke-HidePaths -HidePaths $paths -PathDictionary $pathDict

        } else {
            Write-InstallerLog "Unknown manifest action '$action' - skipped." -Level Warn
        }
    }

    # --- Write final registry values -----------------------------------------
    if ($currentVersion) {
        New-ItemProperty -Path $moduleRegPath -Name 'InstalledVersion' -Value $currentVersion -Force | Out-Null
    }
    if ($Module.InstallLocation) {
        New-ItemProperty -Path $moduleRegPath -Name 'InstallLocation' -Value $Module.InstallLocation -Force | Out-Null
    }

    # Maintain the aggregate list of installed module names
    $aggregate = (Get-ItemProperty -Path $baseRegPath -ErrorAction SilentlyContinue).CurrentlyInstalled
    if ($aggregate) {
        $list = $aggregate -split ';'
        if ($moduleName -notin $list) { $aggregate = "$aggregate;$moduleName" }
    } else {
        $aggregate = $moduleName
    }
    New-ItemProperty -Path $baseRegPath -Name 'CurrentlyInstalled' -Value $aggregate -Force | Out-Null

    Write-InstallerLog "====== Completed installation: $moduleName ======"
    return 0
}
#endregion

#region --- Entry point -------------------------------------------------------
$manifestPath = Join-Path $PSScriptRoot 'setup.manifest'
if (-not (Test-Path -LiteralPath $manifestPath)) {
    Write-InstallerLog 'setup.manifest not found. Aborting.' -Level Error
    exit 1
}

try {
    $raw      = [IO.File]::ReadAllText($manifestPath)
    $manifest = ConvertFrom-Json -InputObject $raw
    if (-not $manifest) { throw 'Manifest parsed as empty.' }
} catch {
    Write-InstallerLog "Failed to parse setup.manifest: $($_.Exception.Message)" -Level Error
    exit 1
}

Set-Location -LiteralPath $PSScriptRoot

$exitCode = 0
foreach ($mod in $manifest.Modules) {
    $result = Invoke-Installation -Module $mod
    if ($result -gt 0) { $exitCode = $result }
}

exit $exitCode
#endregion
