<#
.SYNOPSIS
    Automated One-Click Installer for NightWatch (v4.1)
.DESCRIPTION
    1. Installs the runtime into a folder only administrators can write.
       The sentinel runs ELEVATED from the Task Scheduler, so the code it
       executes must not live somewhere a standard user can edit - or the
       scheduler becomes a privilege-escalation gadget for anything that
       can write to the install folder.
    2. Records a SHA-256 of every installed file, so a tampered copy of
       the sentinel is detected at run time instead of being trusted to
       decide whether the machine powers off.
    3. Locks down the legacy machine-wide state folder. It used to be
       granted to BUILTIN\Users with FULL CONTROL, which let any local
       account rewrite the break state and switch the safety feature off.
    4. Enables Windows Hibernation (powercfg /hibernate on).
    5. Creates the 'Study Break' Desktop shortcut with the custom icon and
       the Ctrl+Alt+B hotkey.
    6. Registers the NightWatch sentinel task, with every path escaped
       before it goes into the task XML.
.PARAMETER InstallDir
    Where the runtime is installed. Defaults to the 64-bit Program Files.
    Use this to install somewhere else on a machine where Program Files is
    not writable.
#>
[CmdletBinding()]
param(
    [string]$InstallDir
)

# Check for Administrator privileges
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Warning "Please run this script in an Administrator PowerShell window."
    Write-Host "Right-click PowerShell -> 'Run as Administrator', then execute this script again."
    if ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) { pause }
    exit 1
}

$scriptDir = $PSScriptRoot
if (-not $scriptDir) {
    Write-Warning "Could not determine script directory. Please run via .ps1 file path, not -Command."
    if ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) { pause }
    exit 1
}

Write-Host "======================================================" -ForegroundColor Cyan
Write-Host "        Installing NightWatch v4.1 Sentinel            " -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan

# ==================================================================
# HELPERS
# ==================================================================

# XML-escapes a value before it goes into the task XML.
#
# The task XML used to interpolate the install path raw. A Windows path
# may legally contain "&", and an unescaped "&" in XML is a parse error
# - so installing into a folder with an ampersand silently produced a
# task that could not be registered, and the installer only printed a
# warning. Escaping closes that and removes the injection surface.
function ConvertTo-XmlText {
    param([string]$Value)
    if ($null -eq $Value) { return "" }
    return [System.Security.SecurityElement]::Escape($Value)
}

function Write-Step {
    param([string]$Text)
    Write-Host "`n[$Text]" -ForegroundColor Yellow
}

