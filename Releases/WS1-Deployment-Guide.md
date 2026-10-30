# Workspace ONE UEM — Deployment Guide
## Wso.AsyncSfd v26.3.5

---

## Overview

**AsyncSfd** is a transparent async wrapper for Workspace ONE UEM app deployments. It solves the problem of long-running installers timing out during device onboarding by immediately returning success to UEM while the real installer continues running in the background.

### How it fits into your existing UEM apps

`AsyncSfd.cmd` is deployed once to the **AppDeploymentCache root** and reused by every application that needs it. To wrap an existing app you make **two small changes** to that app's UEM entry — swap the install command and add one extra OR detection rule. Your original detection rule stays untouched.

```
BEFORE:  setup.exe /configure config.xml
AFTER:   ..\AsyncSfd.cmd  Id:MyAppName  setup.exe  /configure  config.xml
```

During normal (non-onboarding) use, `..\AsyncSfd.cmd` passes straight through and runs the installer synchronously — behaviour is identical to before. During onboarding it detaches the installer to the background and returns `0` immediately so UEM can keep going.

---

## 1. Package the application

Before uploading to UEM, zip the repository contents so the layout is preserved exactly as shown below. **The `Install.ps1` and `setup.manifest` must be at the root of the zip; the `AsyncSfd\` sub-folder must be present.**

```
AsyncSfd-26.3.5.zip
├── Install.ps1
├── Uninstall.ps1
├── setup.manifest
└── AsyncSfd\
    ├── AsyncSfd.cmd
    ├── AsyncSfd.ps1
    └── AsyncSfd_Monitor.ps1
```

> **Tip:** From the repo root, run the following to produce a clean zip:
> ```powershell
> $out = ".\releases\AsyncSfd-26.3.5.zip"
> $include = @("Install.ps1","Uninstall.ps1","setup.manifest","AsyncSfd")
> Compress-Archive -Path $include -DestinationPath $out -Force
> ```

---

## 2. Create the Win32 app in the UEM console

Navigate to **Resources → Apps → Native → Add Application → Windows**.

### 2a. App Details

| Field | Value |
|---|---|
| **Name** | AsyncSfd |
| **Version** | 26.3.5 |
| **Supported OS** | Windows 10 / 11 |
| **Category** | *(your org standard — e.g. IT Utilities)* |
| **Deployment Type** | Win32 (zip / Intelligent Hub) |
| **Upload file** | `AsyncSfd-26.3.5.zip` |

---

### 2b. Install / Uninstall commands

| Field | Value |
|---|---|
| **Install command** | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File Install.ps1` |
| **Uninstall command** | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File Uninstall.ps1` |
| **Install context** | **Device** |
| **Maximum runtime (minutes)** | `30` |
| **Restart required** | No |

> `Uninstall.ps1` is included in the package zip. It removes all deployed files, the scheduled task, and all registry keys. See [Uninstall.ps1](../Uninstall.ps1) for details.

---

### 2c. Detection Rules

Select **"Use a custom script or rule"** and add **one** registry rule:

| Setting | Value |
|---|---|
| **Rule type** | Registry |
| **Key path** | `HKLM\Software\AirWatch\Extensions\AsyncSFD` |
| **Value name** | `InstalledVersion` |
| **Value type** | String |
| **Operator** | Equals |
| **Value** | `26.3.5` |

> This matches the version written by `Install.ps1` at the end of a successful run
> (`Version` **26.3** + `.` + `Build` **5** → `26.3.5`).
>
> To detect *any installed version* (e.g. for dependency checks), change the operator
> to **"Exists"** and leave the value blank.

---

### 2d. Requirements

| Setting | Value |
|---|---|
| **Minimum OS** | Windows 10 1903 (Build 18362) |
| **Architecture** | 32-bit + 64-bit |
| **Disk space** | 5 MB |
| **RAM** | 512 MB |

No additional requirement scripts are needed.

---

### 2e. Assignment

| Setting | Recommended value |
|---|---|
| **Assignment type** | Auto |
| **App delivery method** | On demand *(or Auto if pre-staging during onboarding)* |
| **Install priority** | High |
| **Smart group** | *(your target device group)* |

> **Onboarding use-case:** If this is being deployed as part of the onboarding sequence,
> assign it with **Auto** delivery and place it early in the dependency chain so the
> `AsyncSfd Monitor` scheduled task is registered before any app that uses `..\AsyncSfd.cmd`.

---

## 3. Wrapping an existing UEM application with AsyncSfd

### 3a. Prerequisite

Add **AsyncSfd** as a **dependency** on every app that uses the wrapper. UEM will ensure AsyncSfd is installed first.

`Your App` → **depends on** → `AsyncSfd`

### 3b. Update the install command

In the target app's UEM entry, prepend `..\AsyncSfd.cmd  Id:APPFRIENDLYNAME` to the existing install command:

| | Example |
|---|---|
| **Before** | `setup.exe /configure config.xml` |
| **After** | `..\AsyncSfd.cmd  Id:Office365  setup.exe  /configure  config.xml` |

`APPFRIENDLYNAME` becomes the registry sub-key used for async status tracking. Use a short, unique, no-spaces name (e.g. `Office365`, `AdobeAcrobat`, `CompanyVPN`).

> `AsyncSfd.cmd` is deployed to the **AppDeploymentCache root** — one folder above each app's own cache subfolder. UEM sets the working directory to the app's subfolder, so the call always uses `..\ ` to reach it.

### 3c. Add the OR detection rule

Keep your **existing** detection rule exactly as-is and add a **second rule** joined with **OR**:

| Setting | Value |
|---|---|
| **Rule type** | Registry |
| **Key path** | `HKEY_LOCAL_MACHINE\SOFTWARE\AIRWATCH\Extensions\AsyncSfd\APPFRIENDLYNAME` |
| **Value name** | `Status` |
| **Value type** | String |
| **Operator** | Equals |
| **Value** | `IN_PROGRESS` |

Replace `APPFRIENDLYNAME` with the same identifier used in the install command (e.g. `Office365`).

**Why this works:**

```
During onboarding:
  ..\AsyncSfd.cmd exits 0 immediately
  Registry Status = IN_PROGRESS  ──► OR rule = TRUE  ──► UEM marks app installed ✔
  (real installer finishes in background; Status later becomes COMPLETED)

