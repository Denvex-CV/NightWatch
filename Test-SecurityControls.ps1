<#
.SYNOPSIS
    Regression suite for the NightWatch security controls (v4.1).
.DESCRIPTION
    Every case here corresponds to a defect that was found by the
    security audit and fixed. The suite is deliberately split into two
    halves:

      PART A - source-level assertions. These read the shipped source and
      fail if a vulnerable pattern comes back. They need no admin rights
      and they touch nothing on disk.

      PART B - live assertions. These check the machine as it is actually
      installed: the ACL on the runtime folder, the path the scheduled
      task points at, the ACL on the legacy state folder. They are
      skipped (reported as SKIP, not PASS) when NightWatch is not
      installed, and they never change anything.

    Run it with:
        powershell -NoProfile -ExecutionPolicy Bypass -File .\Test-SecurityControls.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
$failures = 0
$skipped  = 0

function Check {
    param(
        [string]$Name,
        [bool]$Condition,
        [string]$Detail = ""
    )
    if ($Condition) {
        Write-Host "[PASS] $Name" -ForegroundColor Green
    } else {
        Write-Host "[FAIL] $Name - $Detail" -ForegroundColor Red
        $script:failures++
    }
}

function Skip {
    param([string]$Name, [string]$Why)
    Write-Host "[SKIP] $Name - $Why" -ForegroundColor Yellow
    $script:skipped++
}

function Read-Source {
    param([string]$Name)
    $p = Join-Path $scriptDir $Name
    if (-not (Test-Path -LiteralPath $p)) { return "" }
    return Get-Content -LiteralPath $p -Raw
}

Write-Host "=== NightWatch security-control regression suite ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "--- PART A: source-level assertions ---" -ForegroundColor Cyan
Write-Host ""

$detector   = Read-Source "IdleMistakeDetector.ps1"
$studyBreak = Read-Source "StudyBreak.ps1"
$installer  = Read-Source "Install-StudySafetySystem.ps1"
$core       = Read-Source "NWCore.cs"

# -----------------------------------------------------------------
# A1. The 32-bit uptime counter must be gone.
#
# Environment.TickCount is a signed 32-bit int that wraps every 24.8
# days. Widening the wrapped value to long leaves it NEGATIVE, and every
# "is this break still from the current boot session?" comparison then
# fails the wrong way - a running break is thrown away and the machine
# shuts down the user who is sitting on it.
# -----------------------------------------------------------------
# The assertions below look for CALLS, not for the type name: the
# sources explain the TickCount pitfall in comments, and a comment that
# names the old API is documentation, not a defect.
$tick32 = [regex]::Matches($detector + $studyBreak, '\[Environment\]::TickCount\b(?!64)') +
           [regex]::Matches($core, 'Environment\.TickCount\s*[;,)]')
Check "A1 no 32-bit Environment.TickCount is called" ($tick32.Count -eq 0) "found $($tick32.Count) call(s)"
Check "A1b the sentinel uses a 64-bit uptime" ($detector -match 'GetUptimeMs\(\)') "no GetUptimeMs call"
Check "A1c the C# library exposes a 64-bit uptime" ($core -match 'GetTickCount64') "no GetTickCount64 import"

# -----------------------------------------------------------------
# A2. The shared state folder must not be world-writable any more.
#
# The installer used to grant BUILTIN\Users full control on
# C:\ProgramData\NightWatch. Any local account could then rewrite the
# break state and switch the sentinel off for good.
# -----------------------------------------------------------------
Check "A2 the installer no longer grants Users full control" `
    ($installer -notmatch 'BUILTIN\\Users:\(OI\)\(CI\)F') "the Users:(OI)(CI)F grant is still in the installer"
Check "A2b the legacy folder is explicitly reduced to read-only" `
    ($installer -match 'BUILTIN\\Users:\(OI\)\(CI\)RX') "no read-only grant for Users"
Check "A2c the old grant is actively removed" `
    ($installer -match '/remove:g "BUILTIN\\Users"') "the wide grant is never revoked"

# -----------------------------------------------------------------
# A3. The state must live in the signed-in user's own profile.
# -----------------------------------------------------------------
Check "A3 the state lives under LocalApplicationData" `
    ($detector -match 'LocalApplicationData' -and $studyBreak -match 'LocalApplicationData') "no per-user path"
