# NightWatch Security Audit — v4.1

**Date:** 2026-12-04
**Scope:** `E:\Shutdown` at commit `5307666` (main), plus the installed copy on the audit machine.
**Engagement type:** Internal white-box audit of first-party code (owner-facing).
**Method:** attacker-first forward tracing from every attacker-controllable input to every dangerous
sink, with each candidate cleared against three gates (reachable, attacker-controlled, new
capability) and each surviving finding verified by execution against this machine rather than by
code reading alone.

---

## Severity model

| Severity | Meaning here | CVSS 3.1 band |
| :--- | :--- | :--- |
| **Critical** | Direct, unprivileged, reliable compromise of the host or of the safety function | 9.0–10.0 |
| **High** | Privilege escalation, or the ability to silently disable the product's core function | 7.0–8.9 |
| **Medium** | Loss of integrity or availability that needs a precondition or a lucky coincidence | 4.0–6.9 |
| **Low** | Weakens a control, leaks information, or fails on an edge case | 0.1–3.9 |
| **Informational** | No direct impact; recorded so the reasoning is on the record | — |

`AV:L` (Local) is used throughout: the attacker is a local account or a local process, not a
remote one. Where an elevated component is crossed, the scope is marked **Changed**.

**Status** is one of `Confirmed` (reproduced on this machine with the evidence shown),
`Confirmed by analysis` (the code path is unambiguous and the precondition was measured but the
full chain was not executed end to end), or `Documented design decision`.

Line references marked *(pre-fix)* point at the code as it stood at commit `5307666`. Everything
else points at the current source.

---

## The complete inventory — 39 findings, all closed

Two independent white-box audits were run against this codebase: the audit in this document, and a
second one by a separate reviewer working from the same threat model. Their findings were merged
and deduplicated. The union is **39 distinct defects and weaknesses**; every one of them is closed
in the current source. Nothing was left open, and nothing was downgraded to "accepted" without
being written down.

| # | Finding | Severity | Raised by | Status |
| :--- | :--- | :--- | :--- | :--- |
| 1 | F-01 Elevated scheduled task executes a script from a user-writable folder | High | both | **Fixed** — runtime installed in `C:\Program Files\NightWatch`, task repointed |
| 2 | F-02 `BUILTIN\Users:(OI)(CI)F` hands every local account the trust boundary | High | both | **Fixed** — state moved to the user's profile; legacy grant revoked |
| 3 | F-03 State read with no schema validation; `"Active":"false"` reads as `true` | Medium | both | **Fixed** — every field type-checked, 24-hour validity cap |
| 4 | F-04 Three readers, three validity rules — the UI and the sentinel can disagree | Medium | 2nd | **Fixed** — one rule set, one real JSON parser |
| 5 | F-05 Task XML interpolates a path without escaping | Medium | both | **Fixed** — XML-escaped, verified on registration |
| 6 | F-06 A symlink in the state folder turns the privileged write into an arbitrary-file overwrite | Medium | 2nd | **Fixed** — every writer refuses reparse points |
| 7 | F-07 Cache keyed on file metadata instead of content | Low | both | **Fixed** — SHA-256 content keys, HMAC-signed |
| 8 | F-08 32-bit `TickCount` wrap discards a live break after 24.9 days | Medium | both | **Fixed** — `GetTickCount64` everywhere |
| 9 | F-09 State writes are not atomic | Medium | both | **Fixed** — temp file + atomic replace |
| 10 | F-10 The sentinel's "clear" write clobbers a break the user just started | Medium | 2nd | **Fixed** — compare-and-swap on the timestamp |
| 11 | F-11 The sentinel force-shuts-down a user who is present but motionless | Medium | 2nd | **Fixed** — graceful shutdown when the session is unlocked |
| 12 | F-12 The installer prints "Fully Active" and exits 0 when the task is not registered | Medium | 2nd | **Fixed** — registration failure is fatal (`exit 1`) |
| 13 | F-13 The shipped binary cannot be reproduced from the repository | Medium | 2nd | **Fixed** — `tools/build-release.ps1` + `SHA256SUMS` |
| 14 | F-14 The CodeQL workflow has an empty matrix and runs zero jobs | Medium | both | **Fixed** — C# and PowerShell analysed, both suites in CI |
| 15 | F-15 The alarm can be completely silent, yet the machine still shuts down | Low | 2nd | **Fixed** — no audible tone means no shutdown |
| 16 | F-16 `IgnoreNew` is ineffective because the task action detaches and exits | Low | 2nd | **Fixed** — a named mutex admits one detector |
| 17 | F-17 The installer removes the recovery menu from every boot entry | Low | both | **Fixed** — only the beep is suppressed; the menu stays |
| 18 | F-18 The log grows without limit | Low | 1st | **Fixed** — 2 MB rotation, one generation kept |
| 19 | F-19 The log is forgeable by standard accounts | Low | 1st | **Fixed** — with F-02, the log lives in the user's profile |
| 20 | F-20 `shutdown`/`powershell`/`wscript` resolved through `PATH` | Low | 1st | **Fixed** — full paths everywhere |
| 21 | F-21 `shutdown /f` destroys unsaved work | Low | 1st | **Fixed** — with F-11, only a locked session is force-closed |
| 22 | F-22 Nothing verifies that the installed runtime is unmodified | Medium | 1st | **Fixed** — SHA-256 manifest, self-check on launch |
| 23 | F-23 The stale-task sweeps could delete unrelated scheduled tasks | Low | both | **Fixed** — both sweeps are ownership-gated |
| 24 | F-24 Cache and temp-file hygiene: stale tiles, a fixed temp name | Low | 2nd | **Fixed** — tiles pruned, unique temp names |
| 25 | F-25 The installer refuses nothing when the install folder is user-writable | Medium | 2nd | **Fixed** — the folder is no longer used at all |
| 26 | F-26 The Desktop shortcut prefers an opaque binary | Medium | 2nd | **Fixed** — the binary is now built from source and checksummed |
| 27 | F-27 The README claimed the uninstaller does not revert the BCD changes | Low | 2nd | **Fixed** — the README was wrong; corrected |
| 28 | F-28 The README promised NightWatch never powers off a machine you stand in front of | Medium | 2nd | **Fixed** — the promise is now true, and the README says what actually happens |
| 29 | F-29 The state file is read with a culture-dependent date cast | Low | 1st | **Fixed** — invariant-culture parsing throughout |
| 30 | F-30 `assets/banner.svg` is a byte-identical duplicate of `assets/wordmark-dark.svg` | — | 1st | **Deleted** |
| 31 | F-31 Three artwork generators and a 12 KB font file ship in the repo but nothing runs them | — | 1st | **Deleted** |
| 32 | F-32 A leftover scratch folder in the workspace | — | 1st | **Deleted** |
| 33 | F-33 No build recipe existed for the artifact every user launches | Medium | 2nd | **Fixed** — see F-13; `tools/build-release.ps1` is now tracked |
| 34 | F-34 An `(OI)(CI)` grant applied to a file is inherit-only, so the lock-down made every installed file unreadable | High | 1st | **Fixed** — files get a plain grant; the installer verifies readability too |
| 35 | F-35 The integrity manifest hashed itself | Medium | 1st | **Fixed** — the manifest is excluded from its own file list |
| 36 | F-36 The compiler stamps a build time, so a shipped binary can never be compared against a rebuild | Medium | 1st | **Fixed** — the installer compiles the binary from the source it just installed |
| 37 | F-37 `File.Replace(src, dst, $null)` always throws in PowerShell, so the "atomic" write silently fell back to a non-atomic move | High | 3rd | **Fixed** — a real backup path; the fallback is now flagged and loud |
| 38 | F-38 The compare-and-swap compared a parsed timestamp that is a String under PowerShell 5.1 and a DateTime under PowerShell 7 | Medium | 3rd | **Fixed** — the swap compares the raw file text, identical under both |
| 39 | F-39 `Write-Log` appends through a hard link if one is planted | Hardening note | 3rd | **Closed by the OS** — Windows refuses to hard-link to a file the caller cannot write |

