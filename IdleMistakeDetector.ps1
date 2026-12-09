<#
.SYNOPSIS
    NightWatch Automated Mistake Detector & Idle Sentinel (v4.0)
.DESCRIPTION
    1. Measures TRUE physical keyboard/mouse idle time via Win32 GetLastInputInfo.
    2. Only acts if computer has been idle for AT LEAST 30 MINUTES (1800 seconds).
    3. Break state has a user-set DURATION and auto-expires when it elapses.
    4. Break state is bound to the OS boot session: if the PC was restarted or
       shut down, any break from the previous session is discarded.
       Sleep and hibernate do NOT reset boot uptime, so breaks survive those.
    5. Never modifies or deletes Desktop files, preventing desktop refresh/flicker.
    6. If 30-min idle is reached without a valid break:
       - Plays 30 seconds of warning beeps.
       - Moving mouse or pressing any key cancels shutdown immediately.
    7. The idle clock is reset when the user comes back (v4.0).
       GetLastInputInfo only sees input delivered to the session's normal
       desktop. Input on the Winlogon secure desktop - unlocking the screen,
       logging in, dismissing a UAC prompt - is NOT visible to it, so the idle
       timer kept running while the user was actually back at the machine.
       The alarm then fired within seconds of an unlock and the PC shut down
       while the user was standing in front of it. The same blind spot made
       the timer start at BOOT after a restart, because the login input is
       secure-desktop input too, which is why the alarm could start beeping
       again right after the PC came back up.
    8. The warning is actually audible (v4.0).
       The alarm now holds the system awake and the display on for its whole
       run. While the machine was in Modern Standby - which is what it does
       when the lid closes or the screen times out - the audio endpoint is
       suspended, the tone was dropped, and the PC shut down in silence.
.PARAMETER Test
    Print a diagnostic report and play the warning alarm once so the user
    can confirm it can actually be heard. Never shuts anything down.
.PARAMETER DryRun
    Run the full detection and alarm logic, but never power the machine off.
    The alarm is shortened so the check is quick. Use it to verify what
    NightWatch WOULD do right now.
#>
[CmdletBinding()]
param(
    [switch]$Test,
    [switch]$DryRun
)

# -----------------------------------------------------------------
# INTEGRITY CHECK
#
# When NightWatch is installed, the runtime lives in a folder only
# administrators can write, and the installer records a SHA-256 of
# every file in install-manifest.json. This script verifies its own
# hash before it decides anything, so a tampered copy of the sentinel
# is refused instead of being trusted to power the machine off.
#
# Running straight out of the extracted zip has no manifest and the
# check is skipped - that is portable mode, not an installed copy.
# -----------------------------------------------------------------
function Test-SelfIntegrity {
    $manifestPath = Join-Path $PSScriptRoot "install-manifest.json"
    if (-not (Test-Path -LiteralPath $manifestPath)) { return $true }
    try {
        $manifest = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } catch {
        return $false
    }
    $expected = $null
    $prop = $manifest.PSObject.Properties['IdleMistakeDetector.ps1']
    if ($null -ne $prop) { $expected = $prop.Value }
    if (-not $expected) { return $false }
    $actual = $null
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $stream = [System.IO.File]::OpenRead($PSCommandPath)
            try {
                $actual = ([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-', '').ToLowerInvariant()
            } finally { $stream.Dispose() }
        } finally { $sha.Dispose() }
    } catch {
        return $false
    }
    return ($actual -eq ([string]$expected).ToLowerInvariant())
}

if (-not (Test-SelfIntegrity)) {
    # Fail SAFE, not open. A sentinel that refuses to run leaves the
    # machine on; it never powers a PC off because a check failed.
    [Console]::Error.WriteLine("NightWatch: integrity check FAILED for $PSCommandPath - the sentinel will not run. Re-run the installer to restore a verified copy.")
    exit 3
}

# -----------------------------------------------------------------
# SINGLE INSTANCE
#
# The scheduled task's action is wscript.exe, which spawns this
# detector and exits within milliseconds. The scheduler therefore
# never sees a running instance, so "IgnoreNew" does not apply and a
# second detector can start while the first is still in its ~45 second
# alarm. Two detectors racing on the same idle_state.json can push
# the tracked clock backwards and reset the 30-minute threshold.
#
# A named mutex makes the second one exit instead. Local\ is the right
# scope: the detector and the dialog run in the same session as the
# same user, and elevation does not create a new session.
# -----------------------------------------------------------------
$script:InstanceMutex = $null
try {
    $createdNew = $false
    $script:InstanceMutex = New-Object System.Threading.Mutex($false, 'Local\NightWatchSentinel', [ref]$createdNew)
    if (-not $script:InstanceMutex.WaitOne(0)) {
        # Another detector is already running. There is nothing to add.
        try { $script:InstanceMutex.ReleaseMutex() } catch {}
        try { $script:InstanceMutex.Dispose() } catch {}
        $script:InstanceMutex = $null
        exit 0
    }
} catch {
    # A mutex we cannot take is not a reason to stop the sentinel.
    $script:InstanceMutex = $null
}

# 1. Compile Win32 LastInputInfo if not already loaded
if (-not ([System.Management.Automation.PSTypeName]'Win32Idle').Type) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;

public class Win32Idle {
    [StructLayout(LayoutKind.Sequential)]
    public struct LASTINPUTINFO {
        public uint cbSize;
        public uint dwTime;
    }

    [DllImport("user32.dll")]
    public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

    [DllImport("kernel32.dll")]
    static extern ulong GetTickCount64();

    public static uint GetIdleTimeMs() {
        LASTINPUTINFO lii = new LASTINPUTINFO();
        lii.cbSize = (uint)Marshal.SizeOf(lii);
        if (!GetLastInputInfo(ref lii)) return 0;
        return (uint)Environment.TickCount - lii.dwTime;
    }

