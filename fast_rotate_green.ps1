param(
[string]$PackageName = "hk.gov.epd.green",
[int]$MaxInstances = 4,
[int]$BootTimeoutSec = 120,
[int]$RoundPauseSec = 0,
[switch]$Once
)

$ErrorActionPreference = "Continue"
$pyExe        = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$baseDir      = "C:\qr-relay"
$cacheDir     = Join-Path $baseDir "cache"
$fastDir      = Join-Path $cacheDir "fast"
$cfgPath      = Join-Path $baseDir "crop_config.json"
$flowPath     = Join-Path $baseDir "qr_flow.json"
$decodeScript = Join-Path $baseDir "decode_qr_local.py"
$logPath      = Join-Path $cacheDir "fast_rotate_green.jsonl"

# 關閉並無需再提示, 關閉, 確定, 知道了, 略過
$dismissRegex = "(" +
"\u95dc\u9589\u4e26\u7121\u9700\u518d\u63d0\u793a|" +
"\u95dc\u9589|\u78ba\u5b9a|\u77e5\u9053\u4e86|\u7565\u904e|" +
"Close|Dismiss|Skip|OK|Got it|\u00d7|^X$)"

$ldPaths = @(
"C:\LDPlayer\LDPlayer9\ldconsole.exe",
"C:\LDPlayer\LDPlayer14\ldconsole.exe",
"D:\LDPlayer\LDPlayer9\ldconsole.exe",
"D:\LDPlayer\LDPlayer14\ldconsole.exe"
)
$ldConsole = $ldPaths | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $ldConsole) {
$f = Get-ChildItem -Path @("C:\", "D:\") -Filter "ldconsole.exe" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
if ($f) { $ldConsole = $f.FullName }
}
if (-not $ldConsole) { Write-Error "ldconsole.exe not found."; exit 1 }

$ldDir = Split-Path $ldConsole -Parent
$adbExe = @("C:\AndroidSdk\platform-tools\adb.exe", (Join-Path $ldDir "adb.exe")) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1

function Get-Instances {
$out = @()
foreach ($line in (& $ldConsole list2 2>$null)) {
    $p = $line -split ","
    if ($p.Count -ge 5 -and ($p[0] -match "^\d+$")) {
        $idx = [int]$p[0]
        $out += [PSCustomObject]@{
            Index  = $idx
            Name   = $p[1]
            Serial = "127.0.0.1:$(5555 + ($idx * 2))"
        }
    }
}
return $out
}

function Stop-OtherInstances {
param([int]$KeepIndex)
$stoppedAny = $false
foreach ($inst in (Get-Instances)) {
    if ($inst.Index -ne $KeepIndex) {
        $r = ((& $ldConsole isrunning --index $inst.Index 2>$null | Out-String).Trim() -eq "running")
        if ($r) {
            & $ldConsole quit --index $inst.Index 2>$null | Out-Null
            $stoppedAny = $true
        }
    }
}
if ($stoppedAny) {
    Start-Sleep -Milliseconds 800
}
}

function Wait-BootFast {
param([int]$Index, [string]$Serial, [int]$TimeoutSec)
$deadline = (Get-Date).AddSeconds($TimeoutSec)
$connected = $false
while ((Get-Date) -lt $deadline) {
    $run = ((& $ldConsole isrunning --index $Index 2>$null | Out-String).Trim() -eq "running")
    if ($run) {
        if (-not $connected) {
            & $adbExe connect $Serial 2>$null | Out-Null
            $connected = $true
        }
        $boot = (& $adbExe -s $Serial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
        if ($boot -eq "1") {
            return $true
        }
    }
    Start-Sleep -Milliseconds 600
}
return $false
}

function Fast-DismissAnnouncements {
param([string]$Serial, [int]$MaxPasses = 3)
$sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
$w = 540; $h = 960
if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }

for ($p = 1; $p -le $MaxPasses; $p++) {
    & $adbExe -s $Serial shell uiautomator dump /sdcard/fast_ui.xml 2>$null | Out-Null
    $xml = (& $adbExe -s $Serial shell cat /sdcard/fast_ui.xml 2>$null | Out-String)
    & $adbExe -s $Serial shell rm -f /sdcard/fast_ui.xml 2>$null | Out-Null

    $foundDismiss = $false
    if ($xml -match "<hierarchy") {
        try {
            [xml]$doc = $xml
            foreach ($n in $doc.SelectNodes("//node[@clickable='true']")) {
                $txt = ($n.GetAttribute("text") + " " + $n.GetAttribute("content-desc")).Trim()
                if ($txt -match $dismissRegex -and $n.GetAttribute("bounds") -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                    $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2)
                    $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
                    & $adbExe -s $Serial shell input tap $cx $cy 2>$null | Out-Null
                    $foundDismiss = $true
                    Start-Sleep -Milliseconds 350
                    break
                }
            }
        } catch {}
    }

    if (-not $foundDismiss) {
        # If no clickable dismiss node found, check if screen looks like a centered modal card via quick tap on top-right X only if XML had modal keywords
        if ($xml -match "\u5ee3\u544a|\u516c\u544a|\u63d0\u793a|Announcement|Notice|Ad") {
            $xClose = [int][math]::Round($w * 0.80)
            $yClose = [int][math]::Round($h * 0.16)
            & $adbExe -s $Serial shell input tap $xClose $yClose 2>$null | Out-Null
            Start-Sleep -Milliseconds 350
        } else {
            break
        }
    }
}
}