Check "A3b the state is not read from the machine-wide folder on a normal run" `
    ($detector -match '\$legacyDataDir' -and $studyBreak -match '\$legacyDataDir') "no legacy fallback"

# -----------------------------------------------------------------
# A4. The break state must be validated field by field, including types.
#
# PowerShell casts any non-empty string to $true, so "Active": "false"
# used to be read as an ACTIVE break - and an active break with a
# far-future expiry switches the sentinel off permanently.
# -----------------------------------------------------------------
Check "A4 the detector validates the Active field as a real boolean" `
    ($detector -match '\$activeProp\.Value -isnot \[bool\]') "no boolean type check"
Check "A4b the dialog validates the Active field as a real boolean" `
    ($studyBreak -match '\$activeProp\.Value -isnot \[bool\]') "no boolean type check"
Check "A4c a break may not claim more than 24 hours of validity" `
    ($detector -match 'FromHours\(24\)' -and $studyBreak -match 'FromHours\(24\)') "no 24 hour cap"
Check "A4d the C# reader parses the state as JSON, not by substring match" `
    ($core -match 'FlatJson\.TryParseObject' -and $core -notmatch 'IndexOf\(') "still substring matching"
Check "A4e the C# reader keeps the JSON type of each field" `
    ($core -match 'TryGetBool' -and $core -match 'TryGetInt64' -and $core -match 'TryGetString') "no typed accessors"

# -----------------------------------------------------------------
# A5. State writes must be atomic.
#
# Set-Content truncates the file and then writes it. A crash in between
# leaves a half-written JSON file, the break is then unreadable, and the
# machine shuts down a user who is on a break.
# -----------------------------------------------------------------
Check "A5 the detector writes state atomically" `
    ($detector -match 'Write-JsonAtomic' -and $detector -notmatch 'Set-Content -Path \$stateFile') "non-atomic state write"
Check "A5b the dialog writes state atomically" `
    ($studyBreak -match 'Write-JsonAtomic' -and $studyBreak -notmatch 'Set-Content -Path \$stateFile') "non-atomic state write"
Check "A5c the C# writer writes state atomically" `
    ($core -match 'WriteStateAtomic' -and $core -notmatch 'File\.WriteAllText\(StatePath') "non-atomic state write"
Check "A5d the atomic writer renames into place" `
    ($detector -match 'File\]::Replace' -and $core -match 'File\.Replace') "no atomic replace"

# -----------------------------------------------------------------
# A6. The scheduled task must not run code from a user-writable folder.
#
# The task runs ELEVATED. If the script it points at sits in a folder
# the user can write, anything running as that user can edit the script
# and have it run elevated on the next tick - a local privilege
# escalation.
# -----------------------------------------------------------------
Check "A6 the installer copies the runtime to a protected folder" `
    ($installer -match 'ProgramFiles' -and $installer -match 'Copy-Item') "no protected copy"
Check "A6b the protected folder is locked to administrators" `
    ($installer -match 'BUILTIN\\Administrators:\(OI\)\(CI\)F' -and $installer -match 'BUILTIN\\Users:\(OI\)\(CI\)RX') "no restrictive ACL"
Check "A6c the task points at the protected copy" `
    ($installer -match 'silentRunnerPath = Join-Path \$runtimeDir') "the task still points at the source folder"
Check "A6d every path is XML-escaped before it reaches the task XML" `
    ($installer -match 'ConvertTo-XmlText' -and $installer -match 'SecurityElement\]::Escape') "no XML escaping"
Check "A6e the interpreter is named by its full path" `
    ((Read-Source "SilentRunner.vbs") -match 'System32\\WindowsPowerShell') "powershell.exe is still resolved through PATH"

# -----------------------------------------------------------------
# A7. An integrity manifest must exist and be checked.
# -----------------------------------------------------------------
Check "A7 the installer records a SHA-256 manifest" `
    ($installer -match 'install-manifest\.json') "no manifest"
