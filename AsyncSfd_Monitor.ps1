[CmdletBinding(SupportsShouldProcess = $true)]
param()

$VerbosePreference=2

$AppInstallKey="HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd"
Write-Verbose "Starting cleanup. Root key: $AppInstallKey"

If(-not (Test-Path $AppInstallKey)){
    Write-Verbose "Root key not found. Exiting with 0."
    Exit 0
}

Write-Verbose "Enumerating AsyncSfd items under $AppInstallKey"
$AppInstalls=Get-ChildItem -Path $AppInstallKey -ErrorAction SilentlyContinue | Get-ItemProperty -ErrorAction SilentlyContinue 
Write-Verbose ("Found {0} items before filtering." -f (($AppInstalls | Measure).Count))

$AppInstalls = $AppInstalls | Where-Object {$_.Status -like "IN_PROGRESS"} 
Write-Verbose ("After filtering, IN_PROGRESS items: {0}" -f (($AppInstalls | Measure).Count))

If(($AppInstalls | Measure).Count -le 0){
    Write-Verbose "No IN_PROGRESS installs found. Exiting with 0."
    Exit 0
}

$ActiveInstalls = $true

# Sfd requests
$ActiveInstalls = $true
Write-Host ($AppInstalls)
Write-Verbose "Processing each IN_PROGRESS install..."

foreach($SfdRequest in $AppInstalls){
    $InstallerId=$SfdRequest | Split-Path -Leaf
    Write-Host "$InstallerId, found, detecting..."
    Write-Verbose "Inspecting InstallerId: $InstallerId"

    $Path = "HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd\$InstallerId"
    Write-Verbose "Subkey path: $Path"

    if(-not (Test-Path $Path)) { 
        Write-Warning "Path does not exist for $InstallerId`: $Path. Skipping."
        continue 
    }

    Write-Verbose "Reading TimeoutAt for $InstallerId"
    $TimeoutAt = Get-ItemProperty -Path $Path -ErrorAction SilentlyContinue | Select-Object "TimeoutAt" -ExpandProperty "TimeoutAt" -ErrorAction SilentlyContinue

    if ($null -eq $TimeoutAt -or [string]::IsNullOrWhiteSpace($TimeoutAt)) {
        Write-Warning "TimeoutAt missing/blank for $InstallerId; will be treated as expired."
    } else {
        Write-Verbose "Raw TimeoutAt value for $InstallerId`: '$TimeoutAt'"
    }

    $dtTimeoutAt=$null
    If($TimeoutAt){  
        try {
            $dtTimeoutAt = $TimeoutAt -as [DateTime] 
            if ($null -eq $dtTimeoutAt) {
                Write-Warning "TimeoutAt could not be parsed as DateTime for $InstallerId (value: '$TimeoutAt')."
            } else {
                Write-Verbose ("Parsed TimeoutAt for {0}: {1:o}" -f $InstallerId, $dtTimeoutAt)
            }
        } catch {
            Write-Warning "Exception parsing TimeoutAt for $InstallerId`: $($_.Exception.Message)"
        }
    }

    $NotificationTimeout = -1
    If($dtTimeoutAt){ 
        $NotificationTimeout=$dtTimeoutAt.Subtract((Get-Date)).TotalSeconds 
        Write-Verbose ("Seconds until timeout for {0}: {1:N0}" -f $InstallerId, $NotificationTimeout)
    } else {
        Write-Verbose "No valid TimeoutAt DateTime for $InstallerId; defaulting NotificationTimeout to -1 (expired)."
    }
        
    if($NotificationTimeout -le 0){
        Write-Verbose "InstallerId $InstallerId has expired or missing TimeoutAt. Marking TIMED_OUT."
        
        New-ItemProperty -Path $path -Name Status    -Value "TIMED_OUT" -Force | Out-Null
        if ($?) { Write-Verbose "Status set to TIMED_OUT for $InstallerId" } else { Write-Error "Failed to set Status for $InstallerId" }

        New-ItemProperty -Path $path -Name ExitCode  -Value 1460 -Force | Out-Null
        if ($?) { Write-Verbose "ExitCode set to 1460 (ERROR_TIMEOUT) for $InstallerId" } else { Write-Error "Failed to set ExitCode for $InstallerId" }

        New-ItemProperty -Path $path -Name Completed -Value (Get-Date).ToString("o") -Force | Out-Null
        if ($?) { Write-Verbose "Completed timestamp written for $InstallerId" } else { Write-Error "Failed to set Completed for $InstallerId" }
    } else {
        Write-Verbose ("InstallerId {0} not yet expired; remaining seconds: {1:N0}. Skipping." -f $InstallerId, $NotificationTimeout)
    }
}

Write-Verbose "Cleanup completed."
Exit 0