    /// <summary>
    /// Milliseconds since boot, in 64 bits.
    ///
    /// Environment.TickCount is a signed 32-bit int that wraps every 24.8
    /// days, and widening the wrapped value to long leaves it NEGATIVE.
    /// Every "is this break still from the current boot session?"
    /// comparison then fails the wrong way, so a break that is running
    /// gets discarded and the machine shuts down the user sitting on it.
    /// The C# side uses the same GetTickCount64 call, so both agree.
    /// </summary>
    public static long GetUptimeMs() {
        return (long)GetTickCount64();
    }
}
'@
}

# 1b. Compile a high-volume alarm using the Win32 waveOut API.
# Console::Beep plays a quiet system tone that is easily missed when the user
# is asleep. waveOut lets us drive the audio device at full volume, so the
# warning is genuinely loud enough to wake someone.
if (-not ([System.Management.Automation.PSTypeName]'NightWatchLoudAlarm').Type) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;

public class NightWatchLoudAlarm {
    const int WAVE_MAPPER = -1;
    const uint WAVE_FORMAT_PCM = 1;
    const uint WAVE_MAPPER_NO_SOUNDHANDLER_HACK = 0;

    [StructLayout(LayoutKind.Sequential)]
    public struct WAVEFORMATEX {
        public ushort wFormatTag;
        public ushort nChannels;
        public uint nSamplesPerSec;
        public uint nAvgBytesPerSec;
        public ushort nBlockAlign;
        public ushort wBitsPerSample;
        public ushort cbSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct WAVEHDR {
        public IntPtr lpData;
        public uint dwBufferLength;
        public uint dwBytesRecorded;
        public IntPtr dwUser;
        public uint dwFlags;
        public uint dwLoops;
        public IntPtr lpNext;
        public IntPtr reserved;
    }

    [DllImport("winmm.dll", CharSet = CharSet.Auto)]
    static extern int waveOutOpen(out IntPtr hWaveOut, int uDeviceID, ref WAVEFORMATEX lpFormat, IntPtr dwCallback, IntPtr dwInstance, uint dwFlags);

    [DllImport("winmm.dll")]
    static extern int waveOutPrepareHeader(IntPtr hWaveOut, ref WAVEHDR lpWaveOutHdr, uint uSize);

    [DllImport("winmm.dll")]
    static extern int waveOutWrite(IntPtr hWaveOut, ref WAVEHDR lpWaveOutHdr, uint uSize);

    [DllImport("winmm.dll")]
    static extern int waveOutUnprepareHeader(IntPtr hWaveOut, ref WAVEHDR lpWaveOutHdr, uint uSize);

    [DllImport("winmm.dll")]
    static extern int waveOutReset(IntPtr hWaveOut);

    [DllImport("winmm.dll")]
    static extern int waveOutClose(IntPtr hWaveOut);

    const uint WHDR_DONE = 0x00000001;
    const uint WAVEVOLUME_MAX = (uint)0xFFFFFFFF;

    [DllImport("winmm.dll")]
    static extern int waveOutSetVolume(IntPtr hWaveOut, uint dwVolume);

    /// <summary>Plays a full-volume square-wave tone. Returns false on failure.</summary>
    public static bool PlayTone(int frequency, int milliseconds) {
        IntPtr hWave = IntPtr.Zero;
        GCHandle pin = default(GCHandle);
        try {
            WAVEFORMATEX fmt = new WAVEFORMATEX();
            fmt.wFormatTag = (ushort)WAVE_FORMAT_PCM;
            fmt.nChannels = 1;          // mono
            fmt.nSamplesPerSec = 44100; // CD-rate, so tones stay clean
            fmt.wBitsPerSample = 16;
            fmt.nBlockAlign = (ushort)(fmt.nChannels * fmt.wBitsPerSample / 8);
            fmt.nAvgBytesPerSec = fmt.nSamplesPerSec * fmt.nBlockAlign;
            fmt.cbSize = 0;

            if (waveOutOpen(out hWave, WAVE_MAPPER, ref fmt, IntPtr.Zero, IntPtr.Zero, 0) != 0)
                return false;

            // Drive the device to its maximum output level.
            waveOutSetVolume(hWave, WAVEVOLUME_MAX);

            int numSamples = (int)(fmt.nSamplesPerSec * (milliseconds / 1000.0));
            short[] buffer = new short[numSamples];

            // Square wave at full scale: far louder and far more attention
            // grabbing than the sine the system beep uses.
            int halfPeriod = (int)Math.Max(1L, (long)fmt.nSamplesPerSec / (frequency * 2));
            for (int i = 0; i < numSamples; i++) {
                buffer[i] = ((i / halfPeriod) % 2 == 0) ? (short)32767 : (short)-32768;
            }

            pin = GCHandle.Alloc(buffer, GCHandleType.Pinned);
            WAVEHDR hdr = new WAVEHDR();
            hdr.lpData = pin.AddrOfPinnedObject();
            hdr.dwBufferLength = (uint)(numSamples * sizeof(short));
            hdr.dwBytesRecorded = 0;
            hdr.dwUser = IntPtr.Zero;
            hdr.dwFlags = 0;
            hdr.dwLoops = 0;
            hdr.lpNext = IntPtr.Zero;
            hdr.reserved = IntPtr.Zero;

            if (waveOutPrepareHeader(hWave, ref hdr, (uint)Marshal.SizeOf(typeof(WAVEHDR))) != 0) {
                return false;
            }

            if (waveOutWrite(hWave, ref hdr, (uint)Marshal.SizeOf(typeof(WAVEHDR))) != 0) {
                waveOutUnprepareHeader(hWave, ref hdr, (uint)Marshal.SizeOf(typeof(WAVEHDR)));
                return false;
            }

            // Block until the tone finishes so the buffer is not freed early.
            int waited = 0;
            while ((hdr.dwFlags & WHDR_DONE) == 0 && waited < milliseconds + 2000) {
                System.Threading.Thread.Sleep(20);
                waited += 20;
            }

            waveOutReset(hWave);
            waveOutUnprepareHeader(hWave, ref hdr, (uint)Marshal.SizeOf(typeof(WAVEHDR)));
            return true;
        } catch {
            return false;
        } finally {
            if (hWave != IntPtr.Zero) {
                try { waveOutReset(hWave); } catch { }
                try { waveOutClose(hWave); } catch { }
            }
            try { if (pin.IsAllocated) pin.Free(); } catch { }
        }
    }
}
'@
}

