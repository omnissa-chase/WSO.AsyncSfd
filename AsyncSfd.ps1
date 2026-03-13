<#
.SYNOPSIS
Runs an installer/command for a given AppId within an application cache directory,
tracks status in the registry, and enforces a timeout.

.DESCRIPTION
This script parses a full command line to extract the executable and its arguments,
changes to the specified working directory (AppCacheDirectory), and launches the process
via Start-CustomProcess. It records status and timing details in the registry under:
  HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd\<InstallerId>

It also provides a Write-Log function that writes timestamped messages to console (with color,
when not “Silent”) and to a log file next to the script (AsyncSfd.log).

.PARAMETER AppId
Logical identifier of the installer execution (e.g., 'ID:Office' or 'Office').
The 'ID:' prefix is stripped before registry usage.

.PARAMETER Command
The full command line to execute (e.g., 'setup.exe /configure config.xml').
Quoted executables are supported.

.PARAMETER AppCacheDirectory
Working directory for process execution (e.g., the app deployment cache path).

.EXAMPLE
.\AsyncSfd.ps1 -AppId 'ID:Office' -Command 'setup.exe /configure config.xml' -AppCacheDirectory 'C:\ProgramData\AirWatchMDM\AppDeploymentCache\{GUID}'

.NOTES
- The script logs to: .\AsyncSfd.log
- Timeout is enforced inside Start-CustomProcess (default 25 minutes).
- Registry keys are created/updated under the AsyncSfd node.

.LINK
Get-Help
Get-Command
#>
[CmdletBinding(SupportsShouldProcess=$true)]
param([string]$AppId,[string]$Command,[string]$AppCacheDirectory)

$DEVELOPER=$false

# For dev testing: if no command is provided AND developer mode is enabled, use sample values
If([string]::IsNullOrEmpty($Command) -and $DEVELOPER){
    $AppId="ID:Office"
    $Command="setup.exe /configure O365BusinessRetail-Current-en-us-x64.xml"
    $AppCacheDirectory="C:\ProgramData\AirWatchMDM\AppDeploymentCache\{A5093B0A-FF23-42F1-8592-3ADAB2AE2F34}"
}
#$DebugPreference=1  # Uncomment to enable colored console logging in Write-Log

# Default log location beside the running script
$LogFile="$PSScriptRoot\AsyncSfd.log"

function Write-Log{
    <#
    .SYNOPSIS
    Writes a timestamped log entry to console and to a log file.

    .DESCRIPTION
    Emits colored console output unless $DebugPreference is 'Silent', in which case messages
    are routed to the appropriate PowerShell streams (Error/Warning/Verbose) respecting
    preference variables. All messages are appended to the log file (AsyncSfd.log) next to
    the script.

    .PARAMETER Message
    The message text to log.

    .PARAMETER Path
    Target log file path. Defaults to the script-local AsyncSfd.log.

    .PARAMETER Level
    The message level: Error | Warn | Verbose. Controls coloring and which stream is used.

    .EXAMPLE
    Write-Log -Message "Starting installer" -Level Verbose

    .EXAMPLE
    Write-Log -Message "Installer timed out" -Level Warn

    .EXAMPLE
    Write-Log -Message "Unhandled exception" -Level Error
    #>

    [CmdletBinding(SupportsShouldProcess=$true)]
    param([string]$Message,[string]$Path=$LogFile,
    [ValidateSet("Error","Warn","Verbose")]
    [string]$Level="Verbose")

    # Timestamp for log entries
    $FormattedDate = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

    # If DebugPreference is not 'Silent', write to host with colors; else use PS streams
    if($DebugPreference -notlike "*Silent*"){
        $Colors=@{'Error'=[System.ConsoleColor]::Red;'Warn'=[System.ConsoleColor]::Orange;'Verbose'=[System.ConsoleColor]::Cyan}
        Write-Host -ForegroundColor $Colors[$Level] "$FormattedDate`t [$($Level.ToUpper())`:] $Message"
    }Else{
        If($Level -eq 'Error' -and $ErrorActionPreference -notlike "*Silent*") {
            Write-Error $Message
        }
        ElseIf($Level -eq 'Warn' -and $WarningPreference -notlike "*Silent*") {
            Write-Warning $Message
        }
        ElseIf($Level -eq 'Verbose' -and $VerbosePreference) {
            Write-Verbose $Message
        }   
    }

    # Always append the message to the log file on disk
    "$FormattedDate $($Level.ToUpper())`: $Message" | Out-File -FilePath $Path -Append
}

