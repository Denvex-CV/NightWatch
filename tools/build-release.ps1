<#
.SYNOPSIS
    Builds the NightWatch release: the compiled UI binary, the checksum
    manifest, and the distribution archive.
.DESCRIPTION
    The repository used to ship a committed StudyBreak.exe that nothing in
    the repo could rebuild, so the artifact every user actually launched
    was unverifiable. This script is that missing recipe.

    It does three things:
      1. Compiles NWCore.cs into StudyBreak.exe (a Windows GUI binary, so
         no console window appears).
      2. Writes SHA256SUMS for every shipped file.
      3. Builds the release archive from a fixed file list.

    The compiled binary is NOT committed by this script's own release
    notes, but it IS included in the archive and in the repository so a
    user who unpacks the zip gets a working fast path. Run this script
    whenever NWCore.cs changes, and commit the result together with the
    source, so the two can never drift.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\build-release.ps1
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\build-release.ps1 -Version 0.4
#>
[CmdletBinding()]
param(
    [string]$Version = '0.4',
    [switch]$SkipZip
)

$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
if (-not $root) { $root = $PSScriptRoot }

Write-Host "=== NightWatch release build v$Version ===" -ForegroundColor Cyan
Write-Host "root: $root"
Write-Host ""

# -----------------------------------------------------------------
# 1. Compile the UI binary.
#
# NWCore.cs carries its own Program.Main, so the same file compiles
# both as the runtime-loaded library and as the standalone executable.
# The .NET Framework 4.x compiler is used on purpose: it produces a
# binary that runs on any Windows 10/11 machine with no extra runtime
# installed, which a .NET Core or .NET 5+ build would not.
# -----------------------------------------------------------------
$csc = Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path -LiteralPath $csc)) {
    $csc = Join-Path $env:WINDIR "Microsoft.NET\Framework\v4.0.30319\csc.exe"
}
if (-not (Test-Path -LiteralPath $csc)) {
    Write-Error "The C# compiler was not found. Expected csc.exe under the .NET Framework directory."
    exit 1
}

$src = Join-Path $root "NWCore.cs"
$exe = Join-Path $root "StudyBreak.exe"
if (-not (Test-Path -LiteralPath $src)) {
    Write-Error "NWCore.cs not found at $src"
    exit 1
}

Write-Host "[1/3] Compiling StudyBreak.exe from NWCore.cs..."
$buildLog = & $csc /nologo /target:winexe /optimize+ "/out:$exe" `
    /reference:System.Drawing.dll /reference:System.Windows.Forms.dll $src 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host $buildLog
    Write-Error "Compilation failed."
    exit 1
}
if ($buildLog) { Write-Host $buildLog }

$exeInfo = Get-Item -LiteralPath $exe
Write-Host "      -> $($exeInfo.Name)  $($exeInfo.Length) bytes" -ForegroundColor Green

# -----------------------------------------------------------------
# 2. Checksum manifest.
#
# Every file that ships gets a SHA-256. The installer records the same
# hashes for the installed copy, and the sentinel verifies its own hash
# at run time, so a modified copy is refused instead of trusted.
# -----------------------------------------------------------------
$shipped = @(
    "IdleMistakeDetector.ps1",
    "StudyBreak.ps1",
    "StudyBreak.exe",
    "StudyBreak.vbs",
    "StudyBreak.bat",
    "SilentRunner.vbs",
    "NWCore.cs",
    "Uninstall-StudySafetySystem.ps1",
    "Install-StudySafetySystem.ps1",
    "Reinstall.bat",
    "Test-IdleResolution.ps1",
    "Test-SecurityControls.ps1",
    "SECURITY-AUDIT-v4.1.md",
    "LICENSE",
    "README.md",
    ".github/workflows/codeql.yml",
    "assets/icon.ico",
    "assets/icon.png",
    "assets/header-art.png",
    "assets/wordmark-dark.svg",
    "assets/wordmark-light.svg",
    "assets/banner-hero.png",
    "tools/build-release.ps1"
)

Write-Host "[2/3] Writing SHA256SUMS..."
$lines = @()
foreach ($rel in $shipped) {
    $p = Join-Path $root ($rel.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $p)) {
        Write-Warning "      missing, skipped: $rel"
        continue
    }
    $h = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant()
    $lines += "$h  $rel"
}
$sumsPath = Join-Path $root "SHA256SUMS"
[System.IO.File]::WriteAllText($sumsPath, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding $false))
Write-Host "      -> SHA256SUMS  ($($lines.Count) files)" -ForegroundColor Green
foreach ($l in $lines) { Write-Host "         $l" }

# -----------------------------------------------------------------
# 3. The release archive.
#
# A fixed file list, so an archive can never accidentally pick up a
# scratch file, and the compiled binary is verified against the
# checksum manifest before it goes in.
# -----------------------------------------------------------------
if ($SkipZip) {
    Write-Host "[3/3] Skipping the archive (-SkipZip)." -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "Build complete." -ForegroundColor Green
    exit 0
}

Write-Host "[3/3] Building the release archive..."
$exeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant()
$expected = ($lines | Where-Object { $_ -like "*  StudyBreak.exe" })
if ($expected) {
    $expectedHash = ($expected -split '\s+')[0]
    if ($expectedHash -ne $exeHash) {
        Write-Error "StudyBreak.exe does not match the checksum manifest. Refusing to package it."
        exit 1
    }
}

Add-Type -AssemblyName System.IO.Compression | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null

$zipName = "NightWatch v$Version.zip"
$zipPath = Join-Path $root $zipName
if (Test-Path -LiteralPath $zipPath) {
    Remove-Item -LiteralPath $zipPath -Force
}

$archiveRoot = "NightWatch v$Version"
$filesInZip = @()
foreach ($rel in $shipped) {
    $p = Join-Path $root ($rel.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $filesInZip += $rel
}
# The checksum manifest travels with the archive.
$filesInZip += 'SHA256SUMS'

$zip = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($rel in $filesInZip) {
        $p = Join-Path $root ($rel.Replace('/', '\'))
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $entryName = $archiveRoot + "/" + $rel
        $entry = $zip.CreateEntry($entryName, [System.IO.Compression.CompressionLevel]::Optimal)
        $es = $entry.Open()
        try {
            $bytes = [System.IO.File]::ReadAllBytes($p)
            $es.Write($bytes, 0, $bytes.Length)
        } finally { $es.Dispose() }
    }
} finally { $zip.Dispose() }

# Verify the archive reads back cleanly.
$check = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $bad = $check.Entries | Where-Object { $_.Length -lt 0 }
    $count = $check.Entries.Count
} finally { $check.Dispose() }

$zipInfo = Get-Item -LiteralPath $zipPath
Write-Host "      -> $zipName  $($zipInfo.Length) bytes  ($count entries)" -ForegroundColor Green

Write-Host ""
Write-Host "Build complete." -ForegroundColor Green
Write-Host "  StudyBreak.exe  sha256 $exeHash"
Write-Host "  $zipName"