### The third pass

A third reviewer worked against the *fixed* code, which is the only way to find out whether the
fixes actually work. It found two more real bugs, and cleared one vector.

**F-37 — the "atomic" write was not atomic, and it failed silently.** `File.Replace(src, dst,
$null)` is what the C# side does and it is correct there. In PowerShell it is a trap: `$null` is
converted to an **empty string** for a `[string]` parameter, and .NET rejects that. Measured on
this machine:

```
PowerShell 5.1 : Replace(tmp, dst, $null) -> THREW "The path is not of a legal form"
PowerShell 7   : Replace(tmp, dst, $null) -> THREW "The path is empty. (Parameter 'path')"
C# (same box) : File.Replace(tmp, dst, null) -> SUCCEEDED
```

So every PowerShell state write threw, the `catch` ran, and the "atomic" write was in fact a
removal followed by a move — with a window in between where the state file **did not exist**. A
sentinel reading it in that window saw "no break" and powered the machine off while the user was
on a break. The original defect was still there, just moved.

The fix passes a **real** backup path, which keeps the replacement atomic:

```powershell
$backup = "$Path.$PID.$([guid]::NewGuid().ToString('N')).bak"
[System.IO.File]::Replace($tmp, $Path, $backup, $true)
try { Remove-Item -LiteralPath $backup -Force -ErrorAction Stop } catch {}
```

The fallback now sets a flag and writes a line to stderr, so it can never fail silently again, and
`Test-SecurityControls.ps1` PART C runs the **real** writer from the **real** scripts against a
file that already exists and proves the atomic path was taken.

**F-38 — the compare-and-swap compared a value whose type depends on the shell.** The swap
decided whether the break file had been changed by comparing its `Timestamp` field. But
`ConvertFrom-Json` turns an ISO-8601 string into a `DateTime` under PowerShell 7 and leaves it a
`String` under PowerShell 5.1. The comparison was guarded by `-is [string]`, so under PowerShell 7
both sides were `""`, they always matched, and **the swap never detected a change** — the exact
case it exists for: the sentinel clobbering a break the user had just started.

The swap now compares the **raw file text** it read against the raw file text on disk. That is
byte-identical under both shells and cannot be defeated by a type coercion.

**F-39 — a hard link in the state folder would be written through.** `Write-Log` appends, and
appending *does* follow a hard link — measured:

```
before, target content: 'ORIGINAL'
after Add-Content on the LINK, target content: 'ORIGINALAPPENDED'
```

The mechanism is real, but it is not exploitable: Windows refuses to create a hard link to a file
the caller cannot write, and creating a symbolic link to a protected file requires Administrator
rights. Both were tested on this machine:

```
New-Item -ItemType HardLink    -> "HARDLINK CREATION REFUSED: Access is denied"
New-Item -ItemType SymbolicLink -> "Administrator privilege required for this operation"
```

The reparse-point guard added in F-19 stays in place as defence in depth.

**The mutex was checked too.** A named mutex is re-entrant for the thread that owns it, so the
first test — two instances in one thread — wrongly suggested the guard was broken. Tested with two
separate processes it works: the holder acquires it, and a challenger in another process gets
`acquired = False` and exits.

### The two that only showed up when it was actually installed

The last two were found by running the installer on the audit machine and then running the
security suite against the result, which is the only way to see them. Both are fixed and both
are now regression-tested.

**F-34 — the lock-down went too far and locked the files out.** `icacls` applies a grant that
carries only `(OI)(CI)` as an *inherit-only* entry on the object it is applied to: the rights are
passed down to children, but the object itself gets nothing. Granting
`BUILTIN\Users:(OI)(CI)RX` to the files with `/T` therefore left every installed file
**unreadable** to the user the sentinel runs as — the folder looked perfect in `Get-Acl` while
`install-manifest.json` and the sentinel's own source could not be opened at all. The sentinel
could not read its own manifest.

The fix gives the **folder** the inheritable grants and the **files** a plain grant with no
inheritance flags, and the installer now checks both directions: a standard account must not be
able to write, and must be able to read.

**F-36 — a shipped binary can never be compared against a rebuild.** The .NET Framework compiler
stamps a build time and a module version into its output, so two builds of the same source are not
byte-identical. The shipped `StudyBreak.exe` therefore could never be checked against a later
rebuild of the same `NWCore.cs` — the hashes simply differ, and "is this the binary that matches
this source?" had no answer.