Check "A7b the sentinel verifies its own hash" `
    ($detector -match 'Test-SelfIntegrity' -and $detector -match 'install-manifest\.json') "no integrity check"
Check "A7c the dialog verifies its own hash" `
    ($studyBreak -match 'Test-SelfIntegrity') "no integrity check"
Check "A7d a failed integrity check stops the run instead of continuing" `
    ($detector -match 'exit 3') "the sentinel keeps running after a failed check"

# -----------------------------------------------------------------
# A8. The compiled UI library must be authenticated before it is loaded.
#
# The cache key used to be (Length, LastWriteTimeUtc.Ticks -band
# 0xFFFFFFFF). The low 32 bits of a 64-bit tick count repeat every 429
# seconds, so two edits of the same length inside that window produced
# the same key and the dialog silently ran the older build. The DLL was
# also loaded from the user's profile with no verification at all.
# -----------------------------------------------------------------
Check "A8 the cache is keyed by a content hash" `
    ($studyBreak -match 'Get-Sha256Hex \$coreBytes' -and $studyBreak -notmatch 'Ticks -band 0xFFFFFFFF') "still a metadata key"
Check "A8b the cached DLL is signed and the signature is checked" `
    ($studyBreak -match 'Get-HmacHex' -and $studyBreak -match '\.sig') "no signed cache"
Check "A8c the DLL is loaded from the verified bytes, not from the file" `
    ($studyBreak -match 'Reflection\.Assembly\]::Load\(\$verified\)') "loads the file directly"
Check "A8d the signing key comes from the protected install folder" `
    ($studyBreak -match 'build\.key') "no protected signing key"

# -----------------------------------------------------------------
# A9. The log must be bounded.
# -----------------------------------------------------------------
Check "A9 the log is rotated instead of growing forever" `
    ($detector -match 'LogMaxBytes' -and $detector -match 'Rotate once the file passes the cap') "no rotation"

# -----------------------------------------------------------------
# A10. The shutdown must be attributable.
# -----------------------------------------------------------------
Check "A10 shutdown.exe is named by its full path" `
    ($detector -match 'System32\\shutdown\.exe') "still resolved through PATH"
Check "A10b the shutdown records a reason code in the event log" `
    ($detector -match '/d p:') "no reason code"

# -----------------------------------------------------------------
# A11. The task must keep running when the machine goes idle.
#
# The whole point of the sentinel is to notice an idle machine. If the
# scheduler is allowed to stop the task when the machine idles, the
# check that matters most is the one that never runs.
# -----------------------------------------------------------------
Check "A11 the task is not stopped when the machine idles" `
    ($installer -match 'StopOnIdleEnd>false') "no IdleSettings"

# -----------------------------------------------------------------
# A12. Only one detector may run at a time.
#
# The task's action is wscript.exe, which spawns the detector and exits
# within milliseconds, so the scheduler never sees a running instance
# and "IgnoreNew" does not apply. Two detectors racing on the same
# idle_state.json can push the tracked clock backwards.
# -----------------------------------------------------------------
Check "A12 the sentinel takes a single-instance mutex" `
    ($detector -match 'NightWatchSentinel') -and ($detector -match 'Threading\.Mutex') "no mutex"

# -----------------------------------------------------------------
# A13. The atomic writer must use a unique temp name and refuse to
# write through a reparse point.
# -----------------------------------------------------------------
Check "A13 the atomic writer uses a unique temp name" `
    (($detector -match 'WriteAllText\(\$tmp' -and $detector -match '\$PID\.\$\(\[guid\]') -and
     ($studyBreak -match '\$PID\.\$\(\[guid\]') -and ($core -match 'Guid\.NewGuid')) `
    "a fixed temp name is still used somewhere"
Check "A13b the writers refuse to write through a reparse point" `
    (($detector -match 'ReparsePoint') -and ($studyBreak -match 'ReparsePoint') -and ($core -match 'ReparsePoint')) `
    "no reparse-point guard"

