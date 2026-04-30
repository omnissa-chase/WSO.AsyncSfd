# Wso.AsyncSfd

Asynchronous application-install supervisor for the **Omnissa Workspace ONE (AirWatch)** management platform.

During device onboarding, Workspace ONE UEM waits synchronously for every app install to finish before proceeding. Long-running installers (Office, Visual Studio, large LOB apps) frequently cause onboarding to time out and fail. **AsyncSfd** breaks that deadlock:

- When onboarding is in progress, `AsyncSfd.cmd` launches the real installer in a **detached background process** and immediately returns `0` to UEM.
- UEM detects success via a **registry-based OR detection rule** and continues onboarding.
- `AsyncSfd.ps1` supervises the background install, writes live status to the registry, and enforces a configurable timeout.
- `AsyncSfd_Monitor.ps1` runs as a scheduled task and sweeps for installs that exceeded their timeout, marking them `TIMED_OUT` so they are not left in a permanent `IN_PROGRESS` state.

---

## Repository layout

```
Wso.AsyncSfd/
├── Install.ps1           # Manifest-driven installer (deploys all files + scheduled task)
├── setup.manifest        # JSON installation manifest consumed by Install.ps1
└── AsyncSfd/
    ├── AsyncSfd.cmd      # Entry point called by UEM as the "installer"
    ├── AsyncSfd.ps1      # Background install supervisor
    └── AsyncSfd_Monitor.ps1  # Scheduled-task monitor / timeout enforcer
```

---

## How it works

### 1. UEM calls `AsyncSfd.cmd`

`AsyncSfd.cmd` is configured as the UEM application installer command:

```
..\AsyncSfd.cmd  Id:Office  setup.exe  /configure  config.xml
```

