param(
[string]$PackageName = "hk.gov.epd.green",
[int]$MaxInstances = 4,
[int]$BootTimeoutSec = 180,
[int]$AppWaitSec = 8,
[int]$QrOpenWaitSec = 3,
[int]$CoolDownSec = 4,
[int]$RoundPauseSec = 15,
[switch]$KeepWarm,
[switch]$Once
)

$ErrorActionPreference = "Continue"
$pyExe        = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$baseDir      = "C:\qr-relay"
$cacheDir     = Join-Path $baseDir "cache"
$cfgPath      = Join-Path $baseDir "crop_config.json"
$flowPath     = Join-Path $baseDir "qr_flow.json"
$decodeScript = Join-Path $baseDir "decode_qr_local.py"
$latencyLog   = Join-Path $cacheDir "ldplayer_latency.jsonl"

# Unicode escapes avoid console/codepage mojibake for Traditional Chinese popup buttons:
# é—œé–‰ä¸¦ç„¡éœ€å†æç¤º, é—œé–‰, ç¢ºå®š, çŸ¥é“äº†, ç•¥éŽ
$popupPattern = "(" +
"\u95dc\u9589\u4e26\u7121\u9700\u518d\u63d0\u793a|" +
"\u95dc\u9589|\u78ba\u5b9a|\u77e5\u9053\u4e86|\u7565\u904e|" +
"Close|Dismiss|Skip|OK|Got it|\u00d7|^X$)"

function Find-LdTools {
$candidates = @(
    "C:\LDPlayer\LDPlayer9\ldconsole.exe",
    "C:\LDPlayer\LDPlayer14\ldconsole.exe",
    "D:\LDPlayer\LDPlayer9\ldconsole.exe",
    "D:\LDPlayer\LDPlayer14\ldconsole.exe"
)
$ld = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $ld) {
    $found = Get-ChildItem -Path @("C:\", "D:\") -Filter "ldconsole.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { $ld = $found.FullName }
}
if (-not $ld) { return $null }
$ldDir = Split-Path $ld -Parent
$adb = @("C:\AndroidSdk\platform-tools\adb.exe", (Join-Path $ldDir "adb.exe")) | Where-Object { Test-Path $_ } | Select-Object -First 1
return @{ LdConsole = $ld; AdbExe = $adb }
}

function Repair-AdbConnection {
param([string]$AdbExe, [string]$Serial)
if (-not $AdbExe) { return }
$out = (& $AdbExe -s $Serial shell echo ok 2>$null | Out-String).Trim()
if ($out -ne "ok") {
    & $AdbExe kill-server 2>$null | Out-Null
    Start-Sleep -Seconds 2
    & $AdbExe start-server 2>$null | Out-Null
    & $AdbExe connect $Serial 2>$null | Out-Null
    Start-Sleep -Seconds 1
}
}

function Get-LdInstances {
param([string]$LdConsole)
$list = @()
foreach ($line in (& $LdConsole list2 2>$null)) {
    $p = $line -split ","
    if ($p.Count -ge 5 -and ($p[0] -match "^\d+$")) {
        $idx = [int]$p[0]
        $list += [PSCustomObject]@{
            Index   = $idx
            Name    = $p[1]
            Running = ($p[4] -eq "1")
            Serial  = "127.0.0.1:$(5555 + ($idx * 2))"
        }
    }
}
return $list
}