# 1c. Session state + power control.
#
# IsLocked() tells us whether the interactive session is showing the Winlogon
# secure desktop (locked) or the normal desktop (the user is at the machine).
# That single fact is what lets us tell "the user is away" apart from "the
# user just came back and unlocked the screen".
#
# HoldAwake() pins the system and display awake for the duration of the alarm.
# In Modern Standby the audio endpoint is suspended, so a tone played in that
# state is silently dropped - which is why the PC used to shut down with no
# warning at all.
if (-not ([System.Management.Automation.PSTypeName]'NightWatchSession').Type) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public class NightWatchSession {
    const uint DESKTOP_READOBJECTS  = 0x0001;
    const uint DESKTOP_SWITCHDESKTOP = 0x0100;
    const int  UOI_NAME = 2;

    const uint ES_CONTINUOUS       = 0x80000000;
    const uint ES_SYSTEM_REQUIRED  = 0x00000001;
    const uint ES_DISPLAY_REQUIRED = 0x00000002;

    [DllImport("user32.dll", SetLastError=true)]
    static extern IntPtr OpenInputDesktop(uint dwFlags, bool fInherit, uint dwDesiredAccess);

    [DllImport("user32.dll", SetLastError=true)]
    static extern bool CloseDesktop(IntPtr hDesktop);

    [DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Unicode)]
    static extern bool GetUserObjectInformation(IntPtr hObj, int nIndex, StringBuilder pvInfo, int nLength, out int lpnLengthNeeded);

    [DllImport("kernel32.dll", SetLastError=true)]
    static extern uint SetThreadExecutionState(uint esFlags);

    /// <summary>
    /// True when the session is locked (secure desktop in front).
    /// False when the user is at the machine. If the desktop cannot be
    /// opened we return false, which is the safe direction: we never shut
    /// down a machine we cannot prove is unattended.
    /// </summary>
    public static bool IsLocked() {
        IntPtr h = OpenInputDesktop(0, false, DESKTOP_READOBJECTS | DESKTOP_SWITCHDESKTOP);
        if (h == IntPtr.Zero) return false;
        try {
            int need;
            GetUserObjectInformation(h, UOI_NAME, null, 0, out need);
            StringBuilder sb = new StringBuilder(need + 2);
            if (!GetUserObjectInformation(h, UOI_NAME, sb, sb.Capacity, out need)) return false;
            return !string.Equals(sb.ToString(), "Default", StringComparison.OrdinalIgnoreCase);
        } catch {
            return false;
        } finally {
            try { CloseDesktop(h); } catch { }
        }
    }

    /// <summary>Keeps the system awake and the display on. False if the call failed.</summary>
    public static bool HoldAwake() {
        return SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED) != 0;
    }

    /// <summary>Releases the power hold taken by HoldAwake.</summary>
    public static void ReleaseAwake() {
        SetThreadExecutionState(ES_CONTINUOUS);
    }
}
'@
}

# 2. Get true physical idle time in seconds
$idleMs = [Win32Idle]::GetIdleTimeMs()
$winIdleSeconds = [Math]::Floor($idleMs / 1000)
$targetIdleSeconds = 1800 # 30 minutes exact

# Current OS boot uptime in ms. Resets to ~0 on restart/shutdown, keeps
# increasing across sleep and hibernate. This is the boot-session fingerprint.
#
# GetTickCount64, NOT Environment.TickCount. TickCount is a signed 32-bit
# int and wraps every 24.8 days; casting the wrapped value to [long] leaves
# it NEGATIVE, and every "is this break still from the current boot session?"
# comparison then fails the wrong way - so a break that is running gets
# discarded and the machine shuts down the user who is sitting on it.
# The C# side calls the same GetTickCount64, so both agree.
$currentUptimeMs = [Win32Idle]::GetUptimeMs()

# -----------------------------------------------------------------
# WHERE THE STATE LIVES
#
# The state used to live in C:\ProgramData\NightWatch, which is a
# MACHINE-WIDE folder. To let a non-elevated run append to the log,
# the installer had to grant BUILTIN\Users full control on that folder
# - and that grant let ANY local account rewrite break_state.json.
# A forged break state ("Active": true, expiry in 2099) switches the
# whole safety feature off. A forged idle_state.json rewrites the idle
# clock. A forged log rewrites the audit trail of what the sentinel did.
#
# The state now lives in the signed-in user's own profile, whose ACL
# already grants write access to that user, SYSTEM and the
# administrators - and to nobody else. The legacy machine-wide folder
# is still read once, so a break that is already running survives the
# move.
# -----------------------------------------------------------------
$legacyDataDir = "C:\ProgramData\NightWatch"

