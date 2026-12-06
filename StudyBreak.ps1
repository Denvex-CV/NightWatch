<#
.SYNOPSIS
    NightWatch Study Break - launcher.
.DESCRIPTION
    The dialogs themselves live in NWCore.cs, which is compiled once into
    %LOCALAPPDATA%\NightWatch\NW.Core.<hash>.dll and loaded from there on
    every later run. The C# compiler is therefore only ever invoked when the
    source actually changes.

    The user interface used to be built by this script instead. That works,
    but PowerShell has to create every control and every table cell through
    its own adapter at run time, which measured at about 420ms per dialog.
    The same layout written in C# costs about 40ms, and this file stays small
    enough to parse instantly.

    What is left here is the part that genuinely belongs to the script:
      - loading the compiled library,
      - the brand icon,
      - the break state in C:\ProgramData\NightWatch\break_state.json,
      - the -SelfTest and -Capture harnesses.

    The break_state.json contract is unchanged, so IdleMistakeDetector.ps1
    keeps working exactly as before:
        Active, Timestamp, Mode, DurationMinutes, ExpiresAt, BootUptimeMs

.PARAMETER SelfTest
    Render each dialog to a PNG and run the behavioural self-check, then
    exit, without interaction.
.PARAMETER Capture
    Show each dialog and photograph the real screen instead of using
    DrawToBitmap, then exit. Transparent controls composite differently in
    a live window than they do under WM_PRINT, so -SelfTest can pass while
    the dialog shows a black block on screen. Run this before trusting a
    change that touches backgrounds or the timing card.
.PARAMETER OutDir
    Destination folder for -SelfTest and -Capture output. Defaults to %TEMP%.
#>
[CmdletBinding()]
param(
    [switch]$SelfTest,
    [switch]$Capture,
    [string]$OutDir = $env:TEMP
)

# -----------------------------------------------------------------
# WHERE THE STATE LIVES
#
# The state used to live in C:\ProgramData\NightWatch, a MACHINE-WIDE
# folder that the installer had to open up to BUILTIN\Users so a
# non-elevated run could append to the log. That grant let any local
# account rewrite break_state.json - and a forged "Active": true with a
# far-future expiry switches the sentinel off for good.
#
# The state now lives in the signed-in user's own profile, where the
# ACL already grants write access to that user, SYSTEM and the
# administrators - and to nobody else. The legacy folder is still read
# once, so a break that is already running survives the move.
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

# Boot-session fingerprint: uptime in ms. Resets on restart/shutdown,
# keeps growing across sleep/hibernate.
#
# The real value is taken from NW.Uptime just after the UI library is
# loaded, so it comes from the same GetTickCount64 call the sentinel
# uses. Environment.TickCount is a signed 32-bit int that wraps every
# 24.8 days, and the wrapped value stays negative when cast to [long] -
# which makes every "is this break still from the current boot session?"
# comparison fail the wrong way.
$bootUptimeMs = 0

# -----------------------------------------------------------------
# ATOMIC STATE WRITES
#
# Set-Content truncates the file and then writes it, so a crash
# between the two steps leaves a half-written JSON file. The break
# state is then unreadable, the break is thrown away, and the machine
# shuts down a user who is sitting on a break. Writing to a temporary
# name in the same folder and moving it over the target means the file
# is either the old one or the new one, never half of either.
# -----------------------------------------------------------------
function Write-JsonAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Object
    )
    # Refuse to write through a reparse point. A symlink planted in a
    # writable folder would otherwise turn this write into an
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
    # A UNIQUE temp name. The dialog and the elevated sentinel both write
    # the same state file, and a fixed name means one can move the
    # other's half-written content into place.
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
        # The fallback is NOT atomic - there is a window where the state
        # file does not exist, and a reader in that window sees "no
        # break". It is flagged so it can never fail silently again.
        $script:WriteJsonAtomicUsedFallback = $true
        [Console]::Error.WriteLine("NightWatch: the atomic state write fell back to a non-atomic move for '$Path' - $($_.Exception.Message)")
        try { Remove-Item -LiteralPath $Path -Force -ErrorAction Stop } catch {}
        [System.IO.File]::Move($tmp, $Path)
    }
}

Add-Type -AssemblyName System.Windows.Forms | Out-Null
Add-Type -AssemblyName System.Drawing | Out-Null
[System.Windows.Forms.Application]::EnableVisualStyles()