After onboarding / sync:
  ..\AsyncSfd.cmd runs installer synchronously
  Original detection rule fires as normal  ──► UEM marks app installed ✔
```

---

## 4. Verify a successful AsyncSfd deployment

After the AsyncSfd package is pushed to a device, confirm from an elevated PowerShell prompt:

```powershell
# 1. Check installed version
Get-ItemProperty 'HKLM:\Software\AirWatch\Extensions\AsyncSFD' |
    Select-Object InstalledVersion, InstallLocation
# InstalledVersion : 26.3.5
# InstallLocation  : C:\ProgramData\AirWatch\Extensions\AsyncInstaller

# 2. Confirm files
Test-Path 'C:\ProgramData\AirWatch\Extensions\AsyncInstaller\AsyncSfd.ps1'
Test-Path 'C:\ProgramData\AirWatch\Extensions\AsyncInstaller\AsyncSfd_Monitor.ps1'
Test-Path 'C:\ProgramData\AirWatchMDM\AppDeploymentCache\AsyncSfd.cmd'

# 3. Confirm scheduled task
Get-ScheduledTask -TaskPath '\AirWatch MDM\' -TaskName 'AsyncSfd Monitor' |
    Select-Object TaskName, State
# State : Ready
```

To inspect the live status of a wrapped app install:

```powershell
# Replace 'Office365' with your APPFRIENDLYNAME
Get-ItemProperty 'HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd\Office365' |
    Select-Object Status, ExitCode, CreatedAt, TimeoutAt, Completed
```

---

## 5. Force re-install / upgrade

To push an updated version:

1. Increment `Version` and/or `Build` in `setup.manifest`.
2. Update the **detection rule value** in UEM (`InstalledVersion` equals) to match the new version string.
3. Re-package and upload the new zip.
4. UEM detects the mismatch and re-runs the installer automatically.

To force a re-install on a single device without changing the version, remove the version value and trigger a device sync from UEM:

```powershell
Remove-ItemProperty -Path 'HKLM:\Software\AirWatch\Extensions\AsyncSFD' -Name 'InstalledVersion' -Force
```

---

## 6. Uninstall

`Uninstall.ps1` (included in the package zip) handles full cleanup. The UEM uninstall command calls it automatically when the app is removed via the console.

To run manually on a device (elevated):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File Uninstall.ps1
```

See [Uninstall.ps1](../Uninstall.ps1) for the full list of what is removed.

```powershell
# Remove installed files
Remove-Item "C:\ProgramData\AirWatch\Extensions\AsyncInstaller" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "C:\ProgramData\AirWatchMDM\AppDeploymentCache\AsyncSfd.cmd" -Force -ErrorAction SilentlyContinue

# Remove scheduled task
Unregister-ScheduledTask -TaskPath "\AirWatch MDM\" -TaskName "AsyncSfd Monitor" -Confirm:$false -ErrorAction SilentlyContinue

# Remove registry keys
Remove-Item "HKLM:\Software\AirWatch\Extensions\AsyncSFD" -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item "HKLM:\SOFTWARE\AIRWATCH\Extensions\AsyncSfd"  -Recurse -Force -ErrorAction SilentlyContinue
```