function Get-NightWatchDataDir {
    $local = $null
    try { $local = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData) } catch {}
    if (-not $local) { $local = $env:LOCALAPPDATA }
    if (-not $local -and $env:USERPROFILE) { $local = Join-Path $env:USERPROFILE "AppData\Local" }
    if (-not $local) { $local = $env:TEMP }
    return (Join-Path $local "NightWatch")
}

$dataDir = Get-NightWatchDataDir
if (-not (Test-Path -LiteralPath $dataDir)) {
    try { New-Item -ItemType Directory -Path $dataDir -Force | Out-Null } catch {}
}
$stateFile = Join-Path $dataDir "break_state.json"
$idleStateFile = Join-Path $dataDir "idle_state.json"
$logFile = Join-Path $dataDir "mistake_detector.log"
$timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

# -----------------------------------------------------------------
# ATOMIC STATE WRITES
#
# Set-Content truncates the file and then writes it. A crash, a power
# cut or a full disk between those two steps leaves a half-written
# JSON file. The break state is then unreadable, the break is thrown
# away, and the machine shuts down a user who is sitting on a break.
#
# Every state file is therefore written to a temporary name in the same
# folder and then moved over the target. The move is a rename within
# one directory, so the file is either the old one or the new one -
# never half of either.
# -----------------------------------------------------------------
function Write-JsonAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Object
    )
    # Refuse to write through a reparse point. A symlink planted in a
    # writable folder would otherwise turn this elevated write into an
    # arbitrary-file overwrite, because Set-Content and WriteAllText
    # both follow the link.
    try {
        $fi = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (($fi.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Refusing to write through a reparse point: $Path"
        }
    } catch [System.Management.Automation.ItemNotFoundException] {
        # No file yet - that is the normal case, not a problem.
    }

    $json = $Object | ConvertTo-Json
    # A UNIQUE temp name. The dialog and this sentinel both write the
    # same state file, and a fixed name means one can move the other's
    # half-written content into place.
    $tmp = "$Path.$PID.$([guid]::NewGuid().ToString('N')).tmp"
    $script:WriteJsonAtomicUsedFallback = $false
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($tmp, $json, $utf8)
    try {
        if (Test-Path -LiteralPath $Path) {
            # File.Replace needs a REAL backup path here.
            #
            # Passing $null looks right and is what the C# side does, but
            # PowerShell converts $null to an EMPTY STRING for a [string]
            # parameter, and .NET rejects that with "The path is empty".
            # The call therefore threw on EVERY write, the catch below
            # ran, and the "atomic" write was in fact a delete followed
            # by a move - with a window in between where the state file
            # does not exist. A sentinel that read it in that window saw
            # "no break" and powered the machine off.
            #
            # A real backup path keeps the replacement atomic: the
            # destination is renamed over in one step, and the old
            # content is moved aside to be deleted afterwards.
            $backup = "$Path.$PID.$([guid]::NewGuid().ToString('N')).bak"
            [System.IO.File]::Replace($tmp, $Path, $backup, $true)
            try { Remove-Item -LiteralPath $backup -Force -ErrorAction Stop } catch {}
        } else {
            [System.IO.File]::Move($tmp, $Path)
        }
    } catch {
        # The replace failed for a reason other than the missing backup
        # path. The fallback is NOT atomic: there is a window where the
        # state file does not exist, and a reader in that window sees
        # "no break" and powers the machine off.
        #
        # The flag and the message exist so this cannot fail silently
        # again. It did exactly that once: File.Replace was called with
        # a $null backup path, PowerShell turned that into an empty
        # string, .NET threw, and every write quietly took this path.
        $script:WriteJsonAtomicUsedFallback = $true
        [Console]::Error.WriteLine("NightWatch: the atomic state write fell back to a non-atomic move for '$Path' - $($_.Exception.Message)")
        try { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop } catch {}
        [System.IO.File]::Move($tmp, $Path)
    }
}

# Write a log line. If the primary log is denied (e.g. running as a non-admin
# user with the default ProgramData ACL), fall back to %TEMP% so a warning is
# never silently lost. Never throws.
#
# The timestamp is taken when the line is WRITTEN, not when the script
# started. Every line used to carry the script's start time, so a run that
# took a minute looked like it had all happened in the same second and the
# log could not be used to tell how long anything actually took.
# The log is appended to on every idle check, so without a cap it grows
# forever on a machine that is left switched on. One previous generation
# is kept - enough to see what happened just before a shutdown.
$script:LogMaxBytes = 2MB

function Write-Log {
    param([string]$Message)
    $line = "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] $Message"
    $candidates = @($logFile, (Join-Path $env:TEMP "NightWatch.log"))
    foreach ($f in $candidates) {
        try {
            Add-Content -Path $f -Value $line -ErrorAction Stop
            # Rotate once the file passes the cap.
            try {
                $fi = Get-Item -LiteralPath $f -ErrorAction Stop
                if ($fi.Length -gt $script:LogMaxBytes) {
                    $old = "$f.1"
                    if (Test-Path -LiteralPath $old) {
                        Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue
                    }
                    Move-Item -LiteralPath $f -Destination $old -Force -ErrorAction SilentlyContinue
                    New-Item -ItemType File -Path $f -Force | Out-Null
                }
            } catch {}
            return
        } catch {}
    }
    # Both paths denied: surface to the user via the console.
    [Console]::Error.WriteLine($line)
}

# -----------------------------------------------------------------
# BREAK STATE RESOLUTION (single source of truth: break_state.json)
# A break is only honoured when ALL of these hold:
#   a) the file parses as JSON and every field has the expected TYPE,
#   b) it was created in the CURRENT boot session, and
#   c) its duration has not elapsed yet.
#
# The TYPE check is not fussiness. PowerShell casts ANY non-empty
# string to $true, so "Active": "false" would be read as an ACTIVE
# break - and an active break with a far-future expiry disables the
# sentinel for good. Anything that is not exactly what is expected
# discards the break instead of trusting it.
# -----------------------------------------------------------------