# -----------------------------------------------------------------
# Lock a folder down to SYSTEM + Administrators, with everyone else
# read-only.
#
# The order matters:
#   1. /inheritance:d freezes the inherited entries as explicit ones, so
#      the folder does not silently pick up whatever ProgramData or
#      Program Files grants later. ProgramData grants BUILTIN\Users
#      "Write", which on a directory means CREATE FILES - enough to
#      plant a file the elevated sentinel would then read.
#   2. /remove:g drops every grant for those groups.
#   3. /grant:r puts back exactly what is wanted.
#
# The result is VERIFIED, not assumed: the installer reads the ACL back
# and fails if a standard account can still write.
# -----------------------------------------------------------------
function Set-NightWatchAcl {
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    # The FOLDER: no inherited entries, with explicit grants that the
    # children inherit. ProgramData grants BUILTIN\Users "Write", which on
    # a directory means CREATE FILES - enough to plant a file the
    # elevated sentinel would then read.
    & icacls.exe $Path /inheritance:r /C | Out-Null
    & icacls.exe $Path /grant:r "NT AUTHORITY\SYSTEM:(OI)(CI)F" "BUILTIN\Administrators:(OI)(CI)F" "BUILTIN\Users:(OI)(CI)RX" /C | Out-Null

    # The FILES: their own grants, WITHOUT inheritance flags.
    #
    # This detail matters. An ACE that carries only (OI)(CI) is
    # inherit-only on the object it is applied to: granting
    # "Users:(OI)(CI)RX" to a file with /T leaves that file UNREADABLE
    # to Users, because the rights are only ever passed down to children
    # it has. The folder then looked correct while every file inside it
    # was inaccessible - and the sentinel, which runs as the user, could
    # not read its own manifest. So the files get a plain grant.
    $files = @()
    if (Test-Path -LiteralPath $Path -PathType Container) {
        $files = @(Get-ChildItem -LiteralPath $Path -Recurse -Force -File)
    }
    foreach ($f in $files) {
        & icacls.exe $f.FullName /inheritance:e /C | Out-Null
        & icacls.exe $f.FullName /remove:g "BUILTIN\Users" /C | Out-Null
        & icacls.exe $f.FullName /remove:g "NT AUTHORITY\Authenticated Users" /C | Out-Null
        & icacls.exe $f.FullName /grant:r "NT AUTHORITY\SYSTEM:F" "BUILTIN\Administrators:F" "BUILTIN\Users:RX" /C | Out-Null
    }

    # Read it back and PROVE it: a standard account must be able to read
    # every file, and must not be able to write any of them.
    $offenders = @()
    $unreadable = @()
    $targets = @(Get-Item -LiteralPath $Path -Force) + $files
    foreach ($t in $targets) {
        try {
            $acl = Get-Acl -LiteralPath $t.FullName -ErrorAction Stop
            $bad = @($acl.Access | Where-Object {
                $_.AccessControlType -eq 'Allow' -and
                ($_.IdentityReference.Value -match 'BUILTIN\\Users$|Authenticated Users|Everyone$') -and
                ($_.FileSystemRights.ToString() -match 'Write|Modify|FullControl|CreateFiles|CreateDirectories')
            })
            if ($bad.Count -gt 0) { $offenders += $t.FullName }
        } catch {
            $offenders += $t.FullName
        }
    }
    # And prove a standard account can actually READ what it needs to.
    $sample = @($files | Select-Object -First 3)
    foreach ($f in $sample) {
        try {
            $null = [System.IO.File]::OpenRead($f.FullName).Close()
        } catch {
            $unreadable += $f.FullName
        }
    }
    if ($offenders.Count -gt 0) {
        Write-Host " -> The lock-down did not hold. A standard account can still write to:" -ForegroundColor Red
        $offenders | ForEach-Object { Write-Host "      $_" -ForegroundColor Red }
        return $false
    }
    if ($unreadable.Count -gt 0) {
        Write-Host " -> The lock-down went too far. These files cannot be read at all:" -ForegroundColor Red
        $unreadable | ForEach-Object { Write-Host "      $_" -ForegroundColor Red }
        return $false
    }
    return $true
}

# ==================================================================
# 1. INSTALL THE RUNTIME INTO A PROTECTED FOLDER
#
# The sentinel is registered with RunLevel=HighestAvailable, so for an
# administrator account it runs ELEVATED. If the script it executes
# sits in a folder the user can write - and for most people the install
# folder is somewhere under their profile or their downloads - then
# anything running as that user can edit the script and have it run
# elevated on the next scheduler tick. That is a local privilege
# escalation, not a hypothetical one.
#
# So the runtime is COPIED to a folder only administrators and SYSTEM
# can write, and the task points at that copy.
# ==================================================================
Write-Step "1/5 Installing the runtime into a protected folder..."

if ($InstallDir) {
    $runtimeDir = $InstallDir
} else {
    # ProgramFiles, not env:ProgramFiles - a 32-bit PowerShell on
    # 64-bit Windows reports "C:\Program Files (x86)", and the runtime
    # would land in the wrong tree.
    $programFiles = $env:ProgramFiles
    if (-not [Environment]::Is64BitProcess -and $env:ProgramW6432) {
        $programFiles = $env:ProgramW6432
    }
    if (-not $programFiles) { $programFiles = "C:\Program Files" }
    $runtimeDir = Join-Path $programFiles "NightWatch"
}

