param(
    [int]$IntervalSec = 180,
    [int]$OpenX = 539,
    [int]$OpenY = 910,
    [int]$BackX = 539,
    [int]$BackY = 455,
    [int]$SettleSec = 3,
    [switch]$StartLoop
)

$ErrorActionPreference = "Continue"
$baseDir   = "C:\qr-relay"
$cacheDir  = "C:\qr-relay\cache"
$ghDir     = "C:\qr-relay\gh-pages"
$serial    = "127.0.0.1:5561"
$loopPath  = Join-Path $baseDir "sync_acct4_loop.ps1"
$cfgPath   = Join-Path $baseDir "crop_config.json"
$tokenPath = Join-Path $baseDir ".github_token"

New-Item -ItemType Directory -Force -Path $baseDir, $cacheDir, $ghDir | Out-Null
Set-Location $baseDir

$adbCandidates = @(
    "D:\LDPlayer\LDPlayer9\adb.exe",
    "C:\LDPlayer\LDPlayer9\adb.exe",
    "D:\LDPlayer\LDPlayer4.0\adb.exe",
    "C:\LDPlayer\LDPlayer4.0\adb.exe",
    "C:\Program Files\LDPlayer\LDPlayer9\adb.exe"
)
$adb = $adbCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $adb) { $adb = "adb" }

$adbDir = Split-Path $adb -Parent
if ($adbDir -and (Test-Path $adbDir) -and ($env:PATH -notlike "*$adbDir*")) {
    $env:PATH = "$adbDir;$env:PATH"
}

Write-Host "=== QR Relay Startup Check ===" -ForegroundColor Cyan
Write-Host "Working directory: $(Get-Location)"
Write-Host "ADB binary: $adb"

# Check key files
foreach ($item in @(
    @{ Path = $cfgPath;   Label = "Crop config" },
    @{ Path = $tokenPath; Label = "GitHub token" },
    @{ Path = $loopPath;  Label = "Sync loop script" }
)) {
    if (Test-Path $item.Path) {
        Write-Host "[OK] $($item.Label): $($item.Path)" -ForegroundColor Green
    } else {
        Write-Warning "[MISSING] $($item.Label): $($item.Path)"
    }
}

# Connect ADB to LDPlayer index 3 target
try {
    & $adb connect $serial 2>$null | Out-Null
    $devicesOut = (& $adb devices 2>$null) -join "`n"
    if ($devicesOut -match [regex]::Escape($serial) -and $devicesOut -match "$serial\s+device") {
        Write-Host "[OK] ADB connected to $serial" -ForegroundColor Green
    } else {
        Write-Warning "[WARN] $serial not yet 'device'. Make sure LDPlayer index 3 is running (non-elevated)."
    }
} catch {
    Write-Warning "[WARN] ADB check failed: $($_.Exception.Message)"
}

if ($StartLoop) {
    if (-not (Test-Path $loopPath)) {
        Write-Error "Cannot start loop; $loopPath not found."
        exit 1
    }
    $loopArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $loopPath, "-IntervalSec", $IntervalSec, "-SettleSec", $SettleSec)
    if ($OpenX -gt 0 -and $OpenY -gt 0) {
        $loopArgs += @("-OpenX", $OpenX, "-OpenY", $OpenY)
    }
    if ($BackX -gt 0 -and $BackY -gt 0) {
        $loopArgs += @("-BackX", $BackX, "-BackY", $BackY)
    }

    Start-Process -FilePath "powershell.exe" -ArgumentList $loopArgs -WorkingDirectory $baseDir | Out-Null
    Write-Host "[OK] Launched sync_acct4_loop.ps1 in a new PowerShell window (every ${IntervalSec}s)." -ForegroundColor Green
} else {
    Write-Host "Tip: Run with -StartLoop to launch sync_acct4_loop.ps1 automatically." -ForegroundColor Yellow
}