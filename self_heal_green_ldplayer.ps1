param(
[string]$PackageName = "hk.gov.epd.green",
[int]$MaxInstances = 4,
[int]$BootTimeoutSec = 180,
[int]$AppReadyTimeoutSec = 30,
[int]$QrOpenWaitSec = 4,
[int]$CoolDownSec = 4,
[int]$RoundPauseSec = 15,
[switch]$KeepWarm,
[switch]$Once
)

$ErrorActionPreference = "Continue"
$pyExe        = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$baseDir      = "C:\qr-relay"
$cacheDir     = Join-Path $baseDir "cache"
$healDir      = Join-Path $cacheDir "heal"
$cfgPath      = Join-Path $baseDir "crop_config.json"
$flowPath     = Join-Path $baseDir "qr_flow.json"
$decodeScript = Join-Path $baseDir "decode_qr_local.py"
$logPath      = Join-Path $cacheDir "self_heal_green.jsonl"

# Unicode escapes for popup dismissal buttons:
# 關閉並無需再提示, 關閉, 確定, 知道了, 略過
$popupPattern = "(" +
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
$ldDir = if ($ldConsole) { Split-Path $ldConsole -Parent } else { "" }
$adbExe = @("C:\AndroidSdk\platform-tools\adb.exe", (Join-Path $ldDir "adb.exe")) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1

function Repair-Adb {
param([string]$Serial)
$ping = (& $adbExe -s $Serial shell echo ok 2>$null | Out-String).Trim()
if ($ping -ne "ok") {
    & $adbExe kill-server 2>$null | Out-Null
    Start-Sleep -Seconds 2
    & $adbExe start-server 2>$null | Out-Null
    & $adbExe connect $Serial 2>$null | Out-Null
    Start-Sleep -Seconds 2
}
}

function Get-TopWindow {
param([string]$Serial)
$win = (& $adbExe -s $Serial shell "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim()
if (-not $win) {
    $win = (& $adbExe -s $Serial shell "dumpsys activity activities | grep -E 'mResumedActivity|topResumedActivity'" 2>$null | Out-String).Trim()
}
return $win
}

function Dismiss-ModalIfPresent {
param([string]$Serial)
$top = Get-TopWindow -Serial $Serial
# Do not send Back or dismiss taps if already on launcher home
if ($top -match "com\.android\.launcher|com\.ldmnq\.launcher") { return }

& $adbExe -s $Serial shell uiautomator dump /sdcard/heal_ui.xml 2>$null | Out-Null
$xml = (& $adbExe -s $Serial shell cat /sdcard/heal_ui.xml 2>$null | Out-String)
& $adbExe -s $Serial shell rm -f /sdcard/heal_ui.xml 2>$null | Out-Null

if ($xml -match "<hierarchy") {
    try {
        [xml]$doc = $xml
        foreach ($n in $doc.SelectNodes("//node[@clickable='true']")) {
            $txt = ($n.GetAttribute("text") + " " + $n.GetAttribute("content-desc")).Trim()
            if ($txt -match $popupPattern -and $n.GetAttribute("bounds") -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2)
                $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
                & $adbExe -s $Serial shell input tap $cx $cy 2>$null | Out-Null
                Start-Sleep -Milliseconds 800
                return
            }
        }
    } catch {}
}
}

function Ensure-GreenForeground {
param([int]$Index, [string]$Serial, [string]$Pkg, [int]$TimeoutSec)
$deadline = (Get-Date).AddSeconds($TimeoutSec)
for ($cycle = 1; $cycle -le 3; $cycle++) {
    Repair-Adb -Serial $Serial
    & $ldConsole runapp --index $Index --packagename $Pkg 2>$null | Out-Null
    Start-Sleep -Seconds 2
    & $adbExe -s $Serial shell monkey -p $Pkg -c android.intent.category.LAUNCHER 1 2>$null | Out-Null

    while ((Get-Date) -lt $deadline) {
        $appPid = (& $adbExe -s $Serial shell "pidof $Pkg" 2>$null | Out-String).Trim()
        $top = Get-TopWindow -Serial $Serial
        if ($appPid -and ($top -match [regex]::Escape($Pkg))) {
            # Give Flutter/LSPatch an extra moment to render past black splash
            Start-Sleep -Seconds 4
            $stillPid = (& $adbExe -s $Serial shell "pidof $Pkg" 2>$null | Out-String).Trim()
            $stillTop = Get-TopWindow -Serial $Serial
            if ($stillPid -and ($stillTop -match [regex]::Escape($Pkg))) {
                return $true
            }
        }
        Start-Sleep -Seconds 2
    }
}
return $false
}

