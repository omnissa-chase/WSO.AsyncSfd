
@echo off

echo [INFO] Starting 
setlocal EnableExtensions
echo [INFO] EnableExtensions 
REM ============================================
REM SETTINGS (adjust as needed)
REM ============================================
set "ONBOARDING_VALUE=NOT_APPLICABLE"  
set "CURRENT_DIR=%CD%"

REM ============================================
REM USAGE / ARGUMENTS
REM Expect:  Id:NAME  Exe  [rest...]
REM Example: Id:Office setup.exe %AppCacheDir%\config.xml
REM ============================================
echo [INFO] Checking Id 
if "%~1"=="" (
  echo Usage: %~nx0 Id:NAME Exe [args...] 
  exit /b 2
)

echo [INFO] Id is %1 
set "ID=%1"
shift /1

if "%~1"=="" (
  echo Missing Exe argument. 
  exit /b 2
)
set "EXE=%1"
shift /1

REM Build one single string from the remaining tokens, preserving their quotes
set "ARGSTRING="
:collect
if "%1"=="" goto after_collect
set "ARGSTRING=%ARGSTRING% %1"
shift /1
goto collect

:after_collect
if defined ARGSTRING set "ARGSTRING=%ARGSTRING:~1%"

REM ============================================
REM REGISTRY CHECK: is device currently onboarding?
REM   We test if Detail contains the literal string: "IN_PROGRESS"
REM   (with quotes in the value, per your earlier pattern).
REM ============================================
echo [INFO] Performing ONBOARDING reg key check  
C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
  "$key = Get-ItemProperty -Path 'HKLM:\SOFTWARE\AIRWATCH\Onboarding' -ErrorAction SilentlyContinue | Select-Object -Property Detail -ExpandProperty Detail -ErrorAction SilentlyContinue;" ^
  "if ($null -ne $key -and $key -like ('*' + '\"' + '%ONBOARDING_VALUE%' + '\"' + '*')) { exit 0 } else { exit 1 }"

if errorlevel 1 (
  REM ==========================================
  REM NOT ONBOARDING -> run synchronously like UEM
  REM Return the EXE's exit code.
  REM ==========================================
  echo [INFO] Onboarding not detected. Running synchronously: %EXE% %ARGSTRING%  
  REM Use CALL so control returns here; keep original quoting on %EXE%.
  cd "%CURRENT_DIR%"
  call %EXE% %ARGSTRING%
  set "rc=%ERRORLEVEL%"

  echo [INFO] EXE exit code: %rc%  
  exit /b %rc%
) else (
  REM ==========================================
  REM ONBOARDING -> launch async supervisor and exit 0 immediately
  REM This lets UEM “succeed” via your OR registry detection.
  REM ==========================================
  echo [INFO] Onboarding detected. Launching async supervisor and exiting 0...  
  
  set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"

  powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
	  "$psi = New-Object System.Diagnostics.ProcessStartInfo; " ^
	  "$psi.FileName  = '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe'; " ^
	  "$scriptPath    = 'C:\ProgramData\AirWatch\Extensions\AsyncInstaller\AsyncSfd.ps1'; " ^
	  "$appId         = $env:ID; " ^
	  "$command       = '%EXE%';" ^
	  "$arg			  = '%ARGSTRING%';"^
	  "$command  	  = $command + ' ' + $arg;"^
	  "$cacheDir      = '%CURRENT_DIR%';" ^
	  "$cmdArgs = '-NoProfile -ExecutionPolicy Bypass -File ' + $scriptPath + ' -AppId ' + $appId + ' -Command \"' + $command + '\" -AppCacheDirectory ' + $cacheDir;" ^
	  "$psi.Arguments       = $cmdArgs;" ^
	  "$psi.UseShellExecute = $true; " ^
	  "$psi.CreateNoWindow  = $true; " ^
	  "$psi.WorkingDirectory = $cacheDir;" ^
	  "[void]([System.Diagnostics.Process]::Start($psi));"

     
  echo [INFO] Launched new powershell window.  Exiting...  
  exit /b 0
)

endlocal
