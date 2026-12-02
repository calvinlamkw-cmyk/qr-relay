param(
    [int]$EmulatorId = 3,
    [string]$Label = "Henry",
    [string]$Serial = "127.0.0.1:5561",
    [string]$PackageName = "hk.gov.epd.green",
    [int]$IntervalSec = 60,
    [int]$BootTimeoutSec = 180,
    [int]$AppFocusTimeoutSec = 25,
    [int]$HomeSettleMs = 4000,
    [int]$QrOpenWaitSec = 2,
    [bool]$RestartEmulatorEachCycle = $true
)
$ErrorActionPreference = "Continue"
$pyExe        = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$baseDir      = "C:\qr-relay"
$cacheDir     = Join-Path $baseDir "cache"
$cfgPath      = Join-Path $baseDir "crop_config.json"
$flowPath     = Join-Path $baseDir "qr_flow.json"
$decodeScript = Join-Path $baseDir "decode_qr_local.py"
$helperScript = Join-Path $baseDir "find_recycle.py"
$fullPng      = Join-Path $cacheDir "full_screen.png"
$cachePng     = Join-Path $cacheDir "acct_4.png"
$payloadJson  = Join-Path $cacheDir "qr_payload.json"
$historyJsonl = Join-Path $cacheDir "cycle_history.jsonl"
$uiXmlPath    = Join-Path $cacheDir "live_ui.xml"
New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
Add-Type -AssemblyName System.Drawing
$playerExe = @("D:\LDPlayer\LDPlayer9\dnplayer.exe", "C:\LDPlayer\LDPlayer9\dnplayer.exe", "D:\LDPlayer\LDPlayer4.0\dnplayer.exe", "C:\LDPlayer\LDPlayer4.0\dnplayer.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
$adbExe    = @("D:\LDPlayer\LDPlayer9\adb.exe", "C:\LDPlayer\LDPlayer9\adb.exe", "D:\LDPlayer\LDPlayer4.0\adb.exe", "C:\LDPlayer\LDPlayer4.0\adb.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $adbExe) { $adbExe = "adb" }
function Invoke-AdbTimed {
    param([string[]]$AdbArgs, [int]$TimeoutSec = 8)
    $job = Start-Job -ScriptBlock {
        param($exe, $argList)
        & $exe @argList 2>$null
    } -ArgumentList $adbExe, (,$AdbArgs)
    if (Wait-Job -Job $job -Timeout $TimeoutSec) {
        $out = Receive-Job -Job $job
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
        return ($out -join "`n")
    } else {
        Stop-Job -Job $job -ErrorAction SilentlyContinue
        Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
        return ""
    }
}
function Stop-EmulatorClean {
    param([string]$TargetSerial)
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Label / ID:$EmulatorId] Quitting LDPlayer..." -ForegroundColor Yellow
    if ($TargetSerial) {
        Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "shell", "reboot -p") -TimeoutSec 4 | Out-Null
        Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "disconnect") -TimeoutSec 3 | Out-Null
    }
    Start-Sleep -Seconds 2
    $procs = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match "dnplayer|ldplayer|vboxheadless|ldheadless" }
    if ($procs) {
        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
}
function Wait-AndroidBootFinished {
    param([int]$Idx, [string]$PreferredSerial, [int]$TimeoutSec)
    if ($playerExe) {
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Label / ID:$Idx] Reloading LDPlayer index $Idx..." -ForegroundColor Cyan
        Start-Process -FilePath $playerExe -ArgumentList "-index", $Idx -WorkingDirectory (Split-Path $playerExe -Parent) | Out-Null
    }
    $candidates = @($PreferredSerial, "127.0.0.1:5561", "127.0.0.1:5563", "127.0.0.1:5557", "127.0.0.1:5555", "emulator-5554") | Select-Object -Unique
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        foreach ($c in $candidates) {
            if ($c -match "^\d+\.\d+\.\d+\.\d+:\d+$") {
                Invoke-AdbTimed -AdbArgs @("connect", $c) -TimeoutSec 3 | Out-Null
            }
        }
        $devOut = Invoke-AdbTimed -AdbArgs @("devices") -TimeoutSec 4
        $online = ($devOut -split "`r?`n") | Select-String "\tdevice$" | ForEach-Object { ($_ -split "\s+")[0] }
        $serial = $null
        foreach ($c in $candidates) { if ($online -contains $c) { $serial = $c; break } }
        if (-not $serial) { $serial = $online | Select-Object -First 1 }
        if ($serial) {
            $boot = (Invoke-AdbTimed -AdbArgs @("-s", $serial, "shell", "getprop sys.boot_completed") -TimeoutSec 4).Trim()
            $pkg  = (Invoke-AdbTimed -AdbArgs @("-s", $serial, "shell", "pm path $PackageName") -TimeoutSec 5).Trim()
            if ($boot -eq "1" -and $pkg -match "package:") {
                Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Label] Boot finished on $serial." -ForegroundColor Green
                return $serial
            }
        }
        Start-Sleep -Seconds 3
    }
    return $null
}
function Dump-UiXmlFast {
    param([string]$TargetSerial)
    if (Test-Path $uiXmlPath) { Remove-Item $uiXmlPath -Force -ErrorAction SilentlyContinue }
    Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "shell", "uiautomator dump /sdcard/h_ui.xml >/dev/null 2>&1") -TimeoutSec 6 | Out-Null
    Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "pull", "/sdcard/h_ui.xml", $uiXmlPath) -TimeoutSec 4 | Out-Null
    Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "shell", "rm -f /sdcard/h_ui.xml") -TimeoutSec 3 | Out-Null
    if (Test-Path $uiXmlPath) { return (Get-Content $uiXmlPath -Raw -ErrorAction SilentlyContinue) }
    return ""
}
function Find-RecycleCenter {
    param([string]$XmlFile)
    if (-not (Test-Path $XmlFile) -or -not (Test-Path $helperScript)) { return $null }
    $res = (& $pyExe $helperScript $XmlFile 2>$null | Out-String).Trim()
    if ($res -match "^(\d+),(\d+)$") { return @{ x = [int]$matches[1]; y = [int]$matches[2] } }
    return $null
}
function Open-GreenQrSelfHealing {
    param([string]$TargetSerial)
    $f = $null
    if (Test-Path $flowPath) { try { $f = Get-Content $flowPath -Raw | ConvertFrom-Json } catch {} }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Label] Launching $PackageName..." -ForegroundColor Cyan
    Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "shell", "am force-stop $PackageName") -TimeoutSec 4 | Out-Null
    Start-Sleep -Milliseconds 500
    Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "shell", "monkey -p $PackageName -c android.intent.category.LAUNCHER 1") -TimeoutSec 6 | Out-Null
    $deadline = (Get-Date).AddSeconds($AppFocusTimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $win = Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "shell", "dumpsys window windows") -TimeoutSec 5
        if ($win -match $PackageName) { break }
        Start-Sleep -Seconds 1
    }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Label] Waiting ${HomeSettleMs}ms for home UI..." -ForegroundColor Cyan
    Start-Sleep -Milliseconds $HomeSettleMs
    $step1X = if ($f -and $f.open_qr_sheet -and [int]$f.open_qr_sheet.x -gt 0) { [int]$f.open_qr_sheet.x } else { 475 }
    $step1Y = if ($f -and $f.open_qr_sheet -and [int]$f.open_qr_sheet.y -gt 0) { [int]$f.open_qr_sheet.y } else { 269 }
    $recycleX = if ($f -and $f.reopen_qr -and [int]$f.reopen_qr.x -gt 0) { [int]$f.reopen_qr.x } else { 90 }
    $recycleY = if ($f -and $f.reopen_qr -and [int]$f.reopen_qr.y -gt 0) { [int]$f.reopen_qr.y } else { 607 }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Label] Step 1: Tap card QR ($step1X, $step1Y)" -ForegroundColor Cyan
    Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "shell", "input tap $step1X $step1Y") -TimeoutSec 4 | Out-Null
    Start-Sleep -Milliseconds 1200
    $xmlStr = Dump-UiXmlFast -TargetSerial $TargetSerial
    $foundPt = Find-RecycleCenter -XmlFile $uiXmlPath
    if (-not $foundPt -and -not ($xmlStr -match "\[0,525\]\[180,690\]")) {
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Label] Step 1 retry tap (468, 274)" -ForegroundColor Yellow
        Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "shell", "input tap 468 274") -TimeoutSec 4 | Out-Null
        Start-Sleep -Milliseconds 1200
        Dump-UiXmlFast -TargetSerial $TargetSerial | Out-Null
        $foundPt = Find-RecycleCenter -XmlFile $uiXmlPath
    }
    if ($foundPt) { $recycleX = $foundPt.x; $recycleY = $foundPt.y }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Label] Step 2: Tap recycle ($recycleX, $recycleY)" -ForegroundColor Cyan
    Invoke-AdbTimed -AdbArgs @("-s", $TargetSerial, "shell", "input tap $recycleX $recycleY") -TimeoutSec 4 | Out-Null
    Start-Sleep -Seconds $QrOpenWaitSec
    return $true
}
$script:cycleNum = 0
while ($true) {
    $script:cycleNum++
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $status = "ok"
    if (-not (Test-Path $cfgPath)) { Write-Warning "Missing $cfgPath"; Start-Sleep -Seconds $IntervalSec; continue }
    if ($RestartEmulatorEachCycle) { Stop-EmulatorClean -TargetSerial $Serial }
    $activeSerial = Wait-AndroidBootFinished -Idx $EmulatorId -PreferredSerial $Serial -TimeoutSec $BootTimeoutSec
    if (-not $activeSerial) {
        Write-Warning "[$Label] Cycle #$($script:cycleNum): Boot did not finish within ${BootTimeoutSec}s."
        Start-Sleep -Seconds $IntervalSec; continue
    }
    Open-GreenQrSelfHealing -TargetSerial $activeSerial | Out-Null
    $capturedUtc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
    if (Test-Path $fullPng) { Remove-Item $fullPng -Force -ErrorAction SilentlyContinue }
    Invoke-AdbTimed -AdbArgs @("-s", $activeSerial, "shell", "screencap -p /sdcard/henry_qr.png") -TimeoutSec 8 | Out-Null
    Invoke-AdbTimed -AdbArgs @("-s", $activeSerial, "pull", "/sdcard/henry_qr.png", $fullPng) -TimeoutSec 8 | Out-Null
    Invoke-AdbTimed -AdbArgs @("-s", $activeSerial, "shell", "rm -f /sdcard/henry_qr.png") -TimeoutSec 4 | Out-Null
    if (-not (Test-Path $fullPng) -or ((Get-Item $fullPng).Length -eq 0)) {
        Write-Warning "[$Label] Cycle #$($script:cycleNum): Screenshot failed."
        Start-Sleep -Seconds $IntervalSec; continue
    }
    $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
    $tmpCrop = "$cachePng.tmp.png"
    $srcImg = [System.Drawing.Image]::FromFile($fullPng)
    try {
        $rect = New-Object System.Drawing.Rectangle([int]$cfg.x, [int]$cfg.y, [int]$cfg.width, [int]$cfg.height)
        $cropBmp = $srcImg.Clone($rect, $srcImg.PixelFormat)
        try { $cropBmp.Save($tmpCrop, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $cropBmp.Dispose() }
    } finally { $srcImg.Dispose() }
    Move-Item -Path $tmpCrop -Destination $cachePng -Force
    $qrLifeSec = $null; $decodedUtc = $null; $decodeMs = $null
    if (Test-Path $decodeScript) {
        & $pyExe $decodeScript $cachePng $payloadJson "$Label (ID:$EmulatorId)" $fullPng $capturedUtc
        if ($LASTEXITCODE -ne 0) { $status = "decode_failed" }
    }
    $sw.Stop()
    $cycleSec = [math]::Round($sw.Elapsed.TotalSeconds, 2)
    if ($status -eq "ok" -and (Test-Path $payloadJson)) {
        try { $p = Get-Content $payloadJson -Raw | ConvertFrom-Json; $qrLifeSec = $p.qr_life_sec; $decodedUtc = $p.decoded_utc; $decodeMs = $p.decode_ms } catch {}
    }
    $entry = [ordered]@{ cycle = $script:cycleNum; label = "$Label (ID:$EmulatorId)"; serial = $activeSerial; status = $status; qr_life_sec = $qrLifeSec; captured_utc = $capturedUtc; decoded_utc = $decodedUtc; decode_ms = $decodeMs; cycle_sec = $cycleSec }
    ($entry | ConvertTo-Json -Compress) | Add-Content -Path $historyJsonl -Encoding UTF8
    $lifeStr = if ($null -ne $qrLifeSec) { "${qrLifeSec}s" } else { "N/A" }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$Label] Cycle #$($script:cycleNum) ($status) | QR Life: $lifeStr | Decode: ${decodeMs}ms | Cycle: ${cycleSec}s" -ForegroundColor Green
    Start-Sleep -Seconds $IntervalSec
}
