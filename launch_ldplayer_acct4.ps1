param(
    [int]$Index = 3,
    [string]$Serial = "127.0.0.1:5561",
    [int]$TimeoutSec = 60
)

$ErrorActionPreference = "Continue"

$playerCandidates = @(
    "D:\LDPlayer\LDPlayer9\dnplayer.exe",
    "C:\LDPlayer\LDPlayer9\dnplayer.exe",
    "D:\LDPlayer\LDPlayer4.0\dnplayer.exe",
    "C:\LDPlayer\LDPlayer4.0\dnplayer.exe",
    "C:\Program Files\LDPlayer\LDPlayer9\dnplayer.exe"
)

$adbCandidates = @(
    "D:\LDPlayer\LDPlayer9\adb.exe",
    "C:\LDPlayer\LDPlayer9\adb.exe",
    "D:\LDPlayer\LDPlayer4.0\adb.exe",
    "C:\LDPlayer\LDPlayer4.0\adb.exe",
    "C:\Program Files\LDPlayer\LDPlayer9\adb.exe"
)

$playerExe = $playerCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
$adbExe    = $adbCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $adbExe) { $adbExe = "adb" }

if (-not $playerExe) {
    Write-Error "Could not find dnplayer.exe in standard LDPlayer paths."
    exit 1
}

$playerDir = Split-Path $playerExe -Parent
Write-Host "Launching LDPlayer index $Index ($Serial)..." -ForegroundColor Cyan

try {
    Start-Process -FilePath $playerExe -ArgumentList "-index", $Index -WorkingDirectory $playerDir | Out-Null
} catch {
    Write-Warning "Standard launch failed ($($_.Exception.Message)). Trying dnconsole fallback..."
    $dnconsole = Join-Path $playerDir "dnconsole.exe"
    if (Test-Path $dnconsole) {
        try {
            Start-Process -FilePath $dnconsole -ArgumentList "launch", "--index", $Index -WorkingDirectory $playerDir | Out-Null
        } catch {
            Write-Warning "dnconsole also required elevation or failed: $($_.Exception.Message)"
        }
    }
}

$deadline = (Get-Date).AddSeconds($TimeoutSec)
$connected = $false

while ((Get-Date) -lt $deadline) {
    & $adbExe connect $Serial 2>$null | Out-Null
    $devOut = (& $adbExe devices 2>$null) -join "`n"
    if ($devOut -match "$([regex]::Escape($Serial))\s+device") {
        $connected = $true
        break
    }
    Start-Sleep -Seconds 2
}

if ($connected) {
    Write-Host "[OK] LDPlayer index $Index is up and ADB connected at $Serial." -ForegroundColor Green
} else {
    Write-Warning "[WARN] Timed out after ${TimeoutSec}s waiting for $Serial. Check the LDPlayer window on screen."
}