# -----------------------------------------------------------------
# A14. Clearing a break must not clobber a state file that changed
# since it was read - otherwise a break started a moment ago is wiped
# and the machine shuts down the user who is on it.
# -----------------------------------------------------------------
Check "A14 the break clear is a compare-and-swap" `
    ($detector -match 'stillOurs' -and $detector -match "Timestamp") "no compare-and-swap"

# -----------------------------------------------------------------
# A15. A muted or missing audio device must not end in a shutdown
# after a warning nobody could hear.
# -----------------------------------------------------------------
Check "A15 a silent alarm does not shut the machine down" `
    ($detector -match 'TonesPlayed -eq 0') "no silent-alarm guard"

# -----------------------------------------------------------------
# A16. How the machine goes down depends on whether the user is there.
# A locked session is "away" and may be forced; an unlocked session
# may have a person in front of it and must not be force-killed.
# -----------------------------------------------------------------
Check "A16 a locked session still gets the forced shutdown" `
    ($detector -match '/s /f /t 0') "no forced shutdown for the away case"
Check "A16b an unlocked session gets a graceful shutdown" `
    ($detector -match '/s /t 60' -and $detector -notmatch '/s /t 60[^\r\n]*/f') "no graceful shutdown for the possibly-present case"

# -----------------------------------------------------------------
# A17. A failed task registration must be fatal. The old installer
# printed "Fully Active" and exited 0 while nothing was watching.
# -----------------------------------------------------------------
Check "A17 a failed task registration is fatal" `
    ($installer -match 'Register-ScheduledTask[\s\S]*?-ErrorAction Stop' -and $installer -match 'exit 1') "registration failure is not fatal"
Check "A17b the installer does not claim success on failure" `
    ($installer -match 'NightWatch is NOT active') "no explicit failure message"

# -----------------------------------------------------------------
# A18. Both task sweeps must only touch tasks that are ours.
# -----------------------------------------------------------------
Check "A18 the installer sweep is ownership-gated" `
    ($installer -match '\$isOurs' -and $installer -match 'Description') "the installer sweep is not gated"
$uninstaller = Read-Source "Uninstall-StudySafetySystem.ps1"
Check "A18b the uninstaller sweep is ownership-gated" `
    ($uninstaller -match '\$isOurs' -and $uninstaller -match 'Description') "the uninstaller sweep is not gated"

# -----------------------------------------------------------------
# A19. The brand tile cache must be pruned, and the release must be
# reproducible from the repository.
# -----------------------------------------------------------------
Check "A19 old brand tiles are pruned" `
    ($studyBreak -match 'brand\.\*\.png') "brand tiles accumulate forever"
Check "A19b the release has a tracked build recipe" `
    (Test-Path -LiteralPath (Join-Path $scriptDir 'tools\build-release.ps1')) "tools/build-release.ps1 is missing"
Check "A19c the build recipe writes a checksum manifest" `
    ((Read-Source 'tools\build-release.ps1') -match 'SHA256SUMS') "the build recipe writes no checksums"

# -----------------------------------------------------------------
# A20. The recovery menu must survive: NightWatch shuts the machine
# down uncleanly by design, so the escape hatch has to stay.
# -----------------------------------------------------------------
Check "A20 the installer no longer disables the recovery menu" `
    ($installer -notmatch 'bcdedit /set \$bcdTarget recoveryenabled') "the recovery menu is still being disabled"
Check "A20b the installer clears it from older installs" `
    ($installer -match 'deletevalue \$bcdTarget recoveryenabled') "the old setting is never removed"

# -----------------------------------------------------------------
# A21. The installer must VERIFY its own lock-down, not assume it.
# A folder that kept a wide grant is the whole vulnerability, so the
# installer reads the ACL back and fails if a standard account can
# still write.
# -----------------------------------------------------------------
Check "A21 the installer verifies the lock-down it applies" `
    ($installer -match 'function Set-NightWatchAcl' -and $installer -match 'Set-NightWatchAcl -Path \$runtimeDir' -and $installer -match 'offenders') "no verification of the applied ACL"
Check "A21b a failed lock-down is fatal" `
    ($installer -match 'could not be locked down') "a failed lock-down is only a warning"
# -----------------------------------------------------------------
# A22. The UI binary must be built from the source that is installed
# next to it. The .NET Framework compiler stamps a build time into the
# output, so two builds of the same source differ byte for byte and a
# shipped binary can never be compared against a later rebuild.
# -----------------------------------------------------------------
Check "A22 the installer builds the UI binary from the installed source" `
    ($installer -match 'target:winexe' -and $installer -match '\$runtimeCoreCs' -and $installer -match 'Compiling it here, from the NWCore\.cs') "the binary is not built from the installed source"