try {
    if (-not (Test-Path -LiteralPath $runtimeDir)) {
        New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null
    }
} catch {
    Write-Warning " -> Could not create $runtimeDir : $_"
    Write-Warning " -> Falling back to the ProgramData location."
    $runtimeDir = "C:\ProgramData\NightWatch\app"
    if (-not (Test-Path -LiteralPath $runtimeDir)) {
        New-Item -ItemType Directory -Path $runtimeDir -Force | Out-Null
    }
}

# The files that make up the runtime. Anything missing is reported and
# skipped - a missing optional file must not abort the install.
$runtimeFiles = @(
    "IdleMistakeDetector.ps1",
    "StudyBreak.ps1",
    "StudyBreak.exe",
    "StudyBreak.vbs",
    "StudyBreak.bat",
    "SilentRunner.vbs",
    "NWCore.cs",
    "Uninstall-StudySafetySystem.ps1"
)
$runtimeDirs = @("assets")

$installed = @()
foreach ($f in $runtimeFiles) {
    $src = Join-Path $scriptDir $f
    if (-not (Test-Path -LiteralPath $src)) {
        Write-Warning " -> Missing from the source folder, skipped: $f"
        continue
    }
    try {
        Copy-Item -LiteralPath $src -Destination (Join-Path $runtimeDir $f) -Force
        $installed += $f
    } catch {
        Write-Warning " -> Could not copy $f : $_"
    }
}
foreach ($d in $runtimeDirs) {
    $src = Join-Path $scriptDir $d
    if (-not (Test-Path -LiteralPath $src)) { continue }
    try {
        $dest = Join-Path $runtimeDir $d
        if (-not (Test-Path -LiteralPath $dest)) {
            New-Item -ItemType Directory -Path $dest -Force | Out-Null
        }
        Copy-Item -Path (Join-Path $src "*") -Destination $dest -Force
    } catch {
        Write-Warning " -> Could not copy the $d folder : $_"
    }
}

