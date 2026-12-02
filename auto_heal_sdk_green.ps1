param(
    [string]$PackageName = "hk.gov.epd.green",
    [string]$PreferredAvd = "GreenArm64",
    [int]$IntervalSec = 45,
    [int]$BootTimeoutSec = 300,
    [int]$HomeSettleMs = 8000,
    [int]$QrOpenWaitSec = 3
)
$ErrorActionPreference = "Continue"
$pyExe        = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$baseDir      = "C:\qr-relay"
$cacheDir     = Join-Path $baseDir "cache"
$apkDir       = Join-Path $baseDir "ld_apk"
$cfgPath      = Join-Path $baseDir "crop_config.json"
$flowPath     = Join-Path $baseDir "qr_flow.json"
$decodeScript = Join-Path $baseDir "decode_qr_local.py"
$fullPng      = Join-Path $cacheDir "full_screen.png"
$sdkLivePng   = Join-Path $cacheDir "sdk_live.png"
$cachePng     = Join-Path $cacheDir "acct_4.png"
$payloadJson  = Join-Path $cacheDir "qr_payload.json"
$historyJsonl = Join-Path $cacheDir "cycle_history.jsonl"
$crashLog     = Join-Path $cacheDir "last_crash_log.txt"
Add-Type -AssemblyName System.Drawing

function Sync-SdkPath {
    $roots = @("C:\AndroidSdk", "$env:LOCALAPPDATA\Android\Sdk", "C:\Android\Sdk", "D:\Android\Sdk") | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
    $sdkRoot = $null; $emuExe = $null; $adbExe = $null
    foreach ($r in $roots) {
        $e = Join-Path $r "emulator\emulator.exe"
        $a = Join-Path $r "platform-tools\adb.exe"
        if ((Test-Path $e) -and (Test-Path $a)) { $sdkRoot = $r; $emuExe = $e; $adbExe = $a; break }
    }
    if (-not $emuExe) {
        $found = Get-ChildItem -Path @("C:\", "D:\") -Filter "emulator.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) {
            $emuExe = $found.FullName
            $sdkRoot = Split-Path (Split-Path $emuExe -Parent) -Parent
            $candAdb = Join-Path $sdkRoot "platform-tools\adb.exe"
            if (Test-Path $candAdb) { $adbExe = $candAdb }
        }
    }
    $pathParts = ($env:PATH -split ";") | Where-Object { $_ }
    foreach ($dir in @((Split-Path $emuExe -Parent), (Split-Path $adbExe -Parent))) {
        if ($dir -and (Test-Path $dir) -and ($pathParts -notcontains $dir)) {
            $env:PATH = "$dir;$env:PATH"
        }
    }
    return @{ SdkRoot = $sdkRoot; EmuExe = $emuExe; AdbExe = $adbExe }
}

function Repair-AdbAndEmulator {
    param($Tools, [string]$AvdName)
    $adbExe = $Tools.AdbExe; $emuExe = $Tools.EmuExe
    Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match "^(emulator|qemu-system)" } | Stop-Process -Force -ErrorAction SilentlyContinue
    $avdDir = Join-Path $env:USERPROFILE ".android\avd\$AvdName.avd"
    if (Test-Path $avdDir) {
        Get-ChildItem -Path $avdDir -Filter "*.lock" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    }
    if ($adbExe -and (Test-Path $adbExe)) {
        & $adbExe kill-server 2>$null | Out-Null
        Start-Sleep -Seconds 2
        & $adbExe start-server 2>$null | Out-Null
    }
    if ($emuExe -and (Test-Path $emuExe) -and $AvdName) {
        $gpuMode = if ($AvdName -match "Arm64") { "swiftshader_indirect" } else { "auto" }
        Start-Process -FilePath $emuExe -ArgumentList "-avd", $AvdName, "-no-snapshot-load", "-gpu", $gpuMode -WorkingDirectory (Split-Path $emuExe -Parent) | Out-Null
    }
}