function Wait-LdBoot {
param([string]$LdConsole, [string]$AdbExe, [int]$Index, [string]$Serial, [int]$TimeoutSec)
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$deadline = (Get-Date).AddSeconds($TimeoutSec)
while ((Get-Date) -lt $deadline) {
    $isRun = ((& $LdConsole isrunning --index $Index 2>$null | Out-String).Trim() -eq "running")
    if ($isRun -and $AdbExe) {
        & $AdbExe connect $Serial 2>$null | Out-Null
        $boot = (& $AdbExe -s $Serial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
        if ($boot -eq "1") {
            Start-Sleep -Seconds 3
            $sw.Stop()
            return @{ Ok = $true; Sec = [math]::Round($sw.Elapsed.TotalSeconds, 2) }
        }
    }
    Start-Sleep -Seconds 2
}
$sw.Stop()
return @{ Ok = $false; Sec = [math]::Round($sw.Elapsed.TotalSeconds, 2) }
}

function Dismiss-Popups {
param([string]$AdbExe, [string]$Serial)
Repair-AdbConnection -AdbExe $AdbExe -Serial $Serial
for ($pass = 1; $pass -le 3; $pass++) {
    $dumpOk = $false
    & $AdbExe -s $Serial shell uiautomator dump /sdcard/ui_dump.xml 2>$null | Out-Null
    $xmlText = (& $AdbExe -s $Serial shell cat /sdcard/ui_dump.xml 2>$null | Out-String)
    & $AdbExe -s $Serial shell rm -f /sdcard/ui_dump.xml 2>$null | Out-Null

    $tapped = $false
    if ($xmlText -match "<hierarchy") {
        $dumpOk = $true
        try {
            [xml]$doc = $xmlText
            $nodes = $doc.SelectNodes("//node[@clickable='true']")
            foreach ($n in $nodes) {
                $txt = ($n.GetAttribute("text") + " " + $n.GetAttribute("content-desc")).Trim()
                if ($txt -match $popupPattern) {
                    $bounds = $n.GetAttribute("bounds")
                    if ($bounds -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                        $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2)
                        $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
                        & $AdbExe -s $Serial shell input tap $cx $cy 2>$null | Out-Null
                        $tapped = $true
                        Start-Sleep -Milliseconds 800
                        break
                    }
                }
            }
        } catch {}
    }

    if (-not $tapped) {
        $sz = (& $AdbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
        $sw = 540; $sh = 960
        if ($sz -match "(\d+)x(\d+)") { $sw = [int]$matches[1]; $sh = [int]$matches[2] }
        if ($pass -eq 1) {
            # Tap close 'X' on centered announcement card (scaled to screen size)
            $closeX = [int][math]::Round($sw * 0.80)
            $closeY = [int][math]::Round($sh * 0.16)
            & $AdbExe -s $Serial shell input tap $closeX $closeY 2>$null | Out-Null
            Start-Sleep -Milliseconds 800
        } elseif ($pass -eq 2) {
            # Fallback: tap '關閉並無需再提示' or Android Back
            $dontShowX = [int][math]::Round($sw * 0.25)
            $dontShowY = [int][math]::Round($sh * 0.16)
            & $AdbExe -s $Serial shell input tap $dontShowX $dontShowY 2>$null | Out-Null
            Start-Sleep -Milliseconds 600
            & $AdbExe -s $Serial shell input keyevent 4 2>$null | Out-Null
            Start-Sleep -Milliseconds 700
        } else {
            break
        }
    }
}
}

function Start-GreenWithRetry {
param([string]$LdConsole, [string]$AdbExe, [int]$Index, [string]$Serial, [string]$Pkg, [int]$WaitSec)
for ($attempt = 1; $attempt -le 2; $attempt++) {
    Repair-AdbConnection -AdbExe $AdbExe -Serial $Serial
    & $LdConsole runapp --index $Index --packagename $Pkg 2>$null | Out-Null
    Start-Sleep -Seconds $WaitSec
    $appPid = (& $AdbExe -s $Serial shell "pidof $Pkg" 2>$null | Out-String).Trim()
    if ($appPid) { return $true }
    Dismiss-Popups -AdbExe $AdbExe -Serial $Serial
    Start-Sleep -Seconds 2
}
return $false
}

$tools = Find-LdTools
if (-not $tools) { Write-Error "Could not locate ldconsole.exe."; exit 1 }

$allInst = Get-LdInstances -LdConsole $tools.LdConsole
if (-not $allInst -or $allInst.Count -eq 0) { Write-Error "No LDPlayer instances found."; exit 1 }

$targets = @($allInst | Select-Object -First $MaxInstances)
Write-Host "Detected $($allInst.Count) instance(s); rotating $($targets.Count): $(($targets | ForEach-Object { "$($_.Index):$($_.Name)" }) -join ', ')" -ForegroundColor Cyan

$round = 0
while ($true) {
$round++
foreach ($inst in $targets) {
    $totalSw = [System.Diagnostics.Stopwatch]::StartNew()
    $status = "ok"
    $bootSec = 0; $appSec = 0; $qrOpenSec = 0; $capSec = 0; $quitSec = 0

    if (-not $KeepWarm) {
        foreach ($other in (Get-LdInstances -LdConsole $tools.LdConsole | Where-Object { $_.Running -and $_.Index -ne $inst.Index })) {
            & $tools.LdConsole quit --index $other.Index 2>$null | Out-Null
        }
    }

    $curInst = Get-LdInstances -LdConsole $tools.LdConsole | Where-Object { $_.Index -eq $inst.Index } | Select-Object -First 1
    $alreadyWarm = ($curInst -and $curInst.Running)

    if (-not $alreadyWarm) {
        & $tools.LdConsole launch --index $inst.Index 2>$null | Out-Null
    }

    $bootSw = [System.Diagnostics.Stopwatch]::StartNew()
    $bootRes = Wait-LdBoot -LdConsole $tools.LdConsole -AdbExe $tools.AdbExe -Index $inst.Index -Serial $inst.Serial -TimeoutSec $BootTimeoutSec
    $bootSw.Stop()
    $bootSec = if ($alreadyWarm) { 0 } else { $bootRes.Sec }

    if (-not $bootRes.Ok) {
        $status = "boot_timeout"
    } else {
        Dismiss-Popups -AdbExe $tools.AdbExe -Serial $inst.Serial

        $appSw = [System.Diagnostics.Stopwatch]::StartNew()
        $appOk = Start-GreenWithRetry -LdConsole $tools.LdConsole -AdbExe $tools.AdbExe -Index $inst.Index -Serial $inst.Serial -Pkg $PackageName -WaitSec $AppWaitSec
        $appSw.Stop()
        $appSec = [math]::Round($appSw.Elapsed.TotalSeconds, 2)

        if (-not $appOk) {
            $status = "app_not_running"
        } else {
            Dismiss-Popups -AdbExe $tools.AdbExe -Serial $inst.Serial

            $qrSw = [System.Diagnostics.Stopwatch]::StartNew()
            $sizeOut = (& $tools.AdbExe -s $inst.Serial shell wm size 2>$null | Out-String).Trim()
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
            & $tools.AdbExe -s $inst.Serial shell input tap $s1x $s1y 2>$null | Out-Null
            Start-Sleep -Milliseconds 1000
            Dismiss-Popups -AdbExe $tools.AdbExe -Serial $inst.Serial
            & $tools.AdbExe -s $inst.Serial shell input tap $s2x $s2y 2>$null | Out-Null
            Start-Sleep -Seconds $QrOpenWaitSec
            $qrSw.Stop()
            $qrOpenSec = [math]::Round($qrSw.Elapsed.TotalSeconds, 2)

            $capSw = [System.Diagnostics.Stopwatch]::StartNew()
            $fullPng = Join-Path $cacheDir "ld_idx$($inst.Index)_full.png"
            $cropPng = Join-Path $cacheDir "ld_idx$($inst.Index)_qr.png"
            $payloadJson = Join-Path $cacheDir "ld_idx$($inst.Index)_payload.json"
            $capturedUtc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

            if (Test-Path $fullPng) { Remove-Item $fullPng -Force -ErrorAction SilentlyContinue }
            & $tools.AdbExe -s $inst.Serial shell screencap -p /sdcard/ld_qr.png 2>$null | Out-Null
            & $tools.AdbExe -s $inst.Serial pull /sdcard/ld_qr.png $fullPng 2>$null | Out-Null
            & $tools.AdbExe -s $inst.Serial shell rm -f /sdcard/ld_qr.png 2>$null | Out-Null

            if ((Test-Path $fullPng) -and ((Get-Item $fullPng).Length -gt 0)) {
                if (Test-Path $cfgPath) {
                    Add-Type -AssemblyName System.Drawing
                    $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
                    $srcImg = [System.Drawing.Image]::FromFile($fullPng)
                    try {
                        $cw = [Math]::Min([int]$cfg.width,  [Math]::Max(1, $srcImg.Width  - [int]$cfg.x))
                        $ch = [Math]::Min([int]$cfg.height, [Math]::Max(1, $srcImg.Height - [int]$cfg.y))
                        $rect = New-Object System.Drawing.Rectangle([int]$cfg.x, [int]$cfg.y, $cw, $ch)
                        $cropBmp = $srcImg.Clone($rect, $srcImg.PixelFormat)
                        try { $cropBmp.Save($cropPng, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $cropBmp.Dispose() }
                    } finally { $srcImg.Dispose() }
                } else {
                    Copy-Item -Path $fullPng -Destination $cropPng -Force
                }
                if ((Test-Path $decodeScript) -and (Test-Path $pyExe)) {
                    & $pyExe $decodeScript $cropPng $payloadJson "LD-$($inst.Name)" $fullPng $capturedUtc 2>$null | Out-Null
                    if ($LASTEXITCODE -ne 0) { $status = "decode_failed" }
                }
            } else {
                $status = "capture_failed"
            }
            $capSw.Stop()
            $capSec = [math]::Round($capSw.Elapsed.TotalSeconds, 2)
        }
    }

    if (-not $KeepWarm) {
        $quitSw = [System.Diagnostics.Stopwatch]::StartNew()
        & $tools.LdConsole quit --index $inst.Index 2>$null | Out-Null
        Start-Sleep -Seconds $CoolDownSec
        $quitSw.Stop()
        $quitSec = [math]::Round($quitSw.Elapsed.TotalSeconds, 2)
    }

    $totalSw.Stop()
    $totalSec = [math]::Round($totalSw.Elapsed.TotalSeconds, 2)

    $rec = [ordered]@{
        ts_utc       = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        round        = $round
        index        = $inst.Index
        name         = $inst.Name
        serial       = $inst.Serial
        status       = $status
        boot_sec     = $bootSec
        app_sec      = $appSec
        qr_open_sec  = $qrOpenSec
        capture_sec  = $capSec
        quit_sec     = $quitSec
        total_sec    = $totalSec
    }
    ($rec | ConvertTo-Json -Compress) | Add-Content -Path $latencyLog -Encoding UTF8

    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] R$round | [$($inst.Index)] $($inst.Name) -> $status | boot=${bootSec}s app=${appSec}s qr=${qrOpenSec}s cap=${capSec}s quit=${quitSec}s | total=${totalSec}s" -ForegroundColor Green
}

if ($Once) { break }
Start-Sleep -Seconds $RoundPauseSec
}