# -----------------------------------------------------------------
# INTEGRITY CHECK
#
# When NightWatch is installed, the runtime lives in a folder only
# administrators can write, and the installer records a SHA-256 of
# every file in install-manifest.json. This script verifies its own
# hash before it opens any dialog, so a tampered copy of the launcher
# is refused instead of being trusted with the break state.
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
    $prop = $manifest.PSObject.Properties['StudyBreak.ps1']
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
    # Fail SAFE, not open: this launcher never writes a break state it
    # cannot vouch for.
    try {
        [void][System.Windows.Forms.MessageBox]::Show(
            "NightWatch failed its integrity check and will not run.`n`nThe file $($PSCommandPath) does not match the copy the installer recorded.`n`nRe-run the installer to restore a verified copy.",
            "NightWatch - integrity check failed",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error)
    } catch {}
    exit 3
}

# ==================================================================
# Load the compiled UI library.
#
# Add-Type shells out to the C# compiler, so the library was being rebuilt
# on EVERY launch: ~2s on an idle machine and 10s or more when the CPU is
# busy (which is exactly when the user is least patient). The compiled
# assembly is cached under %LOCALAPPDATA%\NightWatch and keyed by a hash
# of the source, so the first run compiles and every later run just loads
# a DLL. Editing NWCore.cs changes the hash and rebuilds it.
#
# The cache is keyed by the CONTENT of NWCore.cs, not by its size and
# timestamp. The old key was (Length, LastWriteTimeUtc.Ticks -band
# 0xFFFFFFFF) - and the low 32 bits of a 64-bit tick count repeat every
# 429 seconds, about seven minutes. Two edits of the same file length
# inside that window produced the SAME key, so the dialog silently ran
# the older build.
#
# The cached DLL is also authenticated before it is loaded. It lives in
# the user's own profile, and anything running as that user can write
# there; loading an unauthenticated file from there means anything that
# gets code onto the machine runs inside the break dialog. The DLL is
# therefore signed with a key held in the protected install folder, and
# the load happens from the verified bytes rather than from the file, so
# nothing can be swapped in between the check and the load.
# ==================================================================
function Get-NightWatchBuildSecret {
    # The signing key lives in the protected install folder when
    # NightWatch is installed, so a process that can write the user's
    # cache directory still cannot forge a cache entry.
    $protected = Join-Path $PSScriptRoot "build.key"
    if (Test-Path -LiteralPath $protected) {
        try {
            $v = (Get-Content -LiteralPath $protected -Raw -ErrorAction Stop).Trim()
            if ($v) { return $v }
        } catch {}
    }
    # Portable mode (running straight out of the extracted zip): a
    # per-user key. This still stops other local accounts from poisoning
    # the cache. It cannot stop a process already running as this user -
    # nothing stored in the user's own profile can.
    $userKey = Join-Path $dataDir "build.key"
    try {
        if (Test-Path -LiteralPath $userKey) {
            $v = (Get-Content -LiteralPath $userKey -Raw -ErrorAction Stop).Trim()
            if ($v) { return $v }
        }
        $bytes = New-Object byte[] 32
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
        $hex = ([BitConverter]::ToString($bytes)).Replace('-', '')
        [System.IO.File]::WriteAllText($userKey, $hex)
        return $hex
    } catch {
        return "nightwatch-portable-fallback-key"
    }
}

