param(
[string]$PackageName = "hk.gov.epd.green",
[int]$MaxInstances = 4,
[int]$BootTimeoutSec = 180,
[int]$AppReadyTimeoutSec = 35,
[int]$QrOpenWaitSec = 4,
[int]$CoolDownSec = 4,
[int]$RoundPauseSec = 15,
[switch]$TuneVmSpecs,
[switch]$Once
)

$ErrorActionPreference = "Continue"
$pyExe        = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$baseDir      = "C:\qr-relay"
$cacheDir     = Join-Path $baseDir "cache"
$smartDir     = Join-Path $cacheDir "smart"
$cfgPath      = Join-Path $baseDir "crop_config.json"
$flowPath     = Join-Path $baseDir "qr_flow.json"
$decodeScript = Join-Path $baseDir "decode_qr_local.py"
$logPath      = Join-Path $cacheDir "smart_heal_green.jsonl"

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
            Index   = $idx
            Name    = $p[1]
            Running = ($p[4] -eq "1")
            Serial  = "127.0.0.1:$(5555 + ($idx * 2))"
        }
    }
}
return $out
}

function Stop-OtherInstances {
param([int]$KeepIndex)
foreach ($inst in (Get-Instances)) {
    if ($inst.Index -ne $KeepIndex) {
        $isRun = ((& $ldConsole isrunning --index $inst.Index 2>$null | Out-String).Trim() -eq "running")
        if ($isRun) {
            & $ldConsole quit --index $inst.Index 2>$null | Out-Null
        }
    }
}
Start-Sleep -Seconds 3
}

function Apply-ConservativeVmTuning {
param([int]$Index)
if (-not $TuneVmSpecs) { return }
$isRun = ((& $ldConsole isrunning --index $Index 2>$null | Out-String).Trim() -eq "running")
if (-not $isRun) {
    & $ldConsole modify --index $Index --cpu 2 --memory 2048 --resolution 540,960,240 2>$null | Out-Null
}
}

function Ensure-AdbReady {
param([string]$Serial)
$ok = ((& $adbExe -s $Serial shell echo ok 2>$null | Out-String).Trim() -eq "ok")
if (-not $ok) {
    & $adbExe connect $Serial 2>$null | Out-Null
    Start-Sleep -Seconds 1
    $ok = ((& $adbExe -s $Serial shell echo ok 2>$null | Out-String).Trim() -eq "ok")
}
if (-not $ok) {
    & $adbExe kill-server 2>$null | Out-Null
    Start-Sleep -Seconds 2
    & $adbExe start-server 2>$null | Out-Null
    & $adbExe connect $Serial 2>$null | Out-Null
    Start-Sleep -Seconds 2
}
}

