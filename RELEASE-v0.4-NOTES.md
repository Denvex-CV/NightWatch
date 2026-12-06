NightWatch v0.4 — a security release
====================================

This release is the result of a full white-box security audit of NightWatch. Two
independent audits were run against the source, their findings merged and
deduplicated, and all 39 distinct findings were fixed. The full report, with the
evidence for every one of them, is in SECURITY-AUDIT-v4.1.md.

What changed for you
--------------------

* NightWatch now installs itself into C:\Program Files\NightWatch instead of
  running out of whatever folder you unpacked the zip into, and the scheduled
  task runs from there. Before, the task ran elevated against a script in a
  folder you could edit, which meant anything running as you could have its own
  code executed with administrator rights.

* Every installed file now has a recorded SHA-256, and both the sentinel and the
  break dialog check their own hash before they act. A modified copy is refused
  instead of being trusted to decide whether your machine powers off.

* Your break state moved from C:\ProgramData\NightWatch to
  %LOCALAPPDATA%\NightWatch. The old folder was granted to every account on the
  machine, so any local user could switch the safety function off by editing a
  JSON file. The state is now private to your user account.

* The break state is checked field by field. "Active": "false" used to be read
  as true, because PowerShell treats any non-empty string as true — a corrupted
  or edited file could silently disable the sentinel.

* State files are written atomically. A crash during a write used to leave a
  half-written file, which was then read as "no break" — and the machine shut
  down while you were on a break.

* The uptime counter is 64-bit now. On a machine that had been up for more than
  24.8 days, the old 32-bit counter wrapped and every running break was thrown
  away as if the PC had restarted.

* How the machine shuts down depends on whether you are there. With the screen
  LOCKED you are away, so the shutdown is forced and immediate. With the screen
  UNLOCKED you might be sitting in front of it, so the shutdown is graceful:
  applications get 60 seconds to close, nothing is force-killed, and an app with
  unsaved work can hold the shutdown off.

* If the alarm cannot make any sound — no audio output, or the system volume
  muted — NightWatch leaves the machine on instead of shutting it down after a
  warning you could not hear.

* Only one detector runs at a time now, so two of them can no longer race on
  the idle clock and reset the 30-minute threshold.

* The installer now fails loudly. It used to print "NightWatch Installed &
  Fully Active!" and exit successfully even when the scheduled task could not
  be registered, so you could believe the machine was protected while nothing
  was watching.

* The Windows recovery menu is no longer deleted from your boot entries. The
  dirty-boot beep is still suppressed, but the menu is left in place, because
  NightWatch shuts the machine down uncleanly and you need those options if a
  boot ever goes wrong afterwards.

* The compiled dialog now ships with a build recipe and a SHA256SUMS manifest,
  so the binary you run can be traced back to the source it was built from.

* The installer now reads the ACL back after applying it and fails if a
  standard account can still write - or if it went too far and made the files
  unreadable. Both mistakes happened during the first run of the new installer
  and are now caught by the check.
Upgrading
---------

Run the installer again from an elevated PowerShell window:

    powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-StudySafetySystem.ps1

The installer now exits with an error if the task cannot be registered, so you
will know either way. Existing installs are repaired as part of the run: the old
shared state folder is locked down and the recovery-menu setting is undone.

Verify it with:

    powershell -NoProfile -ExecutionPolicy Bypass -File .\Test-SecurityControls.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Test-IdleResolution.ps1

Both suites also run automatically on every push and pull request, next to
CodeQL for the C# and PowerShell sources.

One trade-off worth stating plainly
-----------------------------------

NightWatch measures activity, not presence. If you are at the desk watching a
film and do not touch the mouse or keyboard for 30 minutes, the countdown runs.
With the screen unlocked the shutdown is graceful and your unsaved work is safe,
but the machine will still shut down. Use a break before you step away.