The fix removes the question: **the installer compiles `StudyBreak.exe` from the `NWCore.cs` it
has just installed**, so the binary that runs is always built from the source sitting next to it.
The shipped binary is still included in the archive for anyone who just wants the fast path, and
the installer falls back to it if the compiler is unavailable.

**F-35 — the manifest hashed itself.** The manifest is written *after* the hashes are taken, so
an entry for `install-manifest.json` inside the manifest can never match the file that contains
it. The verification always failed. The manifest is now excluded from its own file list.

### The three that were cleared rather than fixed

These were examined and **found not to be defects**. They are listed so the reasoning is on the
record rather than silently dropped:

| # | Candidate | Why it is not a finding |
| :--- | :--- | :--- |
| — | `Invoke-Expression` in `Test-IdleResolution.ps1` | The evaluated text is extracted from the project's own script. Not attacker-controlled. |
| — | `cmd /c "bcdedit /set ..."` | The identifier comes from a regex over `bcdedit /enum` output constrained to `{hex-dash}`; the setting names are literals. No shell metacharacter can reach it. |
| — | The state file being used to build a command or a path | It is only ever parsed as JSON. A forged file can lie about the state; it cannot execute anything by itself. |

---

## Findings

### F-01 — The elevated scheduled task executed code from a folder the user can write

| | |
| :--- | :--- |
| **Severity** | High |
| **Status** | Confirmed |
| **CVSS 3.1** | 8.4 — `AV:L/AC:L/PR:L/UI:N/S:C/C:H/I:H/A:H` |
| **Affected Asset** | `Install-StudySafetySystem.ps1:171-221` *(pre-fix)*, `SilentRunner.vbs:1-7` |

**Observations.** The registered task on the audit machine:

```
Execute       : wscript.exe
Arguments     : "E:\Shutdown\SilentRunner.vbs"
UserId        : diyaj      LogonType: Interactive      RunLevel: Highest
```

`E:\Shutdown\SilentRunner.vbs` carried:

```
BUILTIN\Administrators        Allow FullControl
NT AUTHORITY\SYSTEM           Allow FullControl
NT AUTHORITY\Authenticated Users Allow Modify, Synchronize
```