function Wait-InstanceBoot {
param([int]$Index, [string]$Serial, [int]$TimeoutSec)
$deadline = (Get-Date).AddSeconds($TimeoutSec)
while ((Get-Date) -lt $deadline) {
    $isRun = ((& $ldConsole isrunning --index $Index 2>$null | Out-String).Trim() -eq "running")
    if ($isRun) {
        Ensure-AdbReady -Serial $Serial
        $boot = (& $adbExe -s $Serial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
        if ($boot -eq "1") {
            Start-Sleep -Seconds 3
            return $true
        }
    }
    Start-Sleep -Seconds 2
}
return $false
}

function Get-ForegroundInfo {
param([string]$Serial)
$info = (& $adbExe -s $Serial shell "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim()
if (-not $info) {
    $info = (& $adbExe -s $Serial shell "dumpsys activity activities | grep -E 'mResumedActivity|topResumedActivity'" 2>$null | Out-String).Trim()
}
return $info
}

function Smart-DismissOverlays {
param([string]$Serial, [string]$Pkg)
$sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
$w = 540; $h = 960
if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }

for ($step = 1; $step -le 3; $step++) {
    $fg = Get-ForegroundInfo -Serial $Serial
    # Skip dismissal taps if we are on the launcher home screen
    if ($fg -match "com\.android\.launcher|com\.ldmnq\.launcher") { return }

    $dumped = $false
    & $adbExe -s $Serial shell uiautomator dump /sdcard/smart_ui.xml 2>$null | Out-Null
    $xml = (& $adbExe -s $Serial shell cat /sdcard/smart_ui.xml 2>$null | Out-String)
    & $adbExe -s $Serial shell rm -f /sdcard/smart_ui.xml 2>$null | Out-Null

    $acted = $false
    if ($xml -match "<hierarchy") {
        $dumped = $true
        try {
            [xml]$doc = $xml
            foreach ($node in $doc.SelectNodes("//node[@clickable='true']")) {
                $label = ($node.GetAttribute("text") + " " + $node.GetAttribute("content-desc")).Trim()
                if ($label -match $dismissRegex -and $node.GetAttribute("bounds") -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                    $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2)
                    $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
                    & $adbExe -s $Serial shell input tap $cx $cy 2>$null | Out-Null
                    $acted = $true
                    Start-Sleep -Milliseconds 900
                    break
                }
            }
        } catch {}
    }

    if (-not $acted) {
        if ($step -eq 1) {
            # Modal close 'X' on centered card (scaled)
            $x1 = [int][math]::Round($w * 0.80)
            $y1 = [int][math]::Round($h * 0.16)
            & $adbExe -s $Serial shell input tap $x1 $y1 2>$null | Out-Null
            Start-Sleep -Milliseconds 800
        } elseif ($step -eq 2 -and (-not $dumped)) {
            & $adbExe -s $Serial shell input keyevent 4 2>$null | Out-Null
            Start-Sleep -Milliseconds 800
        } else {
            break
        }
    }
}
}

function Bring-GreenToFront {
param([int]$Index, [string]$Serial, [string]$Pkg, [int]$TimeoutSec)
$deadline = (Get-Date).AddSeconds($TimeoutSec)
for ($attempt = 1; $attempt -le 3; $attempt++) {
    Ensure-AdbReady -Serial $Serial
    & $ldConsole runapp --index $Index --packagename $Pkg 2>$null | Out-Null
    Start-Sleep -Seconds 2
    & $adbExe -s $Serial shell monkey -p $Pkg -c android.intent.category.LAUNCHER 1 2>$null | Out-Null

    while ((Get-Date) -lt $deadline) {
        $pidStr = (& $adbExe -s $Serial shell "pidof $Pkg" 2>$null | Out-String).Trim()
        $fg = Get-ForegroundInfo -Serial $Serial
        if ($pidStr -and ($fg -match [regex]::Escape($Pkg))) {
            Start-Sleep -Seconds 4
            $pidCheck = (& $adbExe -s $Serial shell "pidof $Pkg" 2>$null | Out-String).Trim()
            $fgCheck = Get-ForegroundInfo -Serial $Serial
            if ($pidCheck -and ($fgCheck -match [regex]::Escape($Pkg))) {
                return $true
            }
        }
        Start-Sleep -Seconds 2
    }
}
return $false
}

function Capture-And-DecodeQr {
param([int]$Index, [string]$Name, [string]$Serial, [string]$Pkg)
$sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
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

$fullPng = Join-Path $smartDir "idx${Index}_full.png"
$cropPng = Join-Path $smartDir "idx${Index}_qr.png"
$payloadJson = Join-Path $smartDir "idx${Index}_payload.json"
$utc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

for ($tryStep = 1; $tryStep -le 2; $tryStep++) {
    Smart-DismissOverlays -Serial $Serial -Pkg $Pkg
    & $adbExe -s $Serial shell input tap $s1x $s1y 2>$null | Out-Null
    Start-Sleep -Milliseconds 1000
    Smart-DismissOverlays -Serial $Serial -Pkg $Pkg
    & $adbExe -s $Serial shell input tap $s2x $s2y 2>$null | Out-Null
    Start-Sleep -Seconds $QrOpenWaitSec
    Smart-DismissOverlays -Serial $Serial -Pkg $Pkg

    if (Test-Path $fullPng) { Remove-Item $fullPng -Force -ErrorAction SilentlyContinue }
    & $adbExe -s $Serial shell screencap -p /sdcard/smart_qr.png 2>$null | Out-Null
    & $adbExe -s $Serial pull /sdcard/smart_qr.png $fullPng 2>$null | Out-Null
    & $adbExe -s $Serial shell rm -f /sdcard/smart_qr.png 2>$null | Out-Null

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
            & $pyExe $decodeScript $cropPng $payloadJson "LD-$Name" $fullPng $utc 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0 -and (Test-Path $payloadJson)) {
                return "ok"
            }
        } else {
            return "ok"
        }
    }
}
return "decode_failed"
}