function Wait-AppActiveFast {
param([int]$Index, [string]$Serial, [string]$Pkg, [int]$MaxSec = 20)
& $ldConsole runapp --index $Index --packagename $Pkg 2>$null | Out-Null
$deadline = (Get-Date).AddSeconds($MaxSec)
while ((Get-Date) -lt $deadline) {
    $pidNow = (& $adbExe -s $Serial shell "pidof $Pkg" 2>$null | Out-String).Trim()
    if ($pidNow) {
        $focus = (& $adbExe -s $Serial shell "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim()
        if ($focus -match [regex]::Escape($Pkg)) {
            return $true
        }
    }
    Start-Sleep -Milliseconds 400
}
return $false
}

function Start-BackgroundDecode {
param([string]$FullPng, [string]$CropPng, [string]$PayloadJson, [string]$Label, [string]$Utc)
$psCmd = {
    param($pyExe, $cfgPath, $decodeScript, $fullPng, $cropPng, $payloadJson, $label, $utc)
    if ((Test-Path $fullPng) -and ((Get-Item $fullPng).Length -gt 0)) {
        if (Test-Path $cfgPath) {
            Add-Type -AssemblyName System.Drawing
            $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
            $src = [System.Drawing.Image]::FromFile($fullPng)
            try {
                $cw = [Math]::Min([int]$cfg.width,  [Math]::Max(1, $src.Width  - [int]$cfg.x))
                $ch = [Math]::Min([int]$cfg.height, [Math]::Max(1, $src.Height - [int]$cfg.y))
                $bmp = $src.Clone((New-Object System.Drawing.Rectangle([int]$cfg.x, [int]$cfg.y, $cw, $ch)), $src.PixelFormat)
                try { $bmp.Save($cropPng, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $bmp.Dispose() }
            } finally { $src.Dispose() }
        } else {
            Copy-Item -Path $fullPng -Destination $cropPng -Force
        }
        if ((Test-Path $decodeScript) -and (Test-Path $pyExe)) {
            & $pyExe $decodeScript $cropPng $payloadJson $label $fullPng $utc 2>$null | Out-Null
        }
    }
}
return Start-Job -ScriptBlock $psCmd -ArgumentList $pyExe, $cfgPath, $decodeScript, $FullPng, $CropPng, $PayloadJson, $Label, $Utc
}

$allInst = Get-Instances
if (-not $allInst -or $allInst.Count -eq 0) { Write-Error "No LDPlayer instances found."; exit 1 }

$targets = @($allInst | Select-Object -First $MaxInstances)
$round = 0

while ($true) {
$round++
$prevDecodeJob = $null

foreach ($inst in $targets) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $status = "ok"

    Stop-OtherInstances -KeepIndex $inst.Index

    $isRun = ((& $ldConsole isrunning --index $inst.Index 2>$null | Out-String).Trim() -eq "running")
    if (-not $isRun) {
        & $ldConsole launch --index $inst.Index 2>$null | Out-Null
    }

    $bootOk = Wait-BootFast -Index $inst.Index -Serial $inst.Serial -TimeoutSec $BootTimeoutSec
    if (-not $bootOk) {
        $status = "boot_timeout"
    } else {
        $fgOk = Wait-AppActiveFast -Index $inst.Index -Serial $inst.Serial -Pkg $PackageName -MaxSec 22
        if (-not $fgOk) {
            $status = "app_not_active"
        } else {
            # 1) Dismiss announcements immediately until home/app is clear
            Fast-DismissAnnouncements -Serial $inst.Serial -MaxPasses 3

            $sz = (& $adbExe -s $inst.Serial shell wm size 2>$null | Out-String).Trim()
            $w = 540; $h = 960
            if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }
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

            # 2) Tap QR icon immediately, then 3) tap 'recycle'/QR trigger as bottom sheet opens
            & $adbExe -s $inst.Serial shell input tap $s1x $s1y 2>$null | Out-Null
            Start-Sleep -Milliseconds 450
            & $adbExe -s $inst.Serial shell input tap $s2x $s2y 2>$null | Out-Null
            Start-Sleep -Milliseconds 900

            # 4) Capture screen immediately and start quitting instance right away
            $fullPng = Join-Path $fastDir "idx$($inst.Index)_full.png"
            $cropPng = Join-Path $fastDir "idx$($inst.Index)_qr.png"
            $payloadJson = Join-Path $fastDir "idx$($inst.Index)_payload.json"
            $utc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

            if (Test-Path $fullPng) { Remove-Item $fullPng -Force -ErrorAction SilentlyContinue }
            & $adbExe -s $inst.Serial shell screencap -p /sdcard/fast_qr.png 2>$null | Out-Null
            & $adbExe -s $inst.Serial pull /sdcard/fast_qr.png $fullPng 2>$null | Out-Null
            & $adbExe -s $inst.Serial shell rm -f /sdcard/fast_qr.png 2>$null | Out-Null

            # Close LDPlayer immediately while decoding runs in background
            & $ldConsole quit --index $inst.Index 2>$null | Out-Null
            $prevDecodeJob = Start-BackgroundDecode -FullPng $fullPng -CropPng $cropPng -PayloadJson $payloadJson -Label "LD-$($inst.Name)" -Utc $utc
        }
    }

    if ($status -ne "ok") {
        & $ldConsole quit --index $inst.Index 2>$null | Out-Null
    }

    # 5) Wait only until this instance finishes quitting, then move straight to next instance
    $qDead = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $qDead) {
        $stillRun = ((& $ldConsole isrunning --index $inst.Index 2>$null | Out-String).Trim() -eq "running")
        if (-not $stillRun) { break }
        Start-Sleep -Milliseconds 300
    }
    Start-Sleep -Milliseconds 500

    if ($prevDecodeJob) {
        Receive-Job -Job $prevDecodeJob -Wait -ErrorAction SilentlyContinue | Out-Null
        Remove-Job -Job $prevDecodeJob -Force -ErrorAction SilentlyContinue
        $prevDecodeJob = $null
        if (-not (Test-Path $payloadJson)) { $status = "decode_failed" }
    }

    $sw.Stop()
    $rec = [ordered]@{
        ts_utc    = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        round     = $round
        index     = $inst.Index
        name      = $inst.Name
        serial    = $inst.Serial
        status    = $status
        elapsed_s = [math]::Round($sw.Elapsed.TotalSeconds, 2)
    }
    ($rec | ConvertTo-Json -Compress) | Add-Content -Path $logPath -Encoding UTF8
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] R$round | [$($inst.Index)] $($inst.Name) -> $status ($($rec.elapsed_s)s)" -ForegroundColor Green
}

if ($Once) { break }
if ($RoundPauseSec -gt 0) { Start-Sleep -Seconds $RoundPauseSec }
}