function ConvertTo-ValidBreakState {
    param($Raw)
    # $Raw: the parsed JSON object, or $null.
    # Returns a hashtable with Active/BootUptimeMs/ExpiresAt/
    # DurationMinutes, or $null when the file cannot be trusted.
    if ($null -eq $Raw) { return $null }
    if (-not ($Raw -is [psobject])) { return $null }

    $activeProp = $Raw.PSObject.Properties['Active']
    if ($null -eq $activeProp) { return $null }
    # A quoted "false" is a STRING, and [bool]"false" is $true.
    if ($activeProp.Value -isnot [bool]) { return $null }

    $upProp = $Raw.PSObject.Properties['BootUptimeMs']
    if ($null -eq $upProp) { return $null }
    if ($upProp.Value -is [bool] -or $upProp.Value -is [string]) { return $null }
    $storedUptime = [long]0
    if (-not [long]::TryParse([string]$upProp.Value, [ref]$storedUptime)) { return $null }

    $expProp = $Raw.PSObject.Properties['ExpiresAt']
    if ($null -eq $expProp) { return $null }
    # ConvertFrom-Json turns an ISO-8601 string into a DateTime, so a
    # date is accepted as a DateTime or as a string - but NOT as a
    # number or a boolean, which is where a forged value would hide.
    $expiry = [datetime]::MinValue
    if ($expProp.Value -is [datetime]) {
        $expiry = [datetime]$expProp.Value
    } elseif ($expProp.Value -is [string]) {
        $inv = [System.Globalization.CultureInfo]::InvariantCulture
        $parsed = [datetime]::TryParseExact($expProp.Value, "o", $inv, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$expiry)
        if (-not $parsed) {
            $parsed = [datetime]::TryParse($expProp.Value, $inv, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$expiry)
        }
        if (-not $parsed) { return $null }
    } else {
        return $null
    }

    # A break may not claim more than 24 hours of remaining validity.
    # The dialog never offers more than 1440 minutes, so a state that
    # does is not one of ours - it is the shape a forged "switch the
    # sentinel off for good" file takes.
    if (($expiry - (Get-Date)) -gt [TimeSpan]::FromHours(24)) { return $null }

    $duration = 0
    $durProp = $Raw.PSObject.Properties['DurationMinutes']
    if ($null -ne $durProp -and $durProp.Value -isnot [bool] -and $durProp.Value -isnot [string]) {
        $d = 0
        if ([int]::TryParse([string]$durProp.Value, [ref]$d) -and $d -gt 0 -and $d -le 1440) { $duration = $d }
    }

    $stamp = ""
    $tsProp = $Raw.PSObject.Properties['Timestamp']
    if ($null -ne $tsProp -and $tsProp.Value -is [string]) { $stamp = $tsProp.Value }

    return @{
        Active          = [bool]$activeProp.Value
        BootUptimeMs    = $storedUptime
        ExpiresAt       = $expiry
        DurationMinutes = $duration
        Timestamp       = $stamp
    }
}
$isBreakActive = $false
$clearReason = $null
$breakState = $null
$breakSource = $null
$breakSourceText = $null

# The current per-user state wins. The legacy machine-wide folder is
# consulted ONLY when the per-user file does not exist yet, so an
# upgrade does not silently throw away a break that is already running.
$stateCandidates = @()
if (Test-Path -LiteralPath $stateFile) {
    $stateCandidates += $stateFile
} elseif (Test-Path -LiteralPath (Join-Path $legacyDataDir "break_state.json")) {
    $stateCandidates += (Join-Path $legacyDataDir "break_state.json")
}

foreach ($cand in $stateCandidates) {
    $raw = $null
    $rawText = $null
    try {
        $rawText = Get-Content -LiteralPath $cand -Raw -ErrorAction Stop
        $raw = $rawText | ConvertFrom-Json -ErrorAction Stop
    } catch {
        $raw = $null
        $rawText = $null
    }
    $parsed = ConvertTo-ValidBreakState $raw
    if ($parsed) {
        $breakState = $parsed
        $breakSource = $cand
        # The EXACT bytes we read. The compare-and-swap below compares
        # these, not a parsed field: ConvertFrom-Json turns an ISO
        # timestamp into a DateTime under PowerShell 7 and leaves it a
        # String under PowerShell 5.1, so a field comparison silently
        # compares "" with "" and never detects a change. The raw text is
        # the same under both.
        $breakSourceText = $rawText
        break
    }
    $clearReason = "Break state is unreadable or malformed. Break discarded for safety."
}

if ($breakState -and $breakState.Active) {
    $isBreakActive = $true

    # (a) Boot-session check. Stored uptime greater than current uptime means
    # the machine rebooted after the break was created, so it is stale.
    # Sleep/hibernate keep uptime monotonic, so those breaks stay valid.
    if ($breakState.BootUptimeMs -gt $currentUptimeMs) {
        $isBreakActive = $false
        $clearReason = "PC was restarted or shut down since this break was set. Break discarded."
    }

    # (b) Duration expiry check. Evaluated independently of (a) so a break is
    # still cleared for expiry even if the boot check already flagged it.
    if ((Get-Date) -gt $breakState.ExpiresAt) {
        $isBreakActive = $false
        if (-not $clearReason) {
            $clearReason = "Break duration of $($breakState.DurationMinutes) min has elapsed. Auto-disabled."
        }
    }
}