function Restart-InstanceClean {
param([int]$Index)
& $ldConsole quit --index $Index 2>$null | Out-Null
Start-Sleep -Seconds 4
& $ldConsole launch --index $Index 2>$null | Out-Null
}

$instList = @()
foreach ($line in (& $ldConsole list2 2>$null)) {
$p = $line -split ","
if ($p.Count -ge 5 -and ($p[0] -match "^\d+$")) {
    $idx = [int]$p[0]
    $instList += [PSCustomObject]@{
        Index  = $idx
        Name   = $p[1]
        Serial = "127.0.0.1:$(5555 + ($idx * 2))"
    }
}
}

$targets = @($instList | Select-Object -First $MaxInstances)
$round = 0

while ($true) {
$round++
foreach ($inst in $targets) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $status = "ok"
    $healed = $false

    if (-not $KeepWarm) {
        foreach ($other in ($instList | Where-Object { $_.Index -ne $inst.Index })) {
            $r = ((& $ldConsole isrunning --index $other.Index 2>$null | Out-String).Trim() -eq "running")
            if ($r) { & $ldConsole quit --index $other.Index 2>$null | Out-Null }
        }
    }

    $isRun = ((& $ldConsole isrunning --index $inst.Index 2>$null | Out-String).Trim() -eq "running")
    if (-not $isRun) {
        & $ldConsole launch --index $inst.Index 2>$null | Out-Null
    }

    $booted = $false
    $bootDeadline = (Get-Date).AddSeconds($BootTimeoutSec)
    while ((Get-Date) -lt $bootDeadline) {
        Repair-Adb -Serial $inst.Serial
        $b = (& $adbExe -s $inst.Serial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
        if ($b -eq "1") { $booted = $true; break }
        Start-Sleep -Seconds 2
    }

    if (-not $booted) {
        Restart-InstanceClean -Index $inst.Index
        $healed = $true
        $status = "boot_timeout"
    } else {
        $fgOk = Ensure-GreenForeground -Index $inst.Index -Serial $inst.Serial -Pkg $PackageName -TimeoutSec $AppReadyTimeoutSec
        if (-not $fgOk) {
            Restart-InstanceClean -Index $inst.Index
            $healed = $true
            $status = "app_not_foreground"
        } else {
            Dismiss-ModalIfPresent -Serial $inst.Serial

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

            & $adbExe -s $inst.Serial shell input tap $s1x $s1y 2>$null | Out-Null
            Start-Sleep -Milliseconds 1000
            Dismiss-ModalIfPresent -Serial $inst.Serial
            & $adbExe -s $inst.Serial shell input tap $s2x $s2y 2>$null | Out-Null
            Start-Sleep -Seconds $QrOpenWaitSec

            $fullPng = Join-Path $healDir "idx$($inst.Index)_full.png"
            $cropPng = Join-Path $healDir "idx$($inst.Index)_qr.png"
            $payloadJson = Join-Path $healDir "idx$($inst.Index)_payload.json"
            $utc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

            if (Test-Path $fullPng) { Remove-Item $fullPng -Force -ErrorAction SilentlyContinue }
            & $adbExe -s $inst.Serial shell screencap -p /sdcard/heal_cap.png 2>$null | Out-Null
            & $adbExe -s $inst.Serial pull /sdcard/heal_cap.png $fullPng 2>$null | Out-Null
            & $adbExe -s $inst.Serial shell rm -f /sdcard/heal_cap.png 2>$null | Out-Null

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
                    & $pyExe $decodeScript $cropPng $payloadJson "LD-$($inst.Name)" $fullPng $utc 2>$null | Out-Null
                    if ($LASTEXITCODE -ne 0) { $status = "decode_failed" }
                }
            } else {
                $status = "capture_failed"
            }
        }
    }

    if (-not $KeepWarm) {
        & $ldConsole quit --index $inst.Index 2>$null | Out-Null
        Start-Sleep -Seconds $CoolDownSec
    }

    $sw.Stop()
    $row = [ordered]@{
        ts_utc    = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        round     = $round
        index     = $inst.Index
        name      = $inst.Name
        serial    = $inst.Serial
        status    = $status
        healed    = $healed
        elapsed_s = [math]::Round($sw.Elapsed.TotalSeconds, 2)
    }
    ($row | ConvertTo-Json -Compress) | Add-Content -Path $logPath -Encoding UTF8
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] R$round | [$($inst.Index)] $($inst.Name) -> $status (healed=$healed, $($row.elapsed_s)s)" -ForegroundColor Green
}

if ($Once) { break }
Start-Sleep -Seconds $RoundPauseSec
}