Function Start-CustomProcess
{
    <#
    .SYNOPSIS
    Starts a process with arguments in a working directory, logs state, and enforces a timeout.

    .DESCRIPTION
    Creates and starts a System.Diagnostics.Process with redirected standard IO (no shell execute),
    logs process lifecycle events, and records progress in the registry under:
      HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd\<InstallerId>
    The function polls until completion or a timeout is reached. On timeout, it tries a graceful
    close and then forcefully kills the process, returning exit code 1460.

    .PARAMETER FilePath
    Full path (or name resolvable in PATH/current directory) of the executable.

    .PARAMETER ArgumentList
    String of command-line arguments to pass to the process.

    .PARAMETER InstallerId
    Identifier used to create/update registry keys for this execution instance.

    .PARAMETER WorkingDirectory
    Directory to set as the process working directory (should contain the executable/resources).

    .PARAMETER Timeout
    Timeout in minutes before attempting graceful close/kill. Default: 25.

    .OUTPUTS
    System.Int32 — the process exit code. Returns 1460 on timeout; 1 in WhatIf or fallback path.

    .EXAMPLE
    Start-CustomProcess -FilePath 'setup.exe' -ArgumentList '/configure config.xml' -InstallerId 'Office' -WorkingDirectory 'C:\Path' -Timeout 30
    #>

    [CmdletBinding(SupportsShouldProcess=$true)]
    param([string]$FilePath, [string]$ArgumentList, [string]$InstallerId,[string]$WorkingDirectory,[int]$Timeout=25)

    # Create a random ID to correlate log lines for this invocation
    $ThreadId = ([Random]::new()).Next(0,9999)
    Write-Log -Message "[$ThreadId`]: Installer called for $FilePath with args $ArgumentList"

    # Registry base path for tracking install status and telemetry
    $AppInstallKey="HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd"
    If(-not (Test-Path $AppInstallKey)){
        New-Item -Path $AppInstallKey -Force | Out-Null
    }

    # Prepare the process object and set executable/arguments
    $process = New-Object -TypeName System.Diagnostics.Process
    $info = Get-Item $FilePath
    $FullFilepath=$info.FullName
    $process.StartInfo.FileName = $info.FullName
    $process.StartInfo.Arguments = $ArgumentList
   
    # Only run when not in -WhatIf mode
    If(!($WhatIf.IsPresent)){
        # UseShellExecute=false allows redirection of stdio streams
        #$process.StartInfo.UseShellExecute = $true
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true
        #$process.StartInfo.Domain = $InstallerId
        $process.StartInfo.WorkingDirectory = $WorkingDirectory
        $process.EnableRaisingEvents = $true
        $process.StartInfo.RedirectStandardInput = $true
        $process.StartInfo.RedirectStandardError = $true

        # Register an event so we log when the process exits
        $exitSub = Register-ObjectEvent -InputObject $process -MessageData (New-Object -TypeName PSCustomObject -Property @{"InstallerId"=$InstallerId}) -EventName Exited -Action {
            $InstallerId = $Event.Sender.MessageData.InstallerId
            Write-Log "$(Get-Date -Format "yyyy-MM-dd HH:mm:ss") VERBOSE`: [PID $($Event.Sender.Id)] ($InstallerId) exited with $($Event.Sender.ExitCode)"
        }

        # Track final outcome for registry updates in finally{}
        $FINAL_EXIT_CODE=-1
        $FINAL_STATUS="ERROR"
        
        try{
            # Create per-installer registry node (if not present)
            If(-not (Test-Path "$AppInstallKey\$InstallerId")){
                Write-Log "[$ThreadId`]: Creating reg key at $AppInstallKey\$InstallerId"
                New-Item -Path "$AppInstallKey\$InstallerId" -Force | Out-Null
            }
            
            # Initialize progress metadata in registry
            New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name CreatedAt -Value (Get-Date).ToString('o') -Force | Out-Null
            New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name TimeoutAt -Value ((Get-Date).AddMinutes($Timeout)).ToString('o') -Force | Out-Null
            New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name Status -Value "IN_PROGRESS" -Force | Out-Null
            New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name Filepath -Value $FullFilepath -Force | Out-Null
            New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name ExitCode -Value -1 -Force | Out-Null 

            # Launch the process
            $process.Start() | Out-Null

            # Record PID for external monitoring/kill if needed
            New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name PID -Value ($process.Id) -Force | Out-Null 
            Write-Log "[PID $($process.Id)] $InstallerId BEGIN"
    
            # Begin asynchronous reads of stdout/stderr
            $process.BeginOutputReadLine()
            $process.BeginErrorReadLine()
            
            # Compute absolute deadline based on timeout minutes
            # Start reading streams after Start(); you already do this correctly above.
            $deadline = (Get-Date).AddMinutes($Timeout)

            # Poll until process exits or timeout reached
            while (-not $process.HasExited -and (Get-Date) -lt $deadline) {
                Start-Sleep -Seconds 1
            }
           ev  # (Appears to be a stray token; left untouched per 'no changes to code')

            # If still running after deadline, attempt graceful shutdown then kill
            if (-not $process.HasExited) {
                Write-Log "[PID $($process.Id)] Installer timed out after $Timeout minute(s). Attempting graceful shutdown..."

                # Try to close the main window (if any), then escalate to Kill
                try { $null = $process.CloseMainWindow() } catch {}
                if (-not $process.WaitForExit(5000)) {
                    Write-Log "[PID $($process.Id)] Graceful close failed. Killing process..."
                    try { $process.Kill() } catch {}
                    $null = $process.WaitForExit(5000)
                }

                # Mark timeout status and exit code 1460 (commonly used for timeouts)
                $FINAL_STATUS = "TIMED_OUT"
                $FINAL_EXIT_CODE = 1460
                return 1460
            }

            # Normal completion path – capture the exit code and set final status
            Write-Log "[PID $($process.Id)] Installer completed with exit code $($process.ExitCode)."
            $FINAL_EXIT_CODE = $process.ExitCode
            If($FINAL_EXIT_CODE -eq 0){
                $FINAL_STATUS = "COMPLETED"
            }
            
            # Return child process exit code to caller
            return $process.ExitCode

        }Catch{
            # Log any exception thrown during process management
            Write-Log -Message "An error has occured: '$($_.Exception.Message)'" -Level Error
        }Finally{ 
             # Persist final state to registry and clear volatile values
             If(Test-Path "$AppInstallKey\$InstallerId"){  
                #New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name Status -Value "COMPLETED" -Force | Out-Null
                #New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name ExitCode -Value $process.ExitCode -Force | Out-Null    
                
                New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name Status -Value $FINAL_STATUS -Force | Out-Null
                New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name ExitCode -Value $FINAL_EXIT_CODE -Force | Out-Null    
      
                New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name Completed -Value (Get-Date).ToString('o') -Force | Out-Null
                New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name TimeoutAt -Value "" -Force | Out-Null
                New-ItemProperty -Path "$AppInstallKey\$InstallerId" -Name PID -Value "" -Force | Out-Null 
            }
          
            # Clean up registered events and process resources
            foreach ($sub in @($outSub, $errSub, $exitSub)) {
                if ($sub) { Unregister-Event -SubscriptionId $sub.Id -ErrorAction SilentlyContinue }
            }
            try { $process.Close() } catch {}
            try { $process.Dispose() } catch {}  
        }
    }Else{
        # WhatIf: show what would have been executed without actually running
        Write-Host "What if: Performing the operation $($process.StartInfo.FileName) $($process.StartInfo.Arguments)"
    }

    # Fallback return (non-WhatIf branch returns earlier)
    return 1
}