function Get-Sha256Hex {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-HmacHex {
    param([string]$Secret, [byte[]]$Bytes)
    $key = [System.Text.Encoding]::UTF8.GetBytes($Secret)
    $h = New-Object System.Security.Cryptography.HMACSHA256 (,$key)
    try { return ([BitConverter]::ToString($h.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $h.Dispose() }
}

if (-not ('NW.Theme' -as [type])) {
    $coreFile = Join-Path $PSScriptRoot "NWCore.cs"
    if (-not (Test-Path -LiteralPath $coreFile)) {
        throw "NWCore.cs not found next to this script. NightWatch cannot start without it."
    }

    $localApp = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } elseif ($env:USERPROFILE) { Join-Path $env:USERPROFILE "AppData\Local" } else { $env:TEMP }
    $coreDir = Join-Path $localApp "NightWatch"
    if (-not (Test-Path -LiteralPath $coreDir)) {
        try { New-Item -ItemType Directory -Path $coreDir -Force | Out-Null } catch {}
    }

    $buildSecret = Get-NightWatchBuildSecret

    # Content hash of the source. Reading and hashing 79 KB costs well
    # under a millisecond - it used to be skipped in favour of a metadata
    # key that was both wrong and forgeable.
    $coreBytes = [System.IO.File]::ReadAllBytes($coreFile)
    $sourceHash = Get-Sha256Hex $coreBytes
    $coreKey = $sourceHash.Substring(0, 32)
    $coreDll = Join-Path $coreDir "NW.Core.$coreKey.dll"
    $coreSig = Join-Path $coreDir "NW.Core.$coreKey.sig"

    $loaded = $false
    if ((Test-Path -LiteralPath $coreDll) -and (Test-Path -LiteralPath $coreSig)) {
        $verified = $null
        try {
            $expected = (Get-Content -LiteralPath $coreSig -Raw -ErrorAction Stop).Trim()
            $verified = [System.IO.File]::ReadAllBytes($coreDll)
            $ok = ((Get-HmacHex $buildSecret $verified) -eq $expected)
        } catch {
            $ok = $false
        }
        if ($ok) {
            try {
                # Load the bytes that were just verified, not the file, so
                # nothing can be swapped in between the check and the load.
                [void][System.Reflection.Assembly]::Load($verified)
                $loaded = $true
            } catch {
                $loaded = $false
            }
        }
        if (-not $loaded) {
            # Tampered, truncated or stale cache entry: drop it and rebuild.
            try { Remove-Item -LiteralPath $coreDll -Force -ErrorAction Stop } catch {}
            try { Remove-Item -LiteralPath $coreSig -Force -ErrorAction Stop } catch {}
        }
    }
    if (-not $loaded) {
        $coreSource = [System.Text.Encoding]::UTF8.GetString($coreBytes)
        $staging = "$coreDll.new"
        try {
            try { Remove-Item -LiteralPath $staging -Force -ErrorAction Stop } catch {}
            Add-Type -ReferencedAssemblies System.Drawing, System.Windows.Forms `
                -OutputAssembly $staging -OutputType Library -TypeDefinition $coreSource
            $built = [System.IO.File]::ReadAllBytes($staging)
            $sig = Get-HmacHex $buildSecret $built
            [System.IO.File]::WriteAllBytes($coreDll, $built)
            [System.IO.File]::WriteAllText($coreSig, $sig)
            try { Remove-Item -LiteralPath $staging -Force -ErrorAction Stop } catch {}
            [void][System.Reflection.Assembly]::Load($built)
            $loaded = $true
        } catch {
            # Could not write or load the cache (read-only profile, locked
            # file): compile in memory so the UI still works.
            try { Remove-Item -LiteralPath $staging -Force -ErrorAction Stop } catch {}
            Add-Type -ReferencedAssemblies System.Drawing, System.Windows.Forms -TypeDefinition $coreSource
        }
    }

    # Every revision of NWCore.cs gets its own DLL, so the cache grows a file
    # at a time. Drop the ones this run did not need. The DLL that is loaded
    # right now is locked by Windows, so its own delete fails and is ignored.
    try {
        Get-ChildItem $coreDir -Filter "NW.Core.*" -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne (Split-Path $coreDll -Leaf) -and $_.Name -ne (Split-Path $coreSig -Leaf) } |
            ForEach-Object { try { Remove-Item $_.FullName -Force -ErrorAction Stop } catch {} }
    } catch {}
}

[NW.Theme]::DetectReducedMotion()

# The boot-session fingerprint, taken from the same GetTickCount64 call
# the sentinel uses so the two always agree on it.
$bootUptimeMs = [NW.Uptime]::Ms

# ==================================================================
# Brand assets
#
# The real NightWatch icon lives in assets/. The header shows the
# crescent-and-pause mark cropped out of it - the same mark that is in
# the small frames of icon.ico, so the dialog and the Desktop shortcut
# show the same artwork.
#
# The finished tile is cached next to the compiled library: decoding
# an 818x818 PNG and rounding its corners on every launch costs far
# more than the icon is worth, and after the first run the cache is a
# 128x128 PNG that loads in a couple of milliseconds.
# ==================================================================
$script:AssetsDir = if ($PSScriptRoot) { Join-Path $PSScriptRoot "assets" } else { Join-Path (Get-Location).Path "assets" }

function Get-BrandImage {
    $iconPath = Join-Path $script:AssetsDir "icon.png"
    if (-not (Test-Path $iconPath)) { return $null }
    try {
        $localApp = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } elseif ($env:USERPROFILE) { Join-Path $env:USERPROFILE "AppData\Local" } else { $env:TEMP }
        $cacheDir = Join-Path $localApp "NightWatch"
        if (-not (Test-Path $cacheDir)) {
            try { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null } catch {}
        }

        # Content hash of the icon, for the same reason the compiled
        # library is keyed by content: the old key used the low 32 bits
        # of the file timestamp, which repeats every 429 seconds, so an
        # edit inside that window kept serving the old tile.
        $iconBytes = [System.IO.File]::ReadAllBytes($iconPath)
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { $iconHash = ([BitConverter]::ToString($sha.ComputeHash($iconBytes))).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
        $iconKey = $iconHash.Substring(0, 32)

        # v3 is part of the name on purpose: the key covers the SOURCE image
        # only, so without a version tag a changed crop would keep serving
        # the stale tile from the cache.
        $cached = Join-Path $cacheDir ("brand.v3.$iconKey.png")

        # Prune the tiles from earlier revisions. Each change to icon.png
        # produces a new ~43 KB tile, and without this they accumulate in
        # the user's profile forever - the live cache had five of them.
        try {
            Get-ChildItem $cacheDir -Filter "brand.*.png" -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -ne (Split-Path $cached -Leaf) } |
                ForEach-Object { try { Remove-Item $_.FullName -Force -ErrorAction Stop } catch {} }
        } catch {}
        if (Test-Path $cached) {
            try { return New-Object System.Drawing.Bitmap($cached) } catch {}
        }

        $src = New-Object System.Drawing.Bitmap($iconPath)
        try {
            $w = $src.Width; $h = $src.Height
            # The WHOLE artwork, not the crescent-and-pause crop: this is the
            # same picture the Desktop shortcut shows, so the header and the
            # shortcut are the same icon.
            $crop = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
            $tile = New-Object System.Drawing.Bitmap(128, 128, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $g = [System.Drawing.Graphics]::FromImage($tile)
            try {
                $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
                $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g.Clear([System.Drawing.Color]::Transparent)
                # Round the corners so the tile melts into the header
                # instead of showing up as a pasted-on rectangle.
                $d = 26
                $clip = New-Object System.Drawing.Drawing2D.GraphicsPath
                $clip.AddArc(0, 0, $d, $d, 180, 90)
                $clip.AddArc(128 - $d, 0, $d, $d, 270, 90)
                $clip.AddArc(128 - $d, 128 - $d, $d, $d, 0, 90)
                $clip.AddArc(0, 128 - $d, $d, $d, 90, 90)
                $clip.CloseFigure()
                $g.SetClip($clip)
                $g.DrawImage($src, (New-Object System.Drawing.Rectangle(0, 0, 128, 128)), $crop, [System.Drawing.GraphicsUnit]::Pixel)
                $g.ResetClip()
                $clip.Dispose()
            } finally { $g.Dispose() }
            try { $tile.Save($cached, [System.Drawing.Imaging.ImageFormat]::Png) } catch {}
            return $tile
        } finally { $src.Dispose() }
    } catch {
        return $null
    }
}

# The window icon: the real NightWatch icon in the title bar and on the
# taskbar, instead of the generic PowerShell one.
$script:AppIcon = $null
try {
    $icoPath = Join-Path $script:AssetsDir "icon.ico"
    if (Test-Path $icoPath) {
        $script:AppIcon = New-Object System.Drawing.Icon($icoPath)
        [NW.UI]::SetIcon($script:AppIcon)
    }
} catch {}

try {
    $brand = Get-BrandImage
    if ($brand) { [NW.Theme]::SetBrandImage($brand) }
} catch {}

# ==================================================================
# Helpers shared by -SelfTest and -Capture
# ==================================================================
function Stop-FormTimers {
    param($Form)
    # Stop any timer before disposal. A live timer would keep firing into
    # state that the NEXT form has already taken over.
    if ($Form -is [NW.PickerForm]) {
        try { $Form.Clock.Stop(); $Form.Clock.Dispose() } catch {}
    }
    if ($Form -is [NW.ActiveForm]) {
        try { $Form.Clock.Stop(); $Form.Clock.Dispose() } catch {}
    }
}

# ==================================================================
# -SelfTest: render the real dialogs to PNG and check their behaviour
# ==================================================================
function Invoke-SelfTest {
    $dir = if ($OutDir) { $OutDir } else { $env:TEMP }
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    function Dump($form, $name) {
        $form.StartPosition = "Manual"
        $form.Location = New-Object System.Drawing.Point(0, 0)
        $form.TopMost = $false
        $form.ShowInTaskbar = $false
        $form.Show()
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 500
        [System.Windows.Forms.Application]::DoEvents()
        $bmp = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
        $form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
        $p = Join-Path $dir $name
        $bmp.Save($p, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
        Stop-FormTimers $form
        $form.Hide()
        $form.Dispose()
        Write-Host "wrote $p"
    }

    $f1 = [NW.UI]::NewPickerForm()
    Dump $f1 "nw-picker.png"

    # --- behavioural self-check on the real controls -------------------
    $f1c = [NW.UI]::NewPickerForm()
    $f1c.Show()
    [System.Windows.Forms.Application]::DoEvents()
    $script:SelfCheckFails = 0
    function Check($name, [bool]$cond, $detail = "") {
        if ($cond) { Write-Host "[PASS] $name" -ForegroundColor Green }
        else { Write-Host "[FAIL] $name - $detail" -ForegroundColor Red; $script:SelfCheckFails++ }
    }

    $b60 = $f1c.Presets | Where-Object { [int]$_.Tag -eq 60 }
    $b30 = $f1c.Presets | Where-Object { [int]$_.Tag -eq 30 }
    $b60.PerformClick()
    Check "click 60 -> caption updates" ($f1c.StartButton.Caption -eq "Start 60-minute break") "got '$($f1c.StartButton.Caption)'"
    Check "click 60 -> chip becomes selected" ($b60.Selected -and -not $b30.Selected) "60=$($b60.Selected) 30=$($b30.Selected)"
    Check "click 60 -> field follows" ($f1c.NumBox.Text -eq "60") "got '$($f1c.NumBox.Text)'"

    $f1c.NumBox.Text = "6000"
    [System.Windows.Forms.Application]::DoEvents()
    Check "invalid 6000 -> button disabled" (-not $f1c.StartButton.Enabled) "button still enabled"
    Check "invalid 6000 -> error shown" ($f1c.ErrLabel.Text.Length -gt 0) "no error text"

    # The regression that made this feel broken: the 1s clock used to rewrite
    # Enabled/Caption and silently re-enable the button over bad input.
    Start-Sleep -Milliseconds 1400
    [System.Windows.Forms.Application]::DoEvents()
    Check "still disabled after a clock tick" (-not $f1c.StartButton.Enabled) "clock tick re-enabled it"

    $f1c.NumBox.Text = "45"
    [System.Windows.Forms.Application]::DoEvents()
    Check "valid 45 -> re-enabled" ($f1c.StartButton.Enabled) "still disabled"
    Check "valid 45 -> caption updates" ($f1c.StartButton.Caption -eq "Start 45-minute break") "got '$($f1c.StartButton.Caption)'"
    Check "valid 45 -> chips cleared" (-not ($f1c.Presets | Where-Object { $_.Selected } | Measure-Object).Count) "a chip is still selected"

    $f1c.NumBox.Text = "1440"
    [System.Windows.Forms.Application]::DoEvents()
    Check "1440 accepted" ($f1c.StartButton.Enabled -and $f1c.StartButton.Caption -eq "Start 1440-minute break") "got '$($f1c.StartButton.Caption)'"
    $f1c.NumBox.Text = "0"
    [System.Windows.Forms.Application]::DoEvents()
    Check "0 rejected" (-not $f1c.StartButton.Enabled) "0 was accepted"

    Write-Host ""
    Write-Host "Self-check: $($script:SelfCheckFails) failure(s)" -ForegroundColor $(if ($script:SelfCheckFails -eq 0) { "Green" } else { "Red" })
    Stop-FormTimers $f1c
    $f1c.Close()
    $f1c.Dispose()

    # --- active-break form: the 250ms timer must survive the function ---
    $f2c = [NW.UI]::NewActiveForm((Get-Date).AddMinutes(18), 30)
    $f2c.Show()
    [System.Windows.Forms.Application]::DoEvents()
    $firstBig = $f2c.Card.Ring.CenterBig
    $f2c.Clock.Start()
    Start-Sleep -Milliseconds 1600
    [System.Windows.Forms.Application]::DoEvents()
    Check "active ring shows minutes left" ([int]$f2c.Card.Ring.CenterBig -ge 15 -and [int]$f2c.Card.Ring.CenterBig -le 18) "got '$($f2c.Card.Ring.CenterBig)' (was '$firstBig')"
    Check "active ring fraction is partial" ($f2c.Card.Ring.Value -gt 0.4 -and $f2c.Card.Ring.Value -lt 0.8) "got $($f2c.Card.Ring.Value)"
    # The countdown is written by a 250ms timer, so read it a few times
    # rather than trusting a single sample that can land between ticks.
    $clockText = ""
    for ($try = 0; $try -lt 5; $try++) {
        $clockText = $f2c.Card.TimeLabel.Text
        if ($clockText -match '^\d\d:\d\d:\d\d$') { break }
        Start-Sleep -Milliseconds 120
        [System.Windows.Forms.Application]::DoEvents()
    }
    Check "active clock still ticking" ($clockText -match '^\d\d:\d\d:\d\d$') "got '$clockText'"

    $f2c.EndNow = $false
    $f2c.KeepButton.PerformClick()
    Check "Keep break -> does not end it" (-not $f2c.EndNow) "EndNow=$($f2c.EndNow)"
    Stop-FormTimers $f2c
    $f2c.Close()
    $f2c.Dispose()

    Write-Host ""
    Write-Host "Self-check total: $($script:SelfCheckFails) failure(s)" -ForegroundColor $(if ($script:SelfCheckFails -eq 0) { "Green" } else { "Red" })

    $f2 = [NW.UI]::NewActiveForm((Get-Date).AddMinutes(18), 30)
    Dump $f2 "nw-active.png"
}

if ($SelfTest) {
    Invoke-SelfTest
    exit 0
}

# -Capture shows each dialog for real and photographs the screen. DrawToBitmap
# goes through WM_PRINT, which renders transparent controls by asking the parent
# to repaint; a live composited window does not always get that repaint, so a
# control can pass -SelfTest and still show as a black block on screen. This
# is the only check that sees the real thing.
if ($Capture) {
    $dir = if ($OutDir) { $OutDir } else { $env:TEMP }
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    function Grab($form, $name) {
        $form.StartPosition = "CenterScreen"
        $form.ShowInTaskbar = $false
        $form.Show()
        $form.Activate()
        # Let layout settle and every animation timer finish before shooting,
        # otherwise the capture races the first paint.
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 1200
        [System.Windows.Forms.Application]::DoEvents()

        $r = $form.Bounds
        $bmp = New-Object System.Drawing.Bitmap($r.Width, $r.Height)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($r.X, $r.Y, 0, 0, $bmp.Size)
        $g.Dispose()
        $p = Join-Path $dir $name
        $bmp.Save($p, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()

        Stop-FormTimers $form
        $form.Close()
        $form.Dispose()
        Write-Host "captured $p"
    }

    $capPicker = [NW.UI]::NewPickerForm()
    Grab $capPicker "cap-picker.png"

    $capActive = [NW.UI]::NewActiveForm((Get-Date).AddMinutes(18), 30)
    Grab $capActive "cap-active.png"
    exit 0
}

# ==================================================================
# State read (SAME validity rules as the detector)
#
# Every field is checked for its TYPE as well as its value. PowerShell
# casts any non-empty string to $true, so "Active": "false" would be
# read as an ACTIVE break - and the dialog would then show "break
# running" while the sentinel, which reads the same file with the
# opposite rule, kept counting. The two readers have to agree, so both
# use the same strict rules.
# ==================================================================
$isActive = $false
$expiresAt = $null
$durationMinutes = 0

$stateCandidates = @()
if (Test-Path -LiteralPath $stateFile) {
    $stateCandidates += $stateFile
} elseif (Test-Path -LiteralPath (Join-Path $legacyDataDir "break_state.json")) {
    $stateCandidates += (Join-Path $legacyDataDir "break_state.json")
}

foreach ($cand in $stateCandidates) {
    $raw = $null
    try {
        $raw = Get-Content -LiteralPath $cand -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    } catch { $raw = $null }
    if ($null -eq $raw) { continue }

    $activeProp = $raw.PSObject.Properties['Active']
    if ($null -eq $activeProp -or $activeProp.Value -isnot [bool]) { continue }
    if (-not [bool]$activeProp.Value) { continue }

    $upProp = $raw.PSObject.Properties['BootUptimeMs']
    if ($null -eq $upProp -or $upProp.Value -is [bool] -or $upProp.Value -is [string]) { continue }
    $storedUptime = [long]0
    if (-not [long]::TryParse([string]$upProp.Value, [ref]$storedUptime)) { continue }
    if ($storedUptime -gt $bootUptimeMs) { continue }

    $expProp = $raw.PSObject.Properties['ExpiresAt']
    if ($null -eq $expProp) { continue }
    # ConvertFrom-Json turns an ISO-8601 string into a DateTime, so a
    # date arrives as a DateTime or as a string - never as a number or
    # a boolean.
    $exp = [datetime]::MinValue
    if ($expProp.Value -is [datetime]) {
        $exp = [datetime]$expProp.Value
    } elseif ($expProp.Value -is [string]) {
        $inv = [System.Globalization.CultureInfo]::InvariantCulture
        $ok = [datetime]::TryParseExact($expProp.Value, "o", $inv, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$exp)
        if (-not $ok) {
            $ok = [datetime]::TryParse($expProp.Value, $inv, [System.Globalization.DateTimeStyles]::RoundtripKind, [ref]$exp)
        }
        if (-not $ok) { continue }
    } else {
        continue
    }
    if ((Get-Date) -gt $exp) { continue }
    # A break may not claim more than 24 hours of remaining validity.
    # The dialog never offers more than 1440 minutes, so a state that
    # does is not one of ours - it is the shape a forged "switch the
    # sentinel off for good" file takes.
    if (($exp - (Get-Date)) -gt [TimeSpan]::FromHours(24)) { continue }

    $isActive = $true
    $expiresAt = $exp
    $durProp = $raw.PSObject.Properties['DurationMinutes']
    if ($null -ne $durProp -and $durProp.Value -isnot [bool] -and $durProp.Value -isnot [string]) {
        $d = 0
        if ([int]::TryParse([string]$durProp.Value, [ref]$d) -and $d -gt 0 -and $d -le 1440) {
            $durationMinutes = $d
        }
    }
    break
}

function Save-Inactive {
    $state = @{
        Active = $false
        Timestamp = (Get-Date).ToString("o")
        Mode = "Working"
    }
    try {
        Write-JsonAtomic -Path $stateFile -Object $state
    } catch {
        Write-Warning "Could not save inactive state to $stateFile : $_"
    }
}

# ==================================================================
# BREAK ALREADY RUNNING -> offer to end it early
# ==================================================================
if ($isActive) {
    if (-not $expiresAt) { $expiresAt = (Get-Date).AddMinutes($durationMinutes) }

    $dlg = [NW.UI]::NewActiveForm($expiresAt, $durationMinutes)
    $dlg.Clock.Start()
    $dlg.ShowDialog() | Out-Null
    $dlg.Clock.Stop()
    $dlg.Clock.Dispose()
    $dlg.Dispose()

    if ($dlg.EndNow) {
        Save-Inactive
        try { [System.Media.SystemSounds]::Asterisk.Play() } catch {}
    }
    exit 0
}

# ==================================================================
# DURATION PICKER
# ==================================================================
$form = [NW.UI]::NewPickerForm()
$form.Clock.Start()
$form.ShowDialog() | Out-Null
$form.Clock.Stop()
$form.Clock.Dispose()
$form.Dispose()

$minutes = [int]$form.ChosenMinutes
if ($minutes -lt 1 -or $minutes -gt 1440) {
    exit 0
}

# ==================================================================
# Enable the break with an explicit expiry and boot fingerprint
# (state contract unchanged - IdleMistakeDetector.ps1 reads this)
# ==================================================================
$now = Get-Date
$expiresAt = $now.AddMinutes($minutes)

$state = @{
    Active = $true
    Timestamp = $now.ToString("o")
    Mode = "OnBreak"
    DurationMinutes = $minutes
    ExpiresAt = $expiresAt.ToString("o")
    BootUptimeMs = $bootUptimeMs
}
try {
    Write-JsonAtomic -Path $stateFile -Object $state
} catch {
    Write-Warning "Could not save break state to $stateFile : $_"
}

try { [System.Media.SystemSounds]::Asterisk.Play() } catch {}
exit 0