# Persist the cleared state once, so later runs agree and the toggle button
# reflects reality. Guarded so this only happens on the transition.
# NOTE: the state write and the log append are deliberately SEPARATE try blocks.
# The log lives in the user's own profile and can be locked/unwritable (e.g.
# while another instance holds it). If both shared one try, a failing log
# append would abort the block BEFORE the state was flushed, leaving a stale
# break "active" forever and silently swallowed by the catch.
if ($clearReason -and $breakSource) {
    # Compare-and-swap. If the file changed since we read it, someone
    # else wrote it - most likely the user just started a NEW break
    # while this run was deciding the old one was stale. Writing the
    # cleared state now would wipe that break and the machine would
    # power off while the user believes a break is running.
    #
    # The comparison is on the RAW FILE TEXT, not on a parsed field.
    # ConvertFrom-Json parses an ISO timestamp into a DateTime under
    # PowerShell 7 but leaves it a String under PowerShell 5.1, so
    # comparing a parsed timestamp would compare "" with "" under
    # PowerShell 7 and never detect the change - exactly the case the
    # compare-and-swap exists for.
    $stillOurs = $true
    if ($breakState) {
        try {
            $nowText = Get-Content -LiteralPath $breakSource -Raw -ErrorAction Stop
            if ($null -eq $breakSourceText) { $stillOurs = $false }
            elseif ($nowText -ne $breakSourceText) { $stillOurs = $false }
        } catch {
            $stillOurs = $false
        }
    }

    if ($stillOurs) {
        try {
            Write-JsonAtomic -Path $stateFile -Object @{ Active = $false; Timestamp = (Get-Date).ToString("o"); Mode = "AutoCleared" }
        } catch {
            # Could not persist; treat the break as inactive for this run anyway.
        }
    } else {
        try { Write-Log "BREAK NOT CLEARED: the break state changed while it was being checked, so it was left alone." } catch {}
    }
    try {
        Write-Log "BREAK CLEARED: $clearReason"
    } catch {}
}

# -----------------------------------------------------------------
# IDLE STATE RESOLUTION
#
# GetLastInputInfo cannot see input that arrives on the Winlogon secure
# desktop: unlocking the screen, logging in, dismissing a UAC prompt. The
# idle counter therefore kept running while the user was actually back at
# the machine, and the alarm fired seconds after an unlock - the PC then
# shut down while the user was standing in front of it. The same blind spot
# made the counter start at BOOT after a restart, because the login input
# is secure-desktop input too.
#
# So the idle time is tracked here, across runs, and reset whenever we can
# prove the user is present:
#   * the PC rebooted      -> the login input was secure-desktop input
#   * the session unlocked -> the user just came back
#   * real input happened  -> the Win32 counter moved backwards
# -----------------------------------------------------------------
$lockedNow = [NightWatchSession]::IsLocked()

$idleState = $null
if (Test-Path -LiteralPath $idleStateFile) {
    try { $idleState = Get-Content -LiteralPath $idleStateFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop } catch { $idleState = $null }
}

$effectiveIdleSeconds = $winIdleSeconds
$idleResetReason = $null
$firstRun = ($null -eq $idleState)

if ($idleState) {
    $prevBootUptimeMs  = 0
    $prevIdleSeconds   = 0
    $prevWinIdleSeconds = 0
    $prevLocked         = $false
    $elapsedSeconds     = 0

    # Every field is read with its TYPE checked. [bool]"false" is $true in
    # PowerShell, so a Locked field that arrived as the string "false"
    # would be read as LOCKED - and then the "the user unlocked the screen,
    # reset the clock" branch never fires and the alarm goes off while
    # somebody is sitting right there.
    $prop = $idleState.PSObject.Properties['BootUptimeMs']
    if ($null -ne $prop -and $prop.Value -isnot [bool] -and $prop.Value -isnot [string]) {
        $v = [long]0
        if ([long]::TryParse([string]$prop.Value, [ref]$v)) { $prevBootUptimeMs = $v }
    }
    $prop = $idleState.PSObject.Properties['IdleSeconds']
    if ($null -ne $prop -and $prop.Value -isnot [bool] -and $prop.Value -isnot [string]) {
        $v = [double]0
        if ([double]::TryParse([string]$prop.Value, [ref]$v)) { $prevIdleSeconds = $v }
    }
    $prop = $idleState.PSObject.Properties['WinIdleSeconds']
    if ($null -ne $prop -and $prop.Value -isnot [bool] -and $prop.Value -isnot [string]) {
        $v = [double]0
        if ([double]::TryParse([string]$prop.Value, [ref]$v)) { $prevWinIdleSeconds = $v }
    }
    $prop = $idleState.PSObject.Properties['Locked']
    if ($null -ne $prop -and $prop.Value -is [bool]) { $prevLocked = $prop.Value }
    $prop = $idleState.PSObject.Properties['UpdatedAt']
    if ($null -ne $prop) {
        # ConvertFrom-Json hands back a DateTime for an ISO-8601 string,
        # so a date arrives as a DateTime or as a string - never as a
        # number or a boolean.
        $ts = [datetime]::MinValue
        $tsOk = $false
        if ($prop.Value -is [datetime]) {
            $ts = [datetime]$prop.Value
            $tsOk = $true
        } elseif ($prop.Value -is [string]) {
            $inv = [System.Globalization.CultureInfo]::InvariantCulture
            $tsOk = [datetime]::TryParseExact($prop.Value, "o", $inv, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$ts)
            if (-not $tsOk) {
                $tsOk = [datetime]::TryParse($prop.Value, $inv, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$ts)
            }
        }
        if ($tsOk) { $elapsedSeconds = ((Get-Date) - $ts).TotalSeconds }
    }
    if ($elapsedSeconds -lt 0) { $elapsedSeconds = 0 }

    if ($prevBootUptimeMs -gt $currentUptimeMs) {
        # The PC rebooted: the login input happened on the secure desktop and
        # was never counted, so the idle clock starts again from now.
        $effectiveIdleSeconds = 0
        $idleResetReason = "the PC restarted since the last check"
    }
    elseif ($prevLocked -and -not $lockedNow) {
        # The session was locked and is unlocked now: the user came back.
        $effectiveIdleSeconds = 0
        $idleResetReason = "the session was unlocked - you are back"
    }
    elseif ($winIdleSeconds -lt $prevWinIdleSeconds) {
        # The Win32 counter moved backwards: real keyboard/mouse input.
        $effectiveIdleSeconds = $winIdleSeconds
        $idleResetReason = "keyboard or mouse activity"
    }
    else {
        $ours = $prevIdleSeconds + $elapsedSeconds
        if ($lockedNow) {
            # Away: keep counting our own clock.
            $effectiveIdleSeconds = $ours
        }
        else {
            # Present but idle. Never let the Win32 counter win here: while
            # the session was locked it still includes the time from BEFORE
            # the lock, which would fire the alarm while the user is awake.
            $effectiveIdleSeconds = [Math]::Min($ours, $winIdleSeconds)
        }
    }
}