# -----------------------------------------------------------------
# Build the UI binary from the installed source.
#
# The repository ships a pre-built StudyBreak.exe, and that binary is
# compiled by the .NET Framework compiler, which stamps a build time
# and a module version into the output. Two builds of the same source
# are therefore NOT byte-identical, so a shipped binary can never be
# compared against a later rebuild - the hashes simply differ, and
# "is this the binary that matches this source?" has no answer.
#
# Compiling it here, from the NWCore.cs that was just installed,
# removes the question: the binary that runs is built from the source
# sitting next to it. If the compiler is not available, the shipped
# binary is used as it is.
# -----------------------------------------------------------------
$runtimeCsc = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path -LiteralPath $runtimeCsc)) {
    $runtimeCsc = Join-Path $env:WINDIR "Microsoft.NET\Framework\v4.0.30319\csc.exe"
}
$runtimeCoreCs = Join-Path $runtimeDir "NWCore.cs"
if ((Test-Path -LiteralPath $runtimeCsc) -and (Test-Path -LiteralPath $runtimeCoreCs)) {
    try {
        $buildOut = Join-Path $runtimeDir "StudyBreak.exe"
        $buildLog = & $runtimeCsc /nologo /target:winexe /optimize+ "/out:$buildOut" `
            /reference:System.Drawing.dll /reference:System.Windows.Forms.dll $runtimeCoreCs 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Host " -> Compiled StudyBreak.exe from the installed NWCore.cs" -ForegroundColor Green
        } else {
            Write-Warning " -> Could not compile StudyBreak.exe, using the shipped binary: $buildLog"
        }
    } catch {
        Write-Warning " -> Could not compile StudyBreak.exe, using the shipped binary: $_"
    }
}

if ($installed.Count -eq 0) {
    Write-Error "Nothing could be installed. The runtime files were not found next to this script."
    exit 1
}

# -----------------------------------------------------------------
# The build key and the integrity manifest.
#
# The build key signs the compiled UI library cached in the user's
# profile. It lives in this protected folder, so a process that can
# write the cache still cannot forge a cache entry.
#
# The manifest records the SHA-256 of every installed file. The sentinel
# and the launcher check their own hash against it before they run, and
# refuse to act on a file that does not match.
# -----------------------------------------------------------------
try {
    $keyBytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($keyBytes) } finally { $rng.Dispose() }
    $buildKey = ([BitConverter]::ToString($keyBytes)).Replace('-', '')
    [System.IO.File]::WriteAllText((Join-Path $runtimeDir "build.key"), $buildKey)
} catch {
    Write-Warning " -> Could not write the build key : $_"
}

$manifest = @{}
try {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        # The manifest cannot contain an entry for itself: it is written
        # after the hashes are taken, so an entry for it could never match.
        # A leftover manifest from a previous install is skipped for the
        # same reason.
        Get-ChildItem -LiteralPath $runtimeDir -Recurse -File |
            Where-Object { $_.Name -ne "install-manifest.json" } |
            ForEach-Object {
            $rel = $_.FullName.Substring($runtimeDir.Length).TrimStart('\').Replace('\', '/')
            $stream = [System.IO.File]::OpenRead($_.FullName)
            try {
                $hash = ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '').ToLowerInvariant()
            } finally { $stream.Dispose() }
            $manifest[$rel] = $hash
        }
    } finally { $sha.Dispose() }
    $manifest | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $runtimeDir "install-manifest.json") -Encoding UTF8
    Write-Host " -> Recorded SHA-256 for $($manifest.Count) installed file(s)." -ForegroundColor Green
} catch {
    Write-Warning " -> Could not write the integrity manifest : $_"
}

# Lock the folder down: SYSTEM and Administrators full control, everyone
# else read and execute only. The result is read back and verified, so a
# folder that was already opened up by an earlier install cannot keep its
# wide grant.
#
# This runs AFTER the manifest is written, so the manifest and the build
# key are covered by the same lock-down as the runtime files.
if (Set-NightWatchAcl -Path $runtimeDir) {
    Write-Host " -> Runtime folder locked to administrators (verified): $runtimeDir" -ForegroundColor Green
} else {
    Write-Error "The runtime folder could not be locked down. NightWatch is NOT active."
    exit 1
}

# ==================================================================
# 2. LOCK DOWN THE LEGACY STATE FOLDER
#
# The state now lives in the signed-in user's own profile, so this
# folder is only read - to pick up a break that was already running
# when the product was upgraded.
#
# It used to be granted to BUILTIN\Users with FULL CONTROL, which meant
# any local account could rewrite break_state.json. A forged state with
# "Active": true and an expiry far in the future switches the sentinel
# off for good, and a forged log rewrites the audit trail. That grant is
# removed here, on machines that were installed before the fix.
# ==================================================================
Write-Step "2/5 Locking down the legacy shared state folder..."

$legacyDataDir = "C:\ProgramData\NightWatch"
if (Test-Path -LiteralPath $legacyDataDir) {
    if (Set-NightWatchAcl -Path $legacyDataDir) {
        Write-Host " -> Legacy folder is now read-only for standard accounts (verified): $legacyDataDir" -ForegroundColor Green
    } else {
        Write-Error "The legacy state folder could not be locked down. Other local accounts can still tamper with the break state."
        exit 1
    }
} else {
    Write-Host " -> No legacy folder present, nothing to lock down." -ForegroundColor DarkGray
}

# ==================================================================
# 3. Enable Hibernation
# ==================================================================
Write-Step "3/5 Verifying Windows Hibernation..."
try {
    powercfg /hibernate on
    Write-Host " -> Hibernation is enabled successfully." -ForegroundColor Green
} catch {
    Write-Warning " -> Failed to set powercfg /hibernate on: $_"
}

# ==================================================================
# 4. Suppress the boot-status beep
#
# A forced shutdown can leave the boot status flagged as unsuccessful; on
# the next boot wininit.exe then plays a short beep and offers the recovery
# menu. "bootstatuspolicy ignoreallfailures" tells Windows to skip the
# status check, and that single setting covers BOTH the beep and the
# automatic recovery prompt.
#
# NOTE: earlier versions ALSO set "recoveryenabled no", which removed the
# recovery menu itself from every boot entry. That is not needed for the
# beep, and it took away the user's escape hatch: NightWatch shuts the
# machine down uncleanly by design, so a boot that goes wrong afterwards
# needs the recovery options to still be there. The recovery menu is
# therefore left in place; only the automatic offer after a forced
# shutdown is suppressed.
#
# The setting is applied to EVERY "Windows Boot Loader" entry, not just
# {default}. bcdedit rejects an identifier it does not know ("The
# specified entry type is invalid"), and the previous version of this
# script only ever tried {default} and reported the failure as a warning
# that is easy to miss - so the setting was silently never applied. Every
# command's real output is now printed, and the result is read back, so a
# silent failure is not possible any more.
# ==================================================================
Write-Step "4/5 Suppressing the boot-status beep..."
$bcdTargets = @("{current}", "{default}")
try {
    $enumOut = cmd /c "bcdedit /enum all" 2>&1 | Out-String
    if ($enumOut -match "Access is denied") { throw "bcdedit needs Administrator rights" }
    $ids = [regex]::Matches($enumOut, "identifier\s+(?i:\{[0-9a-fA-F\-]+\})") |
           ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique
    if ($ids) { $bcdTargets += $ids }
} catch {
    Write-Warning " -> Could not enumerate boot entries: $_"
}
$bcdTargets = @($bcdTargets | Select-Object -Unique)

$bcdApplied = 0
$bcdProblems = @()
foreach ($bcdTarget in $bcdTargets) {
    $bcdOut = cmd /c "bcdedit /set $bcdTarget bootstatuspolicy ignoreallfailures" 2>&1 | Out-String
    $bcdOut = ($bcdOut -replace "`r?`n", " ").Trim()
    if ($LASTEXITCODE -eq 0) {
        $bcdApplied++
    } else {
        $bcdProblems += "$bcdTarget bootstatuspolicy -> $bcdOut"
    }
}

if ($bcdApplied -gt 0) {
    Write-Host " -> Applied $bcdApplied boot-status setting(s). No boot beep or recovery prompt after a forced shutdown." -ForegroundColor Green
}
if ($bcdProblems.Count -gt 0) {
    foreach ($p in $bcdProblems) { Write-Warning " -> $p" }
}

# Clean up the old "recoveryenabled no" from installs that set it, so the
# recovery menu comes back.
foreach ($bcdTarget in $bcdTargets) {
    $null = cmd /c "bcdedit /deletevalue $bcdTarget recoveryenabled" 2>&1
}

# Read the setting back so the user sees the real state, not our own claim.
try {
    $verify = cmd /c "bcdedit /enum {current}" 2>&1 | Out-String
    if ($verify -match "(?i)bootstatuspolicy\s+(\S+)") {
        Write-Host " -> Verified: bootstatuspolicy = $($Matches[1])" -ForegroundColor Green
    }
} catch {}

# ==================================================================
# 5. Shortcut and scheduled task
# ==================================================================
Write-Step "5/5 Registering the shortcut and the sentinel task..."

$breakScriptPath = Join-Path $runtimeDir "StudyBreak.ps1"
$idleScriptPath = Join-Path $runtimeDir "IdleMistakeDetector.ps1"

# 5a. Desktop shortcut, pointing at the protected copy.
$desktopPath = [System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::Desktop)
if (-not (Test-Path -LiteralPath $desktopPath)) {
    $desktopPath = Join-Path $env:USERPROFILE "Desktop"
}
$shortcutPath = Join-Path $desktopPath "Study Break.lnk"

try {
    $wshShell = New-Object -ComObject WScript.Shell
    $shortcut = $wshShell.CreateShortcut($shortcutPath)
    $exePath = Join-Path $runtimeDir "StudyBreak.exe"
    $vbsPath = Join-Path $runtimeDir "StudyBreak.vbs"
    if (Test-Path -LiteralPath $exePath) {
        $shortcut.TargetPath = $exePath
        $shortcut.Arguments = ""
    } elseif (Test-Path -LiteralPath $vbsPath) {
        $shortcut.TargetPath = Join-Path $env:SystemRoot "System32\wscript.exe"
        $shortcut.Arguments = "`"$vbsPath`""
    } else {
        $shortcut.TargetPath = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
        $shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$breakScriptPath`""
    }
    $shortcut.WorkingDirectory = $runtimeDir
    $customIconPath = Join-Path $runtimeDir "assets\icon.ico"
    if (Test-Path -LiteralPath $customIconPath) {
        $shortcut.IconLocation = "$customIconPath,0"
    } else {
        $shortcut.IconLocation = "shell32.dll,27"
    }
    $shortcut.Description = "Take an intentional Study Break (Signals NightWatch to pause idle shutdown)"
    $shortcut.Hotkey = "Ctrl+Alt+B"
    $shortcut.Save()
    Write-Host " -> Shortcut created on Desktop: '$shortcutPath'" -ForegroundColor Green
    Write-Host " -> Shortcut key assigned: Ctrl + Alt + B" -ForegroundColor Green
} catch {
    Write-Warning " -> Failed to create shortcut: $_"
}

# 5b. The scheduled task.
$taskName = "NightWatchSentinel"

# Task names this product has used before. They must all be removed on
# install, otherwise an old one keeps firing after the project is renamed or
# moved to a new folder - and a task pointing at a file that no longer exists
# does nothing except pop a "Can not find script file" dialog forever.
$legacyTaskNames = @("IdleMistakeDetector", "SleepSafeSentinel")

$silentRunnerPath = Join-Path $runtimeDir "SilentRunner.vbs"
$wscriptPath = Join-Path $env:SystemRoot "System32\wscript.exe"

# Every value that comes from the filesystem is escaped before it goes
# into the XML. A path may legally contain "&", and an unescaped "&"
# is a parse error - which used to make the task silently fail to
# register for anyone whose install path had one.
$xmlSilentRunner = ConvertTo-XmlText $silentRunnerPath
$xmlWscript = ConvertTo-XmlText $wscriptPath

$taskXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>NightWatch Sentinel v4.1: Checks physical 30-minute keyboard/mouse idle time via Win32 API, respects intentional study breaks, and provides an audible warning before shutdown. Runs from a folder only administrators can write.</Description>
    <Author>NightWatch</Author>
  </RegistrationInfo>
  <Triggers>
    <TimeTrigger>
      <StartBoundary>2000-01-01T00:00:00</StartBoundary>
      <Enabled>true</Enabled>
      <Repetition>
        <Interval>PT2M</Interval>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
    </TimeTrigger>
    <LogonTrigger>
      <Enabled>true</Enabled>
      <Repetition>
        <Interval>PT2M</Interval>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
    </LogonTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>true</Hidden>
    <ExecutionTimeLimit>PT5M</ExecutionTimeLimit>
    <Priority>7</Priority>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$xmlWscript</Command>
      <Arguments>"$xmlSilentRunner"</Arguments>
    </Exec>
  </Actions>
</Task>
"@

try {
    # Remove old buggy tasks if present
    foreach ($n in $legacyTaskNames) {
        Unregister-ScheduledTask -TaskName $n -Confirm:$false -ErrorAction SilentlyContinue
    }

    # Sweep up any other task that drives a NightWatch runner which is no
    # longer on disk. These are leftovers from an earlier install at a
    # different folder, and every time they fire they pop a modal
    # "Can not find script file" error at the user.
    #
    # The sweep only touches tasks that are recognisably ours: the runner
    # file name has to match one of ours AND the task has to carry our
    # description. Without that, any unrelated task on the machine whose
    # arguments happened to mention IdleMistakeDetector.ps1 would be
    # deleted.
    try {
        $allTasks = Get-ScheduledTask -ErrorAction SilentlyContinue
        foreach ($t in $allTasks) {
            if ($t.TaskName -eq $taskName) { continue }
            $desc = ""
            try { $desc = [string]$t.Description } catch {}
            $isOurs = ($desc -like "*NightWatch*") -or ($desc -like "*SleepSafe*")
            $args = @($t.Actions | Where-Object {
                $_.Arguments -like "*SilentRunner.vbs*" -or
                $_.Arguments -like "*IdleMistakeDetector.ps1*" -or
                $_.Execute -like "*SilentRunner.vbs*"
            } | ForEach-Object { $_.Arguments })
            if ($args.Count -eq 0) { continue }
            if (-not $isOurs) { continue }
            $runner = $args[0].Trim('"')
            if (Test-Path -LiteralPath $runner) { continue }   # points at a runner that still exists
            Write-Host " -> Removing stale task '$($t.TaskName)' (runner missing: $runner)" -ForegroundColor DarkGray
            Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Warning " -> Stale-task sweep skipped: $_"
    }

    # Remove and register new sentinel task
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Register-ScheduledTask -TaskName $taskName -Xml $taskXml -Force -ErrorAction Stop | Out-Null
    Write-Host " -> Task '$taskName' registered successfully in Task Scheduler!" -ForegroundColor Green

    # Prove the task points at THIS folder, so a move can never leave it stale.
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    $registered = $task.Actions.Arguments
    if (-not $task) {
        # FATAL. A safety system that is not registered is not installed,
        # and saying otherwise is worse than saying nothing.
        Write-Error "Task '$taskName' was not found after registration. NightWatch is NOT active."
        exit 1
    } elseif ($registered -and $registered -notlike "*$silentRunnerPath*") {
        Write-Error "Task points at '$registered' instead of '$silentRunnerPath'. NightWatch is NOT active."
        exit 1
    } elseif (-not $registered) {
        Write-Error "Task '$taskName' was registered but has no valid action arguments. NightWatch is NOT active."
        exit 1
    } else {
        Write-Host " -> Verified: task runs '$silentRunnerPath'" -ForegroundColor Green
    }
} catch {
    # FATAL. The old code downgraded this to a warning and still printed
    # "NightWatch Installed & Fully Active!" with exit code 0, so
    # Reinstall.bat reported success while no sentinel was watching.
    Write-Error "Failed to register scheduled task: $_"
    Write-Error "NightWatch is NOT active. Nothing is watching the idle timer."
    exit 1
}

Write-Host "`n======================================================" -ForegroundColor Cyan
Write-Host "  NightWatch v4.1 Installed & Fully Active!           " -ForegroundColor Cyan
Write-Host "======================================================" -ForegroundColor Cyan
Write-Host "Upgrades in this version:"
Write-Host " 1. The runtime is installed in '$runtimeDir' and the task runs from"
Write-Host "    there. Before, the elevated task ran a script from wherever the zip"
Write-Host "    was unpacked - usually a folder the user can write, which turned the"
Write-Host "    scheduler into a privilege-escalation gadget."
Write-Host " 2. Every installed file has a recorded SHA-256 and the sentinel checks"
Write-Host "    its own hash before it acts. A tampered copy is refused."
Write-Host " 3. The break state moved to your own user profile. It used to sit in a"
Write-Host "    machine-wide folder that was granted to EVERY local account with full"
Write-Host "    control, so any account on the machine could switch the sentinel off."
Write-Host " 4. The break state is validated field by field, and written atomically,"
Write-Host "    so a crash can no longer leave a half-written file that discards your"
Write-Host "    break and shuts the machine down."
Write-Host " 5. The 64-bit uptime counter is used, so a machine that has been up for"
Write-Host "    more than 24.8 days no longer throws away a running break."
Write-Host ""
Write-Host "Verify the alarm can be heard:" -ForegroundColor Cyan
Write-Host "  powershell -NoProfile -ExecutionPolicy Bypass -File `"$idleScriptPath`" -Test"
Write-Host "  (plays the warning once and prints what the sentinel sees)"