# Normalize AppId by removing the "ID:" prefix if present
$AppId = $AppId.Replace("ID:","")

# Regex to capture the first token as an executable (supports quoted paths with escaped quotes)
$pattern = '(\s*)(?:"((?:[^"\\]|\\.)*)"|(\S+))'
If($Command -match $pattern){
    # $Matches[0] is the matched executable token (quoted or not)
    $Replacer = $Matches[0]
    # First captured value: either the quoted content or the unquoted token
    $Item = $Matches.Values | Select -First 1
    $Executable = "$Item"
}else{
    # If parsing fails, log an error and exit with failure
    Write-Log "An error has occured parsing the command.  exe not found.  Use the format Id:APPNAME" -Level Error
    Exit 1
}

# Remove the executable token from the original command to get the argument string
$Arguments= $Command.Replace("$Replacer","").TrimStart()

# Trace the resolved executable, arguments, and working directory
Write-Log -Message "Executable: $Executable"
Write-Log -Message "Arguments: $Arguments"
Write-Log -Message "CurrentDir: $AppCacheDirectory"
Write-Log -Message "$Command"

# Switch to the specified working directory (app cache)
Set-Location $AppCacheDirectory

# Launch the custom process with timeout and capture the exit code
$MyExit=( Start-CustomProcess -FilePath $Executable -ArgumentList $Arguments -InstallerId $AppId -WorkingDirectory $AppCacheDirectory -Timeout 25)

# Return the child process exit code as the script's exit code
Exit $MyExit