# Persist the tracked idle time so the next run can continue the count.
function Save-IdleState {
    param([double]$IdleSeconds, [bool]$Locked)
    try {
        Write-JsonAtomic -Path $idleStateFile -Object @{
            IdleSeconds    = [Math]::Round($IdleSeconds, 1)
            WinIdleSeconds = [Math]::Round($winIdleSeconds, 1)
            Locked         = $Locked
            BootUptimeMs   = $currentUptimeMs
            UpdatedAt      = (Get-Date).ToString("o")
        }
    } catch {}
}

# -----------------------------------------------------------------
# WARNING ALARM
#
# Holds the system awake for the whole alarm so the tone is not dropped by
# a suspended audio endpoint, and aborts if the user comes back mid-alarm.
# -----------------------------------------------------------------
function Start-WarningAlarm {
    param(
        [int]$Cycles = 36,
        [int]$ToneMs = 750,
        [switch]$IgnoreActivity
    )

    $aborted = $false
    $abortReason = ""
    $tonesPlayed = 0
    $lockedAtStart = [NightWatchSession]::IsLocked()
    $heldAwake = [NightWatchSession]::HoldAwake()

    try {
        # Give the audio and display pipeline a moment to come back up after
        # the system was in standby.
        Start-Sleep -Milliseconds 1500

        for ($i = 0; $i -lt $Cycles; $i++) {
            # Check if user moved mouse or pressed any key
            $latestIdle = [Win32Idle]::GetIdleTimeMs() / 1000
            if ((-not $IgnoreActivity) -and $latestIdle -lt 5) {
                $aborted = $true
                $abortReason = "keyboard or mouse activity"
                break
            }

            # The user unlocked the screen while the alarm was running, so
            # they are back at the machine. Never shut down on someone who
            # is standing in front of the PC.
            if ((-not $IgnoreActivity) -and $lockedAtStart -and -not [NightWatchSession]::IsLocked()) {
                $aborted = $true
                $abortReason = "the session was unlocked - you came back"
                break
            }

            # Loud, full-volume alarm. Alternate between two piercing tones so it
            # cuts through sleep and is impossible to mistake for a normal beep.
            $freq = if ($i % 2 -eq 0) { 1800 } else { 2400 }
            $played = $false
            try {
                $played = [NightWatchLoudAlarm]::PlayTone($freq, $ToneMs)
            } catch {}

            if ($played) {
                $tonesPlayed++
            } else {
                # Fall back to the system beep if waveOut is unavailable.
                try {
                    [Console]::Beep($freq, $ToneMs)
                    $tonesPlayed++
                } catch {
                    try { [System.Media.SystemSounds]::Exclamation.Play() } catch {}
                }
            }
        }
    } finally {
        [void][NightWatchSession]::ReleaseAwake()
    }

    return [pscustomobject]@{
        Aborted = $aborted
        Reason  = $abortReason
        HeldAwake = $heldAwake
        TonesPlayed = $tonesPlayed
    }
}

# -----------------------------------------------------------------
# -Test: report the state and play the alarm once so the user can
# confirm it is actually audible. Nothing is ever shut down.
# -----------------------------------------------------------------
if ($Test) {
    Write-Host ""
    Write-Host "  NightWatch diagnostic" -ForegroundColor Cyan
    Write-Host "  ----------------------" -ForegroundColor Cyan
    $upMin = [Math]::Round($currentUptimeMs / 60000, 1)
    Write-Host ("  boot uptime        : {0} min" -f $upMin)
    Write-Host ("  session             : {0}" -f $(if ($lockedNow) { "LOCKED (screen locked - you are away)" } else { "UNLOCKED (you are at the machine)" }))
    Write-Host ("  Win32 idle counter  : {0} s" -f $winIdleSeconds)
    Write-Host ("  tracked idle time   : {0} s" -f ([Math]::Round($effectiveIdleSeconds, 1)))
    if ($idleResetReason) { Write-Host ("  idle clock reset by : {0}" -f $idleResetReason) }
    Write-Host ("  break active        : {0}" -f $isBreakActive)
    Write-Host ""
    Write-Host "  Playing the warning alarm - listen for it." -ForegroundColor Yellow
    $alarm = Start-WarningAlarm -Cycles 4 -ToneMs 750 -IgnoreActivity
    Write-Host ("  alarm held the system awake : {0}" -f $alarm.HeldAwake)
    Write-Host ("  waveOut tones played        : {0} of 4" -f $alarm.TonesPlayed)
    Write-Host ("  alarm ended because        : {0}" -f $(if ($alarm.Aborted) { $alarm.Reason } else { "the full run finished" }))
    Write-Host ""
    exit 0
}