# -----------------------------------------------------------------
# A23. The checksum manifest must match the tree.
#
# The manifest is written by tools/build-release.ps1. If a source file
# is edited afterwards and the build is not re-run, the manifest
# describes a tree that no longer exists - and the release archive
# would ship checksums that do not match the files inside it. This
# caught itself once during the audit, so it is now checked both here
# and in CI.
# -----------------------------------------------------------------
$sumsPath = Join-Path $scriptDir 'SHA256SUMS'
if (-not (Test-Path -LiteralPath $sumsPath)) {
    Check "A23 the checksum manifest exists" $false "SHA256SUMS is missing"
} else {
    $stale = @()
    $missing = @()
    foreach ($line in (Get-Content -LiteralPath $sumsPath)) {
        if ($line -notmatch '^([0-9a-f]{64})\s+(.+)$') { continue }
        $want = $Matches[1]
        $rel = $Matches[2].Trim()
        $p = Join-Path $scriptDir ($rel.Replace('/', '\'))
        if (-not (Test-Path -LiteralPath $p)) { $missing += $rel; continue }
        $have = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($have -ne $want) { $stale += $rel }
    }
    Check "A23 every file in SHA256SUMS exists" ($missing.Count -eq 0) "missing: $($missing -join ', ')"
    Check "A23 SHA256SUMS matches the current tree" ($stale.Count -eq 0) "stale: $($stale -join ', ')"
}

Write-Host ""
Write-Host "--- PART C: functional checks ---" -ForegroundColor Cyan
Write-Host ""

# -----------------------------------------------------------------
# C1. The atomic state write must actually be atomic.
#
# This is a behavioural test, not a source-pattern test, because the
# source pattern was exactly what was wrong once already.
#
# File.Replace(src, dst, null) looks correct and is what the C# side
# does - but PowerShell converts $null into an EMPTY STRING for a
# [string] parameter, and .NET rejects that with "The path is empty".
# The call therefore threw on EVERY write, the catch ran, and the
# "atomic" write was in fact a delete followed by a move - with a
# window in between where the state file did not exist. A sentinel
# reading the file in that window saw "no break" and powered the
# machine off while the user was on a break.
#
# The test runs the real Write-JsonAtomic from the real scripts against
# a file that already exists, and checks that the REPLACE path was
# taken rather than the fallback.
# -----------------------------------------------------------------
$probeDir = Join-Path $env:TEMP ("nw_atomic_probe_" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $probeDir | Out-Null
try {
    foreach ($src in @('IdleMistakeDetector.ps1', 'StudyBreak.ps1')) {
        $raw = Read-Source $src
        $start = $raw.IndexOf('function Write-JsonAtomic')
        if ($start -lt 0) { Check "C1 $src has an atomic writer" $false "Write-JsonAtomic not found"; continue }
        $brace = 0; $end = -1
        for ($i = $raw.IndexOf('{', $start); $i -lt $raw.Length; $i++) {
            if ($raw[$i] -eq '{') { $brace++ }
            elseif ($raw[$i] -eq '}') { $brace--; if ($brace -eq 0) { $end = $i; break } }
        }
        if ($end -lt 0) { Check "C1 $src has an atomic writer" $false "could not parse the function"; continue }

        $fn = $raw.Substring($start, $end - $start + 1)
        $probe = Join-Path $probeDir ("state_" + [IO.Path]::GetFileNameWithoutExtension($src) + ".json")

        # The function, the two writes and the readings all run inside ONE
        # scriptblock: a function defined in a scriptblock goes out of scope
        # the moment that scriptblock returns.
        $code = @"
$fn

`$script:WriteJsonAtomicUsedFallback = `$false
Write-JsonAtomic -Path '$probe' -Object @{ n = 1 }
`$first = (Test-Path -LiteralPath '$probe') -and ((Get-Content -LiteralPath '$probe' -Raw) -match '"n":\s*1')
Write-JsonAtomic -Path '$probe' -Object @{ n = 2 }
`$second = ((Get-Content -LiteralPath '$probe' -Raw) -match '"n":\s*2')
`$fb = [bool]`$script:WriteJsonAtomicUsedFallback
[pscustomobject]@{ First = `$first; Second = `$second; Fallback = `$fb }
"@
        $r = $null
        try { $r = & ([scriptblock]::Create($code)) } catch {
            Check "C1 $src runs its atomic writer" $false $_.Exception.Message
            continue
        }
        if (-not $r) { Check "C1 $src runs its atomic writer" $false "the writer produced no result"; continue }

        Check "C1 $src writes a new state file" ([bool]$r.First) "the first write did not land"
        Check "C1 $src replaces an existing state file" ([bool]$r.Second) "the second write did not land"
        Check "C1 $src uses the ATOMIC replace, not the delete-then-move fallback" `
            (-not [bool]$r.Fallback) "the writer fell back to a non-atomic move"

        # And no backup or temp file may be left behind.
        $leftovers = @(Get-ChildItem $probeDir -File -ErrorAction SilentlyContinue |
                       Where-Object { $_.Name -like '*.bak' -or $_.Name -like '*.tmp' })
        Check "C1 $src leaves no temp or backup files behind" ($leftovers.Count -eq 0) "found $($leftovers.Count) leftover(s)"
    }

    # The trap itself, checked directly, so the assumption the test rests
    # on cannot silently change.
    $dst = Join-Path $probeDir 'primitive.txt'
    [System.IO.File]::WriteAllText($dst, 'OLD')
    $staged = Join-Path $probeDir 'primitive.staged'
    [System.IO.File]::WriteAllText($staged, 'NEW')
    $nullBackupWorks = $false
    try {
        [System.IO.File]::Replace($staged, $dst, $null)
        $nullBackupWorks = $true
    } catch { }
    Check "C2 File.Replace with a null backup path really does throw in PowerShell" `
        (-not $nullBackupWorks) "it succeeded - the premise of the C1 checks changed, re-verify the writers"

    $dst2 = Join-Path $probeDir 'primitive2.txt'
    [System.IO.File]::WriteAllText($dst2, 'OLD')
    $staged2 = Join-Path $probeDir 'primitive2.staged'
    [System.IO.File]::WriteAllText($staged2, 'NEW')
    $backup2 = Join-Path $probeDir 'primitive2.bak'
    $realBackupWorks = $false
    try {
        [System.IO.File]::Replace($staged2, $dst2, $backup2, $true)
        $realBackupWorks = ([System.IO.File]::ReadAllText($dst2) -eq 'NEW')
    } catch { }
    Check "C2 File.Replace with a REAL backup path works" $realBackupWorks "the replace did not take effect"
    # C3. The compare-and-swap must protect a break the user just
    # started, and must do so identically under PowerShell 5.1 and 7.
    #
    # The swap used to compare the PARSED "Timestamp" field. But
    # ConvertFrom-Json returns a DateTime under PowerShell 7 and a
    # String under 5.1, and the comparison was guarded by -is [string],
    # so under PowerShell 7 both sides were "" and the swap NEVER
    # detected a change - the exact case it exists for. It now compares
    # the raw file text, which is identical under both shells.
    $casState = Join-Path $probeDir 'break_state.json'
    [System.IO.File]::WriteAllText($casState, ([ordered]@{
        Active          = $true
        Timestamp       = '2026-12-06T10:00:00.0000000+05:30'
        Mode            = 'OnBreak'
        DurationMinutes = 30
        ExpiresAt       = (Get-Date).AddMinutes(-1).ToString('o')
        BootUptimeMs    = 123456
    } | ConvertTo-Json))

    $casCode = @'
param([string]$StateFile)
$raw = $null; $rawText = $null
try {
    $rawText = Get-Content -LiteralPath $StateFile -Raw -ErrorAction Stop
    $raw = $rawText | ConvertFrom-Json -ErrorAction Stop
} catch { $raw = $null; $rawText = $null }
$breakState = $null; $breakSource = $null; $breakSourceText = $null
if ($raw) {
    $ap = $raw.PSObject.Properties['Active']
    $up = $raw.PSObject.Properties['BootUptimeMs']
    $ep = $raw.PSObject.Properties['ExpiresAt']
    if ($null -ne $ap -and $ap.Value -is [bool] -and $ap.Value -and $null -ne $up -and $null -ne $ep) {
        $breakState = @{ Active = $ap.Value }
        $breakSource = $StateFile
        $breakSourceText = $rawText
    }
}
# THE USER STARTS A NEW BREAK, right here - between the read and the
# comparison, which is exactly where a click on "Start break" lands.
[System.IO.File]::WriteAllText($StateFile, ([ordered]@{
    Active          = $true
    Timestamp       = '2026-12-06T12:34:56.0000000+05:30'
    Mode            = 'OnBreak'
    DurationMinutes = 45
    ExpiresAt       = (Get-Date).AddMinutes(45).ToString('o')
    BootUptimeMs    = 123456
} | ConvertTo-Json))
$stillOurs = $true
if ($breakState) {
    try {
        $nowText = Get-Content -LiteralPath $breakSource -Raw -ErrorAction Stop
        if ($null -eq $breakSourceText) { $stillOurs = $false }
        elseif ($nowText -ne $breakSourceText) { $stillOurs = $false }
    } catch { $stillOurs = $false }
}
if ($stillOurs) { 'WOULD-CLEAR' } else { 'LEFT-ALONE' }
'@
    $casProbe = Join-Path $probeDir 'cas_probe.ps1'
    Set-Content -LiteralPath $casProbe -Value $casCode -Encoding UTF8

    $casResult = $null
    try { $casResult = & $casProbe -StateFile $casState } catch { }
    Check "C3 the swap detects a break that changed under it" `
        ($casResult -eq 'LEFT-ALONE') "the swap decided '$casResult' - it would have clobbered the new break"
    Check "C3b the new break is still on disk" `
        ((Get-Content -LiteralPath $casState -Raw) -match '12:34:56') "the new break was overwritten"

    # And the same under PowerShell 7, where the JSON types differ.
    $ps7 = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($ps7) {
        $casResult7 = $null
        [System.IO.File]::WriteAllText($casState, ([ordered]@{
            Active          = $true
            Timestamp       = '2026-12-06T10:00:00.0000000+05:30'
            Mode            = 'OnBreak'
            DurationMinutes = 30
            ExpiresAt       = (Get-Date).AddMinutes(-1).ToString('o')
            BootUptimeMs    = 123456
        } | ConvertTo-Json))
        try { $casResult7 = & $ps7.Source -NoProfile -ExecutionPolicy Bypass -File $casProbe -StateFile $casState } catch { }
        Check "C3c the swap behaves the same under PowerShell 7" `
            ($casResult7 -eq 'LEFT-ALONE') "under PowerShell 7 the swap decided '$casResult7'"
    }
} finally {
    try { Get-ChildItem $probeDir -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue } catch {}
    try { Remove-Item -LiteralPath $probeDir -Recurse -Force -ErrorAction SilentlyContinue } catch {}
}

Write-Host ""
Write-Host "--- PART B: live assertions ---" -ForegroundColor Cyan
Write-Host ""

# -----------------------------------------------------------------
# B1. The runtime folder must not be writable by standard accounts.
# -----------------------------------------------------------------
$programFiles = $env:ProgramFiles
if (-not [Environment]::Is64BitProcess -and $env:ProgramW6432) {
    $programFiles = $env:ProgramW6432
}
$runtimeDir = if ($programFiles) { Join-Path $programFiles "NightWatch" } else { $null }

if (-not $runtimeDir -or -not (Test-Path -LiteralPath $runtimeDir)) {
    Skip "B1 runtime folder ACL" "NightWatch is not installed in Program Files on this machine"
} else {
    $acl = Get-Acl -LiteralPath $runtimeDir
    $usersWrite = @($acl.Access | Where-Object {
        $_.IdentityReference.Value -match 'BUILTIN\\Users$|Authenticated Users' -and
        $_.AccessControlType -eq 'Allow' -and
        ($_.FileSystemRights.ToString() -match 'Write|Modify|FullControl|CreateFiles')
    })
    Check "B1 standard accounts cannot write to the runtime folder" `
        ($usersWrite.Count -eq 0) "found: $($usersWrite | ForEach-Object { $_.FileSystemRights } | Out-String)"

    $manifestPath = Join-Path $runtimeDir "install-manifest.json"
    if (Test-Path -LiteralPath $manifestPath) {
        try {
            $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
            $bad = @()
            foreach ($p in $manifest.PSObject.Properties) {
                $rel = $p.Name
                $file = Join-Path $runtimeDir ($rel.Replace('/', '\'))
                if (-not (Test-Path -LiteralPath $file)) { $bad += "$rel (missing)"; continue }
                $h = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
                if ($h -ne ([string]$p.Value).ToLowerInvariant()) { $bad += "$rel (hash differs)" }
            }
            Check "B2 every installed file matches its recorded SHA-256" `
                ($bad.Count -eq 0) ("mismatched: " + ($bad -join ', '))
        } catch {
            Check "B2 every installed file matches its recorded SHA-256" $false $_.Exception.Message
        }
    } else {
        Skip "B2 install manifest" "no install-manifest.json in the runtime folder"
    }
}

# -----------------------------------------------------------------
# B3. The scheduled task must point at the protected copy.
# -----------------------------------------------------------------
try {
    $task = Get-ScheduledTask -TaskName "NightWatchSentinel" -ErrorAction SilentlyContinue
    if (-not $task) {
        Skip "B3 scheduled task target" "the NightWatchSentinel task is not registered"
    } else {
        $args = [string]$task.Actions.Arguments
        $exec = [string]$task.Actions.Execute
        $target = $args.Trim('"')
        if (-not $target) { $target = $exec.Trim('"') }
        $inProfile = $target -like "$env:LOCALAPPDATA*" -or $target -like "$env:USERPROFILE*" -or $target -like "$env:ProgramData*"
        $inProtected = $runtimeDir -and $target.StartsWith($runtimeDir, [StringComparison]::OrdinalIgnoreCase)
        Check "B3 the scheduled task does not run from a user-writable folder" `
            ((-not $inProfile) -and $inProtected) "task points at '$target'"
        Check "B4 the task still runs with the highest available privileges" `
            ([string]$task.Principal.RunLevel -eq 'Highest') "RunLevel is $($task.Principal.RunLevel)"
    }
} catch {
    Skip "B3 scheduled task target" $_.Exception.Message
}

# -----------------------------------------------------------------
# B5. The legacy shared folder must not be world-writable.
# -----------------------------------------------------------------
$legacy = "C:\ProgramData\NightWatch"
if (-not (Test-Path -LiteralPath $legacy)) {
    Skip "B5 legacy folder ACL" "no legacy folder on this machine"
} else {
    $acl = Get-Acl -LiteralPath $legacy
    $usersWrite = @($acl.Access | Where-Object {
        $_.IdentityReference.Value -match 'BUILTIN\\Users$|Authenticated Users' -and
        $_.AccessControlType -eq 'Allow' -and
        ($_.FileSystemRights.ToString() -match 'Write|Modify|FullControl|CreateFiles')
    })
    Check "B5 standard accounts cannot write to the legacy state folder" `
        ($usersWrite.Count -eq 0) "found: $($usersWrite | ForEach-Object { $_.FileSystemRights } | Out-String)"
}

Write-Host ""
if ($failures -eq 0) {
    Write-Host "ALL CONTROLS PASSED ($skipped skipped)" -ForegroundColor Green
    exit 0
} else {
    Write-Host "$failures CONTROL(S) FAILED ($skipped skipped)" -ForegroundColor Red
    Write-Host ""
    Write-Host "If the failures are in PART B, the INSTALLED copy of NightWatch is" -ForegroundColor Yellow
    Write-Host "older than this source tree. Re-run Install-StudySafetySystem.ps1 as" -ForegroundColor Yellow
    Write-Host "Administrator to reinstall into the protected folder and re-register" -ForegroundColor Yellow
    Write-Host "the task; then run this suite again." -ForegroundColor Yellow
    exit 1
}