| Argument | Description |
|---|---|
| `Id:NAME` | Logical app identifier. Written to the registry for tracking. |
| `Exe` | Executable to run (resolved relative to the app's deployment cache directory). |
| `[args…]` | Remaining arguments passed verbatim to the executable. |

**Decision logic inside the `.cmd`:**

```
Is HKLM:\SOFTWARE\AIRWATCH\Onboarding Detail = "NOT_APPLICABLE"?
│
├── NO  (not onboarding) ──► Run installer synchronously, return its exit code.
│
└── YES (onboarding)     ──► Detach AsyncSfd.ps1 in a new process, return 0 immediately.
```

### 2. `AsyncSfd.ps1` supervises the installer

The background supervisor:

1. Resolves the executable and argument string from the command line.
2. Changes to the app deployment cache directory.
3. Calls `Start-CustomProcess`, which:
   - Creates `HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd\<AppId>` with metadata:
     | Value | Description |
     |---|---|
     | `Status` | `IN_PROGRESS` → `COMPLETED` / `TIMED_OUT` / `ERROR` |
     | `ExitCode` | Child process exit code (`1460` on timeout) |
     | `CreatedAt` | ISO-8601 start timestamp |
     | `TimeoutAt` | ISO-8601 deadline (start + timeout minutes) |
     | `Completed` | ISO-8601 finish timestamp |
     | `PID` | Child process ID (cleared on finish) |
     | `Filepath` | Resolved full path of the executable |
   - Polls until the process exits or the deadline is reached.
   - On timeout: tries `CloseMainWindow()`, escalates to `Kill()`, writes `TIMED_OUT` / exit code `1460`.
4. Logs all activity to `AsyncSfd.log` alongside the script.

### 3. `AsyncSfd_Monitor.ps1` cleans up stale records

This script is executed by a scheduled task (registered by the installer) at startup and every 5 minutes. It:

1. Enumerates all sub-keys under `HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd`.
2. Filters for records with `Status = IN_PROGRESS`.
3. Parses `TimeoutAt`; if the deadline has passed it writes:
   - `Status = TIMED_OUT`
   - `ExitCode = 1460`
   - `Completed = <now>`

This guards against cases where `AsyncSfd.ps1` itself is killed before it can clean up.

---

## Installation

### Prerequisites

| Requirement | Version |
|---|---|
| Windows PowerShell | 5.1 |
| Rights | Local administrator / SYSTEM |
| Platform | Workspace ONE UEM enrolled Windows device |

### Deploy via UEM

Package the contents of this repository as a UEM Win32 application:

| UEM field | Value |
|---|---|
| **Install command** | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install.ps1` |
| **Install context** | Device |
| **Detection rule** | Registry — `HKLM\Software\AirWatch\Extensions\AsyncSFD` → `InstalledVersion` exists |

### Manual installation (testing)

```powershell
# Run elevated
cd C:\path\to\Wso.AsyncSfd
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install.ps1

# Re-install / overwrite existing
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install.ps1 -Force

# Dry-run (shows what would happen, does not write anything)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install.ps1 -WhatIf

# Suppress verbose output
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install.ps1 -UseLogLevel Warn
```

### What `Install.ps1` does

Driven entirely by `setup.manifest`, the installer:

1. **Copies files** to their destination directories (creating them if needed).
2. **Registers the monitor scheduled task** (`\AirWatch MDM\AsyncSfd Monitor`) under SYSTEM — triggers at startup and repeats every 5 minutes.
3. **Writes registry keys** tracking the installed version and install location under `HKLM:\Software\AirWatch\Extensions\AsyncSFD`.

Install activity is logged to `Installer.log` in the same directory as `Install.ps1`.

---

## setup.manifest reference

`setup.manifest` is a JSON file that describes what the installer should do. Each module has a `Manifest` array of ordered steps.

### Supported manifest actions

#### `CopyFiles` / `MoveFiles` / `RemoveFiles`

```jsonc
{
  "CopyFiles": [
    { "From": ".\\AsyncSfd\\AsyncSfd.ps1", "Destination": "$InstallLocation" }
  ]
}
```

`$InstallLocation`, `$AppCacheLocation`, and any other string property on the module object are resolved as tokens.

#### `CreateTask`

```jsonc
{
  "CreateTask": {
    "Name":         "AsyncSfd Monitor",
    "Path":         "\\AirWatch MDM\\",
    "PSFile":       "$InstallLocation\\AsyncSfd_Monitor.ps1",
    "TriggerType":  "AtStartup,Repetition",
    "TaskInterval": 5,
    "AutoStart":    false
  }
}
```

| Field | Description |
|---|---|
| `Name` | Scheduled task display name |
| `Path` | Task Scheduler folder path |
| `PSFile` | PowerShell script to execute (mutually exclusive with `PSCommand`) |
| `PSCommand` | Inline PowerShell command string |
| `TriggerType` | Comma-separated: `AtStartup`, `AtLogon`, `Repetition` |
| `TaskInterval` | Repetition interval in minutes (default `15`) |
| `AutoStart` | Start the task immediately after registration (`true`/`false`) |

#### `CreateRegKeys`

```jsonc
{
  "CreateRegKeys": {
    "Path": "HKLM:\\Software\\AirWatch\\Extensions\\AsyncSFD",
    "Keys": [
      { "MyValue": "SomeData" }
    ]
  }
}
```

#### `CreatePath` / `CreatePaths`

```jsonc
{
  "CreatePath": {
    "Path":    "C:\\ProgramData\\AirWatch",
    "Folders": [ "Logs", "Cache" ]
  }
}
```

#### `HidePaths`

```jsonc
{
  "HidePaths": {
    "Paths": [ "C:\\ProgramData\\AirWatch\\Extensions\\AsyncInstaller" ]
  }
}
```

---

## Registry reference

### Installer tracking

| Key | Description |
|---|---|
| `HKLM:\Software\AirWatch\Extensions` | Root key; holds `CurrentlyInstalled` aggregate list |
| `HKLM:\Software\AirWatch\Extensions\AsyncSFD` | Module key; holds `InstalledVersion`, `InstallLocation` |

### AsyncSfd run-time

| Key | Description |
|---|---|
| `HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd\<AppId>` | Per-install tracking record |
| `…\Status` | `IN_PROGRESS` / `COMPLETED` / `TIMED_OUT` / `ERROR` |
| `…\ExitCode` | Child-process exit code (`1460` = timeout) |
| `…\CreatedAt` | ISO-8601 start time |
| `…\TimeoutAt` | ISO-8601 deadline |
| `…\Completed` | ISO-8601 finish time |
| `…\PID` | Child PID (cleared after finish) |

### UEM detection rule (OR logic)

Configure a **registry detection rule** in UEM that considers the app installed when **either** of the following is true:

| Rule | Path | Value | Condition |
|---|---|---|---|
| Sync success | `HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd\<AppId>` | `Status` | `= COMPLETED` |
| Async handoff | `HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd\<AppId>` | `Status` | `= IN_PROGRESS` |

---

## Scheduled task

| Property | Value |
|---|---|
| Name | `AsyncSfd Monitor` |
| Path | `\AirWatch MDM\` |
| Principal | `SYSTEM` / Highest privileges |
| Triggers | At startup + every 5 minutes |
| Settings | Hidden, start-when-available, restart on failure (×3), ignore new instances |

---

## Logging

| File | Location | Written by |
|---|---|---|
| `Installer.log` | Same directory as `Install.ps1` | `Install.ps1` |
| `AsyncSfd.log` | `$InstallLocation\AsyncSfd.log` | `AsyncSfd.ps1` |

---

## License

Internal tooling — © Chase Bradley. All rights reserved.