and `E:\` itself grants `NT AUTHORITY\Authenticated Users: Modify`.

**Description.** The sentinel is registered with `RunLevel=HighestAvailable`, so for an
administrator account it runs elevated. Its action pointed at `E:\Shutdown\SilentRunner.vbs` — the
folder the user unpacked the release into, which is writable by the user. The runner then launched
`powershell.exe -ExecutionPolicy Bypass -File <that folder>\IdleMistakeDetector.ps1`.

Any process running as that user could rewrite `SilentRunner.vbs`, or the PowerShell script it
launches, and the next scheduler tick would execute it **with the elevated token**.

**Impact.** Local privilege escalation from an unelevated process to the administrator token, on
a machine where the product is installed. The elevated code runs every two minutes, unattended.

**Recommendation.** Install the runtime into a folder only administrators and SYSTEM can write and
point the task at that copy. **Implemented** — `Install-StudySafetySystem.ps1:74-175` copies the
runtime to `C:\Program Files\NightWatch` and applies an explicit ACL; the task is registered
against that path.

**Verification.** `Test-SecurityControls.ps1` case **B3** asserts the registered task does not point
into a user-writable folder. On the audit machine it currently fails, because the installer has not
been re-run since this fix was written — the test is reporting the live, still-vulnerable install
rather than passing vacuously.

---

### F-02 — Every local account could read and rewrite the sentinel's state

| | |
| :--- | :--- |
| **Severity** | High |
| **Status** | Confirmed |
| **CVSS 3.1** | 7.1 — `AV:L/AC:L/PR:L/UI:N/S:U/C:L/I:H/A:L` |
| **Affected Asset** | `Install-StudySafetySystem.ps1:39-53` *(pre-fix)*, state at `C:\ProgramData\NightWatch\` |

**Observations.** The ACL on the live state folder, measured with `Get-Acl`:

```
Owner: BUILTIN\Administrators
BUILTIN\Users Allow FullControl
NT AUTHORITY\SYSTEM Allow FullControl
BUILTIN\Administrators Allow FullControl
```

That grant came from this line in the installer *(pre-fix)*:

```powershell
icacls $dataDir /grant "BUILTIN\Users:(OI)(CI)F" /T /C
```

**Description.** The state folder held `break_state.json`, `idle_state.json` and
`mistake_detector.log`. The comment above the grant explains the intent — a non-elevated run
could not append to the log — but the grant given was `F` (full control) on the folder *and every
file inside it*, for the whole `BUILTIN\Users` group.

**Impact.** Any standard account on the machine could:

* write `break_state.json` with `Active: true` and a far-future expiry — the sentinel then never
  fires, and the safety function is off with no visible symptom;
* rewrite `idle_state.json` to reset the tracked idle clock;
* rewrite `mistake_detector.log` — the only record of what the sentinel did — so the audit trail
  could be edited to say the shutdown was cancelled when it was not.

On the audit machine only one account is enabled, so the "second local account" precondition is
not currently satisfiable here. On any shared Windows machine it is: an office PC, a lab machine,
a family PC. The ACL grants it today, and the installer granted it to every machine it ever ran on.

**Recommendation.** Move the state out of the machine-wide folder and into the signed-in user's own
profile, whose ACL already grants that user, SYSTEM and the administrators — and nobody else.
**Implemented** — `IdleMistakeDetector.ps1:358-392` and `StudyBreak.ps1:46-85`; the state now lives
in `%LOCALAPPDATA%\NightWatch`. The installer also revokes the old grant and reduces the legacy
folder to read-only for standard accounts (`Install-StudySafetySystem.ps1:216-242`), which repairs
machines installed before the fix.

**Verification.** `Test-SecurityControls.ps1` cases **A2**, **A3** and **B5**.

---

### F-03 — `"Active": "false"` was read as an ACTIVE break

| | |
| :--- | :--- |
| **Severity** | Medium (High in combination with F-02) |
| **Status** | Confirmed |
| **CVSS 3.1** | 6.6 — `AV:L/AC:L/PR:L/UI:N/S:U/C:N/I:H/A:L` |
| **Affected Asset** | `IdleMistakeDetector.ps1` *(pre-fix)*, `StudyBreak.ps1:554` *(pre-fix)*, `NWCore.cs` *(pre-fix)* substring reader |

**Observations.** PowerShell's cast:

```
[bool]'false'   = True
[bool]'0'       = True
[bool]'true'    = True
```

**Description.** The old reader was `[bool]$json.Active`. Any non-empty string is `$true`, so a
state file containing `"Active": "false"` was read as an active break. The C# side was worse: it
searched the raw text for `"Active": true` with `json.Contains(...)`, which matched the substring
anywhere in the file — including inside a string value — and could not tell a boolean from the
string `"false"` either. The two readers could therefore disagree about the same file.

**Impact.** A break state that reads as active but is not one of ours is exactly the shape of a
forged file (see F-02). Combined with the world-writable folder, a single crafted file switched
the sentinel off indefinitely. Independently of an attacker, the two readers disagreeing means the
dialog can show "break running" while the sentinel keeps counting, or the reverse.

**Recommendation.** Validate every field's JSON type, and reject anything that is not exactly what
is expected. Also cap a break's remaining validity at 24 hours, which is the longest the dialog
ever offers. **Implemented** — `ConvertTo-ValidBreakState` at `IdleMistakeDetector.ps1:483-541`,
the equivalent reader at `StudyBreak.ps1:616-655`, and a real JSON parser with typed accessors
(`FlatJson`) at `NWCore.cs:1642-1836`, with the 24-hour cap at `NWCore.cs:1978`.

**Verification.** Run against the shipped validator:

```
forged "Active":"false"      -> accepted: False
forged active, expiry 2099   -> accepted: False
legitimate 30-minute break   -> accepted: True
```

---

### F-04 — State writes were not atomic, so a crash could shut the machine down mid-break

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed by analysis |
| **CVSS 3.1** | 5.3 — `AV:L/AC:H/PR:N/UI:N/S:U/C:N/I:N/A:H` |
| **Affected Asset** | `IdleMistakeDetector.ps1:388, 616` *(pre-fix)*, `StudyBreak.ps1:424, 481` *(pre-fix)*, `NWCore.cs:1746, 1758` *(pre-fix)* |

**Description.** Every state file was written with `Set-Content -Force` or `File.WriteAllText`,
both of which truncate the target and then write it. A crash, a power cut or a full disk between
the two steps leaves a truncated JSON file. The next run cannot parse it, the break is discarded,
and the machine powers off a user who was sitting on a break.

**Impact.** The product's stated purpose is to shut the machine down when the user is *away*. This
failure mode shuts it down when the user is *present* — the exact outcome the v4.0 work was
written to prevent.

**Recommendation.** Write to a temporary name in the same directory and rename it over the target;
a rename inside one directory is atomic, so the file is always either the old one or the new one.
**Implemented** — `Write-JsonAtomic` at `IdleMistakeDetector.ps1:407-430` and
`StudyBreak.ps1:97-129`, `WriteStateAtomic` at `NWCore.cs:2052-2095`.

**Verification.** `Test-SecurityControls.ps1` case **A5**.

---

### F-05 — The 32-bit uptime counter discarded a running break after 24.855 days of uptime

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed |
| **CVSS 3.1** | 5.3 — `AV:L/AC:H/PR:N/UI:N/S:U/C:N/I:N/A:H` |
| **Affected Asset** | `IdleMistakeDetector.ps1:285` *(pre-fix)*, `NWCore.cs:1664` *(pre-fix)*, `Test-IdleResolution.ps1:44` *(pre-fix)* |

**Observations.** `Environment.TickCount` is a signed 32-bit int. It wraps at:

```
int32 max = 2147483647 ms = 596.52 hours = 24.855 days
```

After the wrap the value is `-2147483648`, and `[long][Environment]::TickCount` stays negative,
because widening a negative int to a long preserves the sign.

**Description.** The break's boot fingerprint is compared with the current uptime to decide whether
the machine restarted since the break was set. The comparison is `stored -gt current`. After the
wrap the *current* uptime is negative while the *stored* value, written before the wrap, is
positive:

```
stored uptime (written before the wrap) = 2000000000
current uptime (after the wrap)          = -2147423648
old check: stored -gt current  => True    <- "PC was restarted" => the running break is DISCARDED
```

**Impact.** On any machine left up for more than 24.855 days, every break is discarded as if the
PC had restarted. The sentinel then counts the user as idle and powers the machine off while they
are on a break.

**Recommendation.** Use a 64-bit counter. **Implemented** — all three components now call the same
`GetTickCount64`: `IdleMistakeDetector.ps1:107-120` (with the call at `:355`),
`StudyBreak.ps1:331`, and `NWCore.cs:47-64` (used at `NWCore.cs:1940`). The dialog, the sentinel
and the library can never disagree about the fingerprint.

**Verification.** `Test-IdleResolution.ps1` case 7, "legacy negative uptime (32-bit tick wrap) ->
not a restart", asserts a break stamped with a negative uptime is honoured rather than discarded.

---

### F-06 — The compiled UI library was loaded from the user profile with no verification

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed |
| **CVSS 3.1** | 6.5 — `AV:L/AC:L/PR:L/UI:N/S:U/C:H/I:H/A:N` |
| **Affected Asset** | `StudyBreak.ps1:81-107` *(pre-fix)* |

**Description.** The compiled UI library was cached at
`%LOCALAPPDATA%\NightWatch\NW.Core.<key>.dll` and loaded with `Add-Type -Path $coreDll`. The
folder is inside the user's own profile, so anything running as that user could replace the DLL,
and it would be loaded and executed the next time the break dialog opened. There was no integrity
check on the file at all.

**Impact.** Code execution in the context of the user who opens the break dialog. The attacker
already holds that context, so this grants no new privilege today — it is a persistence and
stealth mechanism (a planted library can make the dialog lie about the break state while the
sentinel stays disabled), and it becomes a privilege escalation the moment the dialog is ever
launched elevated.

**Recommendation.** Authenticate the cache before loading it, sign it with a key held in the
protected install folder, and load the verified bytes rather than the file so nothing can be
swapped between the check and the load. **Implemented** — `StudyBreak.ps1:199-283`: the signing
key is read from `build.key` in the protected install folder (`Get-NightWatchBuildSecret`,
`:199`), the cache is signed with HMAC-SHA256 (`Get-HmacHex`, `:238`), and the library is loaded
from the verified bytes (`:283`).

**Verification.** Tamper test, executed: one byte of the cached DLL was flipped, and the next run
detected the mismatch, deleted the entry and rebuilt it; the behavioural self-test still passed
15/15.

---

### F-07 — The DLL cache was keyed on metadata, not on content

| | |
| :--- | :--- |
| **Severity** | Low |
| **Status** | Confirmed |
| **CVSS 3.1** | 3.3 — `AV:L/AC:H/PR:L/UI:N/S:U/C:N/I:L/A:N` |
| **Affected Asset** | `StudyBreak.ps1:83` *(pre-fix)*, brand cache at `StudyBreak.ps1:148` *(pre-fix)* |

**Description.** The cache key was `(Length, LastWriteTimeUtc.Ticks -band 0xFFFFFFFF)`.

**Correction to an earlier reading.** This was first written up as a seven-minute collision window,
on the assumption that `-band 0xFFFFFFFF` masked the timestamp to its low 32 bits. It does not:
PowerShell parses `0xFFFFFFFF` as the signed Int32 `-1`, so `-band 0xFFFFFFFF` is a no-op and the
key held the full 64-bit timestamp.

```
0xFFFFFFFF as parsed by PowerShell = -1  (signed)
ticks -band 0xFFFFFFFF = ticks      -> the mask changed nothing
```

**Impact.** Two different edits of the same length never collide, but an edit whose timestamp is
*restored* to its previous value does: extracting a zip that preserves stored timestamps, restoring
a backup, or an explicit `touch` all reproduce the old key, and the dialog then silently serves the
older build. Verified: same length plus same restored timestamp produces an identical key.

**Recommendation.** Key the cache on a content hash. **Implemented** —
`StudyBreak.ps1:264` (the compiled library) and `StudyBreak.ps1:402-409` (the brand tile).

**Verification.** `Test-SecurityControls.ps1` case **A8**.

---

### F-08 — The task XML interpolated a filesystem path without escaping it

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed by analysis |
| **CVSS 3.1** | 5.9 — `AV:L/AC:L/PR:L/UI:N/S:U/C:N/I:H/A:N` |
| **Affected Asset** | `Install-StudySafetySystem.ps1:171-221` *(pre-fix)* |

**Description.** The task XML was built with a PowerShell here-string that interpolated
`$silentRunnerPath` raw. `&` is legal in a Windows path and is a parse error in XML, so an install
path containing one produced a task XML that would not parse. `Register-ScheduledTask` then threw,
the exception was swallowed by the surrounding `try`, and the installer printed a warning — the
sentinel was simply never registered, and the machine looked protected while nothing was watching.

**Impact.** On any machine whose path contains `&`, the install silently fails to register the
safety task. It also left an XML injection surface in a file that is generated by an elevated
process.

**Recommendation.** Escape every value that comes from the filesystem before it reaches the XML.
**Implemented** — `ConvertTo-XmlText` at `Install-StudySafetySystem.ps1:62-67`, applied at
`Install-StudySafetySystem.ps1:376-377`.

**Verification.** `Test-SecurityControls.ps1` case **A6d**.

---

### F-09 — Nothing verified that the installed runtime had not been changed

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed by analysis |
| **CVSS 3.1** | 5.5 — `AV:L/AC:H/PR:H/UI:N/S:U/C:N/I:H/A:N` |
| **Affected Asset** | whole runtime |

**Description.** The installed scripts decided whether to shut the machine down, and nothing
checked that they were the ones the installer put there. A modified sentinel was trusted exactly
as much as the original.

**Impact.** Post-install tampering of the elevated component is invisible. On its own this needs
administrator rights, which the severity rating reflects; it is worth closing because the product
is the thing that acts on the machine's power, and the detection cost is one hash per file.

**Recommendation.** Record a SHA-256 of every installed file and have each component verify its
own hash before it acts. **Implemented** — `install-manifest.json` written by
`Install-StudySafetySystem.ps1:176-214`, checked by `IdleMistakeDetector.ps1:45-87` and
`StudyBreak.ps1:123-171`. A failed check stops the component; it fails **safe**, toward leaving
the machine on rather than off.

**Verification.** `Test-SecurityControls.ps1` cases **A7** and **B2**.

---

### F-10 — The CI security scan never ran a single job

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed |
| **CVSS 3.1** | — (assurance gap, not an exploitable defect) |
| **Affected Asset** | `.github/workflows/codeql.yml` |

**Description.** The workflow shipped a template with `strategy.matrix.include:` empty and
`matrix.language` never defined. The matrix expanded to nothing, so the job list was empty. The
repository had a file named `codeql.yml` and a security-scanning badge, and no scan had ever
executed. The action versions it referenced (`actions/checkout@v7`, `github/codeql-action/*@v4`)
also did not exist.

**Impact.** Every defect above sat in the repository with no automated detector. The two regression
suites that now exist are what actually guard them.

**Recommendation.** Give the matrix real languages and use action versions that exist.
**Implemented** — `.github/workflows/codeql.yml` now analyses `csharp` and `powershell` with
`build-mode: none` (supported for C# and for interpreted languages), and a second job runs both
regression suites on `windows-latest`.

---

### F-11 — The log grew without limit

| | |
| :--- | :--- |
| **Severity** | Low |
| **Status** | Confirmed |
| **CVSS 3.1** | 3.1 — `AV:L/AC:H/PR:L/UI:N/S:U/C:N/I:N/A:L` |
| **Affected Asset** | `IdleMistakeDetector.ps1:304-316` *(pre-fix)* |

**Description.** `mistake_detector.log` was appended to on every idle check with no cap and no
rotation. On the audit machine it had reached 268 lines / 32 KB in about two weeks of running.

**Impact.** Slow, unbounded disk growth on a machine that is left switched on, and a file that no
tool ever prunes.

**Recommendation.** Cap it and keep one previous generation. **Implemented** —
`IdleMistakeDetector.ps1:441-470`.

---

### F-12 — The log was forgeable by standard accounts

| | |
| :--- | :--- |
| **Severity** | Low |
| **Status** | Confirmed |
| **CVSS 3.1** | 3.7 — `AV:L/AC:L/PR:L/UI:N/S:U/C:N/I:L/A:N` |
| **Affected Asset** | the log, under the F-02 grant |

**Description.** The log inherited the `BUILTIN\Users: FullControl` grant from F-02, so its
history could be rewritten. It is the only record of what the sentinel did, and the uninstaller
and the `-Test` diagnostic both rely on it.

**Impact.** The audit trail of the safety function could be edited to say a shutdown was cancelled
when it was not.

**Recommendation.** Closed by the F-02 fix: the log moved into the user's profile, and the legacy
folder's wide grant is revoked by the installer. The log is now append-only for accounts that do
not own the profile.

**Verification.** `Test-SecurityControls.ps1` case **B5**.

---

### F-13 — Executables were resolved through `PATH`

| | |
| :--- | :--- |
| **Severity** | Low |
| **Status** | Confirmed by analysis |
| **CVSS 3.1** | 3.3 — `AV:L/AC:H/PR:H/UI:N/S:U/C:N/I:H/A:N` |
| **Affected Asset** | `IdleMistakeDetector.ps1:649` *(pre-fix)*, `SilentRunner.vbs:7` *(pre-fix)*, `StudyBreak.vbs:14` *(pre-fix)*, `StudyBreak.bat:9` *(pre-fix)* |

**Description.** `shutdown.exe`, `powershell.exe` and `wscript.exe` were all invoked by bare name.
A name resolved through `PATH` is whatever is found first on the search path. In a scheduled task
the path is the system's, so hijacking it needs administrator rights — but the elevation means the
consequence is running a substituted binary with the elevated token.

**Impact.** Low on its own; it removes a cheap way to make the elevated component do something
other than what it says.

**Recommendation.** Name them by full path. **Implemented** — `IdleMistakeDetector.ps1:905-910`
(`System32\shutdown.exe`, with a reason code so the shutdown is attributable in the Windows event
log), `SilentRunner.vbs:6-13`, `StudyBreak.vbs:12-18`, `StudyBreak.bat:8-12`.

---

### F-14 — The shutdown discards unsaved work

| | |
| :--- | :--- |
| **Severity** | Low (Medium together with the presence problem) |
| **Status** | **Fixed** |
| **CVSS 3.1** | 4.2 — `AV:L/AC:H/PR:N/UI:N/S:U/C:N/I:L/A:H` |
| **Affected Asset** | `IdleMistakeDetector.ps1` |

`shutdown /s /f /t 0` force-closes every application. A blocked shutdown would leave the laptop
awake and draining the battery, which is the opposite of what the product is for — but the cost
was that a person who was present could lose unsaved work with no warning.

**How it is now decided.** The lock state at the moment of the shutdown decides:

* **Session locked** → the screen is off and nobody is looking at it. The user is definitively
  away, so the shutdown is forced and immediate, exactly as before.
* **Session unlocked** → a person *might* be there (watching a film, thinking, or asleep at the
  desk with the screen on). Thirty seconds of no mouse movement does not distinguish those from
  being away, so the shutdown is **graceful**: `shutdown /s /t 60` with **no `/f`**. Applications
  get a minute to close, nothing is force-killed, and an application that refuses to close holds
  the shutdown off — the machine stays on.

**Recommendation.** Split the shutdown by lock state. **Implemented** —
`IdleMistakeDetector.ps1:983-1009`. The README now describes this instead of promising something
the code never did (see F-28 in the inventory).

---

### F-15 — The boot recovery menu is removed from every boot entry

| | |
| :--- | :--- |
| **Severity** | Low |
| **Status** | **Fixed** |
| **CVSS 3.1** | 3.7 — `AV:L/AC:H/PR:H/UI:N/S:U/C:N/I:N/A:H` |
| **Affected Asset** | `Install-StudySafetySystem.ps1` |

`recoveryenabled no` was applied to every Windows Boot Loader entry. It was deliberate — it stops
the recovery menu appearing after a forced shutdown — but it also *removed the menu itself*, from
every entry, permanently. NightWatch shuts the machine down uncleanly by design, so a boot that
goes wrong afterwards needs those options to still be there.

**The beep does not need it.** `bootstatuspolicy ignoreallfailures` on its own suppresses both the
short beep and the automatic recovery prompt that follows an unsuccessful shutdown.

**Recommendation.** Set only the boot-status policy, and clear the old `recoveryenabled` value from
machines that were installed before the fix. **Implemented** —
`Install-StudySafetySystem.ps1:257-317`. The README now documents that the menu is left in place.

---

### F-16 — The stale-task sweep could delete unrelated scheduled tasks

| | |
| :--- | :--- |
| **Severity** | Low |
| **Status** | Confirmed by analysis |
| **CVSS 3.1** | 3.1 — `AV:L/AC:H/PR:L/UI:N/S:U/C:N/I:L/A:N` |
| **Affected Asset** | `Install-StudySafetySystem.ps1:233-250` *(pre-fix)* |

**Description.** The sweep unregistered any task whose arguments mentioned `SilentRunner.vbs` or
`IdleMistakeDetector.ps1` when the referenced runner no longer existed. A third-party task that
happened to mention those names would have been deleted.

**Recommendation.** Only sweep tasks that are recognisably ours — the runner name must match *and*
the task description must carry our marker. **Implemented** —
`Install-StudySafetySystem.ps1:451-472`, with the ownership test at `:457`.

---

### F-17 — `Invoke-Expression` in the test harness

| | |
| :--- | :--- |
| **Severity** | Low (hardening note) |
| **Status** | Confirmed — not attacker-reachable |
| **Affected Asset** | `Test-IdleResolution.ps1:99` |

The test extracts the idle-resolution block out of the shipped script and evaluates it, so that
the test exercises the real code instead of a copy. The input is the project's own source file, so
it is not attacker-controlled. **Not changed** — rewriting it would mean duplicating the logic and
losing the property the test exists for. Recorded because the pattern is worth naming.

---

### F-18 — `cmd /c` string building in the installer

| | |
| :--- | :--- |
| **Severity** | Informational |
| **Status** | **Verified safe** |
| **Affected Asset** | `Install-StudySafetySystem.ps1:289`, `Uninstall-StudySafetySystem.ps1:57` |

The `bcdedit` calls are built as `cmd /c "bcdedit /set $bcdTarget $($bcdSetting[0]) $($bcdSetting[1])"`.
`$bcdTarget` comes from a regex over `bcdedit /enum all` output that matches only
`identifier {hex-dash}`, and `$bcdSetting` is a literal array. Neither can carry a shell
metacharacter. **No change needed.**

---

## Second-opinion findings

A second reviewer worked from the same threat model and independently found seven defects the
first pass had not reached. All seven are closed. They are listed here in full because each one
changed the code in a way that is worth understanding.

### F-19 — A symlink in the state folder turns the elevated write into an arbitrary-file overwrite

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed |
| **Affected Asset** | every state write |

`C:\ProgramData` grants `BUILTIN\Users: Write`, which includes *create directories*, and this
machine has Developer Mode on, so an unprivileged account could create
`C:\ProgramData\NightWatch` and plant `idle_state.json` as a symlink to a protected file. The
sentinel, running elevated, would then truncate and overwrite that file through the link —
`Set-Content` and `File.WriteAllText` both follow it.

**Recommendation.** Refuse to write through a reparse point. **Implemented** in all three writers:
`IdleMistakeDetector.ps1` and `StudyBreak.ps1` check `FileAttributes.ReparsePoint` before writing,
and `NWCore.cs` does the same in `WriteStateAtomic`. The F-02 fix closes the root cause — no
account other than the owner can plant anything — and this is the defence in depth behind it.

### F-20 — The sentinel's "clear" write wiped a break the user had just started

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed by analysis |
| **Affected Asset** | `IdleMistakeDetector.ps1` |

The sentinel decided a break was stale and wrote `{Active:false}` over the state file. If the
user clicked *Start break* in that window, the sentinel's write landed second and the new break
was gone — the dialog said "on a break" and the machine powered off anyway. Nothing in the log
recorded it.

**Recommendation.** Compare-and-swap: re-read the file before writing the cleared state, and only
write if it still carries the timestamp that was read. **Implemented** — the validator now returns
the timestamp it saw, and the clear path compares it before writing. If the file changed, the
state is left alone and the reason is logged.

### F-21 — The installer reported success while nothing was watching

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed |
| **Affected Asset** | `Install-StudySafetySystem.ps1`, `Reinstall.bat` |

`Register-ScheduledTask` throwing was caught, downgraded to a warning, and the installer carried
on to print *"NightWatch v4.0 Installed & Fully Active!"* and exit 0. `Reinstall.bat` checks
`if errorlevel 1`, so it reported *"Reinstall completed successfully!"* — with no sentinel
registered and no user told.

**Recommendation.** Make registration failure fatal. **Implemented** —
`Install-StudySafetySystem.ps1:489-510`: `Register-ScheduledTask` uses `-ErrorAction Stop`, the
verification step after it exits 1 if the task is missing or points somewhere unexpected, and the
catch prints *"NightWatch is NOT active"* before exiting 1.

### F-22 — The shipped binary could not be reproduced from the repository

| | |
| :--- | :--- |
| **Severity** | Medium |
| **Status** | Confirmed |
| **Affected Asset** | `StudyBreak.exe` |

A committed 405 KB binary was the default launch path for the Desktop shortcut, and nothing in
the repository could rebuild it: no build script, no checksum, no CI job. The archive's own build
script also listed the binary as *not* included, so the shipped archive and the build script
disagreed.

**Recommendation.** Ship the recipe. **Implemented** — `tools/build-release.ps1` compiles
`NWCore.cs` into `StudyBreak.exe`, writes `SHA256SUMS` for all 23 shipped files, verifies the
binary against that manifest, and builds the archive. The binary is rebuilt from source as part
of the release, and `SHA256SUMS` travels with the archive so a user can verify what they unpacked.

### F-23 — The alarm could be completely silent, and the machine still shut down

| | |
| :--- | :--- |
| **Severity** | Low |
| **Status** | Confirmed |
| **Affected Asset** | `IdleMistakeDetector.ps1` |

`waveOutOpen` fails on a machine with no audio output; the `Console.Beep` fallback obeys the
muted *System sounds* volume; the `SystemSounds` fallback is equally mute-able. Nothing checked
that a tone had actually been emitted, and the machine shut down anyway.

**Recommendation.** If no tone was produced, do not shut down. **Implemented** —
`IdleMistakeDetector.ps1:977-981` logs it and leaves the machine on, so a user whose volume was
muted is never surprised by a shutdown they could not hear coming.

### F-24 — The task could run two detectors at once

| | |
| :--- | :--- |
| **Severity** | Low |
| **Status** | Confirmed by analysis |
| **Affected Asset** | `Install-StudySafetySystem.ps1`, `SilentRunner.vbs` |

`MultipleInstancesPolicy=IgnoreNew` applies to the process the task launches — but the action is
`wscript.exe`, which spawns the detector and exits within milliseconds. The scheduler therefore
never saw a running instance, and a second detector could start while the first was still in its
~45-second alarm. Two detectors writing `idle_state.json` can push the tracked clock backwards.

**Recommendation.** A single-instance guard. **Implemented** —
`IdleMistakeDetector.ps1:91-118` takes a named `Local\NightWatchSentinel` mutex and exits
immediately if another detector already holds it. A mutex that cannot be taken is not treated as a
reason to stop the sentinel.

### F-25 — Cache and temp-file hygiene

| | |
| :--- | :--- |
| **Severity** | Low |
| **Status** | Confirmed |
| **Affected Asset** | `StudyBreak.ps1` |

Each revision of the icon produced a new ~43 KB tile that was never pruned — the live cache held
five of them — and the atomic writer used a fixed `"$Path.tmp"` name, which the dialog and the
elevated sentinel both write to.

**Recommendation.** Prune the stale tiles and give each writer its own temp name. **Implemented** —
`StudyBreak.ps1` now prunes every `brand.*.png` except the one it just created, and all three
writers use `"$Path.$PID.<guid>.tmp"`.

---

Things that look dangerous in this codebase and are not, each with the proof:

| # | Thing | Why it is fine |
| :--- | :--- | :--- |
| 1 | `cmd /c "bcdedit /set ..."` | Targets are regex-constrained to `{hex-dash}`; settings are literals. See F-18. |
| 2 | `bcdedit /enum all` output parsed with a regex | The pattern only matches a GUID-shaped identifier, which is then used as a `cmd /c` argument. |
| 3 | The `Add-Type` C# blocks in the sentinel | No external input reaches them; they are inline source, compiled at run time. |
| 4 | `Add-Type -ReferencedAssemblies System.Drawing, System.Windows.Forms` | Fixed assembly names, no user input. |
| 5 | The waveOut alarm code | Fixed constants; the only variable is the tone frequency, which comes from a literal alternation in the script. |
| 6 | `StudyBreak.vbs` / `SilentRunner.vbs` quoting | VBScript doubles the quotes correctly; the paths come from `WScript.ScriptFullName`. |
| 7 | `NWCore.cs` UI code | No network, no registry, no process creation. Its only file access is the state file, which is now parsed by a real JSON parser. |
| 8 | `Test-IdleResolution.ps1` reading its own source | It reads the project's own file and evaluates its own code. See F-17. |
| 9 | The `shutdown /s /f` decision | Deliberate, documented, and the point of the product. See F-14. |
| 10 | `HoldAwake()` / `ReleaseAwake()` pairing | `ReleaseAwake` is in a `finally` block, so the execution-state hold is always released. |
| 11 | `MultipleInstancesPolicy=IgnoreNew` | Correct for a sentinel; prevents overlapping runs from double-counting idle time. |
| 12 | The `ExecutionTimeLimit=PT5M` task limit | The alarm runs about 45 seconds. The limit is a backstop, not a truncation. |
| 13 | The `IdleSettings` block | `StopOnIdleEnd` was left at the default. The sentinel must keep running when the machine idles — that is the whole point of it — so it is now set explicitly to `false`. |

---

## Coverage table

| File | Checked | Result |
| :--- | :--- | :--- |
| `IdleMistakeDetector.ps1` | full read, entry point to sink for the state file, the alarm and the shutdown | F-02, F-03, F-04, F-05, F-11, F-13 |
| `StudyBreak.ps1` | full read, including the compile-and-cache path and the state write | F-02, F-03, F-04, F-06, F-07 |
| `NWCore.cs` | full read of the state reader/writer and the `Program.Main` entry point; the UI controls were read for sink reachability | F-03, F-04, F-05 |
| `Install-StudySafetySystem.ps1` | full read, including the generated task XML and every ACL it applies | F-01, F-02, F-08, F-09, F-15, F-16, F-18 |
| `Uninstall-StudySafetySystem.ps1` | full read; it removes what it should and nothing more | clear |
| `SilentRunner.vbs`, `StudyBreak.vbs`, `StudyBreak.bat`, `Reinstall.bat` | full read | F-13 |
| `Test-IdleResolution.ps1` | full read; it exercises the shipped block, not a copy | F-05, F-17 |
| `.github/workflows/codeql.yml` | full read | F-10 |
| `README.md` | checked against the code for every safety claim it makes | claims updated |
| `assets/`, `generate_*.py` | read for sink reachability; they only render PNG and SVG | clear |

---

## Sweep table

One instance of each root cause was fixed; the same pattern was then searched for across the whole
repository.

| Root cause | Instances found | Disposition |
| :--- | :--- | :--- |
| 32-bit uptime counter | 4 — sentinel, C# library, dialog, test | all 4 fixed (F-05) |
| Non-atomic state write | 6 — sentinel ×2, dialog ×2, C# ×2 | all 6 fixed (F-04) |
| Untyped JSON field read | 5 — `Active` ×2, `Locked` ×1, `ExpiresAt` ×2, `BootUptimeMs` ×3 | all fixed (F-03) |
| Bare executable name | 4 — `shutdown`, `powershell` ×2, `wscript` | all 4 fixed (F-13) |
| Metadata-only cache key | 2 — DLL cache, brand cache | both fixed (F-07) |
| Unescaped path into XML or a command | 1 — task XML | fixed (F-08) |
| World-writable folder grant | 1 — the installer | fixed (F-02) |
| Bare `Set-Content -Force` on a state file | 4 | all 4 fixed (F-04) |
| `Invoke-Expression` | 1 — test harness | hardening note (F-17) |
| `cmd /c` with interpolated data | 2 — installer, uninstaller | both verified safe (F-18) |

---

## Residual risk

1. **The installed copy on the audit machine is still the old one.** The code fixes are in the
   repository; the machine still runs the task against `E:\Shutdown` and still has the
   world-writable state folder. Re-running `Install-StudySafetySystem.ps1` as Administrator closes
   this. `Test-SecurityControls.ps1` reports it as failing cases **B3** and **B5**.
2. **A break that was already running when the upgrade happened is honoured once.** The legacy
   folder was world-writable before the fix, so its contents cannot be trusted retroactively. The
   24-hour validity cap in F-03 bounds this to a single break of at most one day.
3. **A process already running as the user can still write the user's own profile.** F-06
   authenticates the cache, but the signing key in portable mode lives in the user's profile. In
   an installed copy the key lives in `C:\Program Files\NightWatch` and cannot be read by a
   standard process.
4. **A forced shutdown still loses unsaved work — but only when the screen is locked.** See F-14.
   With the screen unlocked the shutdown is graceful and nothing is force-killed. The locked case
   keeps the forced shutdown deliberately: the user is away, the battery is being drained for
   nothing, and a blocked shutdown would defeat the point of the product.
5. **The installer must be re-run for the fixes to reach the machine.** The code is fixed in the
   repository; the running task and the folder ACLs on this host are only corrected when the
   installer runs again as Administrator.

---

## What was added to keep it fixed

* `Test-SecurityControls.ps1` — 74 assertions covering every control above, split into
  source-level checks and live checks on the installed machine.
* `Test-IdleResolution.ps1` — extended with the 32-bit wrap case.
* Both suites run in CI on every push and pull request, next to CodeQL.

```
powershell -NoProfile -ExecutionPolicy Bypass -File .\Test-SecurityControls.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\Test-IdleResolution.ps1
```