$allInst = Get-Instances
if (-not $allInst -or $allInst.Count -eq 0) { Write-Error "No LDPlayer instances found."; exit 1 }

$targets = @($allInst | Select-Object -First $MaxInstances)
$round = 0

while ($true) {
$round++
foreach ($inst in $targets) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $healed = $false
    $status = "ok"

    # Multi-instance rule: run 1 instance at a time so CPU/RAM/disk are not contended
    Stop-OtherInstances -KeepIndex $inst.Index
    Apply-ConservativeVmTuning -Index $inst.Index

    $isRun = ((& $ldConsole isrunning --index $inst.Index 2>$null | Out-String).Trim() -eq "running")
    if (-not $isRun) {
        & $ldConsole launch --index $inst.Index 2>$null | Out-Null
    }

    $bootOk = Wait-InstanceBoot -Index $inst.Index -Serial $inst.Serial -TimeoutSec $BootTimeoutSec
    if (-not $bootOk) {
        $healed = $true
        & $ldConsole quit --index $inst.Index 2>$null | Out-Null
        Start-Sleep -Seconds $CoolDownSec
        & $ldConsole launch --index $inst.Index 2>$null | Out-Null
        $bootOk = Wait-InstanceBoot -Index $inst.Index -Serial $inst.Serial -TimeoutSec $BootTimeoutSec
    }

    if (-not $bootOk) {
        $status = "boot_timeout"
    } else {
        $fgOk = Bring-GreenToFront -Index $inst.Index -Serial $inst.Serial -Pkg $PackageName -TimeoutSec $AppReadyTimeoutSec
        if (-not $fgOk) {
            $healed = $true
            & $ldConsole quit --index $inst.Index 2>$null | Out-Null
            Start-Sleep -Seconds $CoolDownSec
            & $ldConsole launch --index $inst.Index 2>$null | Out-Null
            if (Wait-InstanceBoot -Index $inst.Index -Serial $inst.Serial -TimeoutSec $BootTimeoutSec) {
                $fgOk = Bring-GreenToFront -Index $inst.Index -Serial $inst.Serial -Pkg $PackageName -TimeoutSec $AppReadyTimeoutSec
            }
        }

        if (-not $fgOk) {
            $status = "app_not_foreground"
        } else {
            $status = Capture-And-DecodeQr -Index $inst.Index -Name $inst.Name -Serial $inst.Serial -Pkg $PackageName
            if ($status -ne "ok") {
                # One self-heal pass: re-launch app & retry overlay dismissal + QR open
                $healed = $true
                if (Bring-GreenToFront -Index $inst.Index -Serial $inst.Serial -Pkg $PackageName -TimeoutSec 20) {
                    $status = Capture-And-DecodeQr -Index $inst.Index -Name $inst.Name -Serial $inst.Serial -Pkg $PackageName
                }
            }
        }
    }

    # Cleanly quit before rotating to next instance so RAM/CPU/disk settle
    & $ldConsole quit --index $inst.Index 2>$null | Out-Null
    Start-Sleep -Seconds $CoolDownSec

    $sw.Stop()
    $entry = [ordered]@{
        ts_utc    = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        round     = $round
        index     = $inst.Index
        name      = $inst.Name
        serial    = $inst.Serial
        status    = $status
        healed    = $healed
        elapsed_s = [math]::Round($sw.Elapsed.TotalSeconds, 2)
    }
    ($entry | ConvertTo-Json -Compress) | Add-Content -Path $logPath -Encoding UTF8
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] R$round | [$($inst.Index)] $($inst.Name) -> $status (healed=$healed, $($entry.elapsed_s)s)" -ForegroundColor Green
}

if ($Once) { break }
Start-Sleep -Seconds $RoundPauseSec
}