function Ensure-TargetAvd {
    param($Tools, [int]$TimeoutSec)
    $emuExe = $Tools.EmuExe; $adbExe = $Tools.AdbExe
    if (-not $adbExe -or -not (Test-Path $adbExe)) { return $null }
    $avds = @()
    if ($emuExe -and (Test-Path $emuExe)) {
        $avds = (& $emuExe -list-avds 2>$null | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    $chosenAvd = ($avds | Where-Object { $_ -notmatch "Arm64" } | Select-Object -First 1); if (-not $chosenAvd) { $chosenAvd = $avds | Select-Object -First 1 }
    $devices = (& $adbExe devices 2>$null -split "`r?`n") | Where-Object { $_ -match "\t(device|offline)$" }
    $serial = ($devices | ForEach-Object { ($_ -split "\s+")[0] } | Where-Object { $_ -like "emulator-*" } | Select-Object -First 1)
    if (-not $serial -and $devices) { $serial = (($_ -split "\s+")[0] -split "\s+")[0] }
    if ($serial) {
        $abi = (& $adbExe -s $serial shell getprop ro.product.cpu.abilist 2>$null | Out-String).Trim()
        if ($chosenAvd -eq "GreenArm64" -and $abi -and ($abi -notmatch "arm64-v8a")) {
            Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Connected device ($abi) does not match GreenArm64; restarting into $chosenAvd..."
            Repair-AdbAndEmulator -Tools $Tools -AvdName $chosenAvd
            $serial = "emulator-5554"
        }
    } else {
        if (-not $chosenAvd) { return $null }
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Starting AVD $chosenAvd..." -ForegroundColor Cyan
        Repair-AdbAndEmulator -Tools $Tools -AvdName $chosenAvd
        $serial = "emulator-5554"
    }
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $retried = $false
    while ((Get-Date) -lt $deadline) {
        $state = (& $adbExe -s $serial get-state 2>$null | Out-String).Trim()
        if ($state -eq "device") {
            $boot = (& $adbExe -s $serial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
            if ($boot -eq "1") { return $serial }
        }
        if (-not $retried -and ((Get-Date) -gt $deadline.AddSeconds(-[int]($TimeoutSec / 2)))) {
            $retried = $true
            Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Boot taking long; resetting ADB and stale locks..."
            Repair-AdbAndEmulator -Tools $Tools -AvdName $chosenAvd
        }
        Start-Sleep -Seconds 3
    }
    return $null
}

function Ensure-GreenReady {
    param($AdbExe, [string]$Serial)
    $pkgOut = (& $AdbExe -s $Serial shell pm path $PackageName 2>$null | Out-String).Trim()
    if ($pkgOut -notmatch "package:" -and (Test-Path $apkDir)) {
        $apks = Get-ChildItem -Path $apkDir -Filter "*.apk" | Sort-Object Name | Select-Object -ExpandProperty FullName
        if ($apks.Count -gt 1) {
            & $AdbExe -s $Serial install-multiple -r -d @($apks) 2>$null | Out-Null
        } elseif ($apks.Count -eq 1) {
            & $AdbExe -s $Serial install -r -d $apks[0] 2>$null | Out-Null
        }
    }
    & $AdbExe -s $Serial shell am force-stop $PackageName 2>$null | Out-Null
    Start-Sleep -Milliseconds 600
    & $AdbExe -s $Serial logcat -c 2>$null | Out-Null
    & $AdbExe -s $Serial shell monkey -p $PackageName -c android.intent.category.LAUNCHER 1 2>$null | Out-Null
    Start-Sleep -Milliseconds $HomeSettleMs
    $appPid = (& $AdbExe -s $Serial shell "pidof $PackageName" 2>$null | Out-String).Trim()
    if (-not $appPid) {
        $errLog = (& $AdbExe -s $Serial logcat -d -b crash,main *:E 2>$null | Out-String)
        ($errLog -split "`r?`n" | Select-Object -Last 30) -join "`n" | Set-Content -Path $crashLog -Encoding UTF8
        return $false
    }
    return $true
}

$cycle = 0
while ($true) {
    $cycle++
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $tools = Sync-SdkPath
    $serial = Ensure-TargetAvd -Tools $tools -TimeoutSec $BootTimeoutSec
    if (-not $serial) {
        Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Cycle #$cycle waiting ${IntervalSec}s (SDK/AVD unavailable)..."
        Start-Sleep -Seconds $IntervalSec; continue
    }
    $launched = Ensure-GreenReady -AdbExe $tools.AdbExe -Serial $serial
    if (-not $launched) {
        Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Cycle #$cycle`: $PackageName crashed or failed to start; see $crashLog"
        Start-Sleep -Seconds $IntervalSec; continue
    }
    $sizeOut = (& $tools.AdbExe -s $serial shell wm size 2>$null | Out-String).Trim()
    $w = 540; $h = 960
    if ($sizeOut -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }
    $s1x = [int][math]::Round(475 * ($w / 540.0))
    $s1y = [int][math]::Round(269 * ($h / 960.0))
    $s2x = [int][math]::Round(90  * ($w / 540.0))
    $s2y = [int][math]::Round(607 * ($h / 960.0))
    if (Test-Path $flowPath) {
        try {
            $f = Get-Content $flowPath -Raw | ConvertFrom-Json
            if ($f.open_qr_sheet) { $s1x = [int]$f.open_qr_sheet.x; $s1y = [int]$f.open_qr_sheet.y }
            if ($f.reopen_qr)     { $s2x = [int]$f.reopen_qr.x;     $s2y = [int]$f.reopen_qr.y }
        } catch {}
    }
    & $tools.AdbExe -s $serial shell input tap $s1x $s1y 2>$null | Out-Null
    Start-Sleep -Milliseconds 1200
    & $tools.AdbExe -s $serial shell input tap $s2x $s2y 2>$null | Out-Null
    Start-Sleep -Seconds $QrOpenWaitSec
    $capturedUtc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
    if (Test-Path $fullPng) { Remove-Item $fullPng -Force -ErrorAction SilentlyContinue }
    & $tools.AdbExe -s $serial shell screencap -p /sdcard/sdk_qr.png 2>$null | Out-Null
    & $tools.AdbExe -s $serial pull /sdcard/sdk_qr.png $fullPng 2>$null | Out-Null
    & $tools.AdbExe -s $serial shell rm -f /sdcard/sdk_qr.png 2>$null | Out-Null
    Copy-Item -Path $fullPng -Destination $sdkLivePng -Force -ErrorAction SilentlyContinue
    $status = "ok"; $qrLifeSec = $null; $decodedUtc = $null; $decodeMs = $null
    if ((Test-Path $fullPng) -and ((Get-Item $fullPng).Length -gt 0)) {
        if (Test-Path $cfgPath) {
            $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
            $tmpCrop = "$cachePng.tmp.png"
            $srcImg = [System.Drawing.Image]::FromFile($fullPng)
            try {
                $cw = [Math]::Min([int]$cfg.width,  [Math]::Max(1, $srcImg.Width  - [int]$cfg.x))
                $ch = [Math]::Min([int]$cfg.height, [Math]::Max(1, $srcImg.Height - [int]$cfg.y))
                $rect = New-Object System.Drawing.Rectangle([int]$cfg.x, [int]$cfg.y, $cw, $ch)
                $cropBmp = $srcImg.Clone($rect, $srcImg.PixelFormat)
                try { $cropBmp.Save($tmpCrop, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $cropBmp.Dispose() }
            } finally { $srcImg.Dispose() }
            Move-Item -Path $tmpCrop -Destination $cachePng -Force
        }
        if (Test-Path $decodeScript) {
            & $pyExe $decodeScript $cachePng $payloadJson "Henry (SDK)" $fullPng $capturedUtc
            if ($LASTEXITCODE -ne 0) { $status = "decode_failed" }
        }
    } else {
        $status = "capture_failed"
    }
    $sw.Stop()
    $cycleSec = [math]::Round($sw.Elapsed.TotalSeconds, 2)
    if ($status -eq "ok" -and (Test-Path $payloadJson)) {
        try { $p = Get-Content $payloadJson -Raw | ConvertFrom-Json; $qrLifeSec = $p.qr_life_sec; $decodedUtc = $p.decoded_utc; $decodeMs = $p.decode_ms } catch {}
    }
    $entry = [ordered]@{ cycle = $cycle; serial = $serial; status = $status; qr_life_sec = $qrLifeSec; captured_utc = $capturedUtc; decoded_utc = $decodedUtc; decode_ms = $decodeMs; cycle_sec = $cycleSec }
    ($entry | ConvertTo-Json -Compress) | Add-Content -Path $historyJsonl -Encoding UTF8
    $lifeStr = if ($null -ne $qrLifeSec) { "${qrLifeSec}s" } else { "N/A" }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Cycle #$cycle ($status) | $serial | QR Life: $lifeStr | ${cycleSec}s" -ForegroundColor Green
    Start-Sleep -Seconds $IntervalSec
}