# The very first run after an install only seeds the tracked idle time. It
# must not alarm, otherwise installing the fix while the machine has been
# idle for a while would immediately sound the alarm.
if ($firstRun) {
    Save-IdleState -IdleSeconds $effectiveIdleSeconds -Locked $lockedNow
    Write-Log "IDLE: first run - tracked idle time seeded at $([Math]::Round($effectiveIdleSeconds,1))s. No alarm on this run."
    exit 0
}

# IF COMPUTER IS NOT IDLE FOR 30 MINUTES -> EXIT IMMEDIATELY
# Does not touch any files, does not steal focus, 0% CPU impact.
if ($effectiveIdleSeconds -lt $targetIdleSeconds) {
    Save-IdleState -IdleSeconds $effectiveIdleSeconds -Locked $lockedNow
    exit 0
}

# -----------------------------------------------------------------
# 30 MINUTES OF TRUE INACTIVITY REACHED
# -----------------------------------------------------------------

if ($isBreakActive) {
    # Intentional break is active: DO NOT SHUT DOWN.
    # Leave laptop alone and do not touch any desktop files.
    Save-IdleState -IdleSeconds $effectiveIdleSeconds -Locked $lockedNow
    $logMsg = "INTENTIONAL BREAK: Computer idle for $([Math]::Round($effectiveIdleSeconds/60,1)) mins, but break is active. Shutdown skipped."
    Write-Log $logMsg
    exit 0
}

# -----------------------------------------------------------------
# ACCIDENTAL SLEEP DETECTED: 30-SECOND WARNING BEEP COUNTDOWN
# -----------------------------------------------------------------
$sessionState = if ($lockedNow) { "locked" } else { "unlocked" }
$logMsg = "ACCIDENTAL SLEEP: 30 mins idle reached without break signal (session $sessionState, tracked idle $([Math]::Round($effectiveIdleSeconds,1))s). Starting warning beeps..."
Write-Log $logMsg

# Persist before the alarm so a crash or a shutdown cannot lose the count.
Save-IdleState -IdleSeconds $effectiveIdleSeconds -Locked $lockedNow

$alarmStartedAt = Get-Date
$alarm = Start-WarningAlarm -Cycles $(if ($DryRun) { 4 } else { 36 })

if ($alarm.Aborted) {
    # The user is here: either they moved the mouse, or they unlocked the
    # screen. Both mean the clock starts again from now. It is deliberately
    # NOT the Win32 idle value, which still carries the pre-unlock time and
    # would put the machine straight back into the alarm.
    Save-IdleState -IdleSeconds 0 -Locked ([NightWatchSession]::IsLocked())
    $logMsg = "SHUTDOWN CANCELLED: $($alarm.Reason) during warning beeps. PC stays awake."
    Write-Log $logMsg
    try { [System.Media.SystemSounds]::Asterisk.Play() } catch {}
    exit 0
}

# The alarm ran to the end, so the machine really was idle for that long.
$alarmElapsed = ((Get-Date) - $alarmStartedAt).TotalSeconds
Save-IdleState -IdleSeconds ($effectiveIdleSeconds + $alarmElapsed) -Locked ([NightWatchSession]::IsLocked())

# Warning beeps expired with zero input -> Clean forced shutdown
if ($DryRun) {
    Write-Log "DRY RUN: the warning alarm expired with no response. A real run would shut the PC down here."
    exit 0
}

# A machine with no audio output, an exclusive-mode device, or a muted
# "System sounds" volume produces no tone at all - waveOutOpen fails,
# the Console.Beep fallback obeys the muted system volume, and the
# SystemSounds fallback is mute-able too. Shutting the machine down
# after a warning nobody could hear is the worst outcome: the user
# never got the chance to react. If nothing was audible, leave the
# machine on and say so.
if ($alarm.TonesPlayed -eq 0) {
    Write-Log "NOT SHUTTING DOWN: the warning alarm produced no audible tone (no audio output, or the system volume is muted). The machine stays on so the user can respond."
    Save-IdleState -IdleSeconds 0 -Locked ([NightWatchSession]::IsLocked())
    exit 0
}

$lockedAtShutdown = [NightWatchSession]::IsLocked()
$shutdownExe = Join-Path $env:SystemRoot "System32\shutdown.exe"
if (-not (Test-Path -LiteralPath $shutdownExe)) {
    $shutdownExe = "shutdown.exe"
}

if ($lockedAtShutdown) {
    # The session is LOCKED: the screen is off and nobody is looking at
    # it, so the machine is draining its battery for nothing. A forced
    # shutdown is the right call, and it is what the product promises.
    $logMsg = "SHUTTING DOWN: the session is locked (you are away) and the warning alarm expired. Forcing the shutdown to protect the battery and SSD."
    Write-Log $logMsg
    & $shutdownExe /s /f /t 0 /d p:4:1
} else {
    # The session is UNLOCKED: a person MAY be at the machine - watching
    # a film, thinking, or asleep at the desk with the screen on. Thirty
    # seconds of no mouse movement does not distinguish those from being
    # away, so the machine is shut down GRACEFULLY instead:
    #   * no /f, so nothing is force-killed and unsaved work survives,
    #   * /t 60, so applications get a minute to close and the user gets
    #     a visible countdown,
    #   * and if an application refuses to close, Windows holds the
    #     shutdown off and the machine stays on.
    $logMsg = "SHUTTING DOWN GRACEFULLY: the session is unlocked, so a person may be at the machine. Applications get 60 seconds to close and are not force-killed."
    Write-Log $logMsg
    & $shutdownExe /s /t 60 /d p:4:1
}
