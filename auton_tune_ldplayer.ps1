param(
[string]$PackageName = "hk.gov.epd.green",
[int]$MaxInstances = 4,
[int]$BootTimeoutSec = 150,
[int]$AppWaitSec = 8,
[int]$QrOpenWaitSec = 4
)

$ErrorActionPreference = "Continue"
$pyExe        = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$baseDir      = "C:\qr-relay"
$cacheDir     = Join-Path $baseDir "cache"
$diagDir      = Join-Path $cacheDir "diag"
$cfgPath      = Join-Path $baseDir "crop_config.json"
$flowPath     = Join-Path $baseDir "qr_flow.json"
$decodeScript = Join-Path $baseDir "decode_qr_local.py"
$reportPath   = Join-Path $cacheDir "diag_report.json"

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

function Save-ScreenAndUi {
param([string]$Serial, [string]$Prefix)
$pngPath = Join-Path $diagDir "$Prefix.png"
$xmlPath = Join-Path $diagDir "$Prefix.xml"
& $adbExe -s $Serial shell screencap -p /sdcard/diag_cap.png 2>$null | Out-Null
& $adbExe -s $Serial pull /sdcard/diag_cap.png $pngPath 2>$null | Out-Null
& $adbExe -s $Serial shell rm -f /sdcard/diag_cap.png 2>$null | Out-Null

& $adbExe -s $Serial shell uiautomator dump /sdcard/diag_ui.xml 2>$null | Out-Null
$xml = (& $adbExe -s $Serial shell cat /sdcard/diag_ui.xml 2>$null | Out-String)
& $adbExe -s $Serial shell rm -f /sdcard/diag_ui.xml 2>$null | Out-Null
if ($xml -match "<hierarchy") {
    [System.IO.File]::WriteAllText($xmlPath, $xml, [System.Text.UTF8Encoding]::new($false))
}
return @{ Png = $pngPath; Xml = $xml }
}

function Try-DismissUi {
param([string]$Serial, [string]$XmlText)
$actions = @()
if ($XmlText -match "<hierarchy") {
    try {
        [xml]$doc = $XmlText
        foreach ($n in $doc.SelectNodes("//node[@clickable='true']")) {
            $txt = ($n.GetAttribute("text") + " " + $n.GetAttribute("content-desc")).Trim()
            if ($txt -match $popupPattern -and $n.GetAttribute("bounds") -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2)
                $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
                & $adbExe -s $Serial shell input tap $cx $cy 2>$null | Out-Null
                $actions += "tap_node:$txt@($cx,$cy)"
                Start-Sleep -Milliseconds 800
                return $actions
            }
        }
    } catch {}
}

$sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
$w = 540; $h = 960
if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }

# Try top-right 'X' on modal card, then '關閉並無需再提示', then Android Back
$candidates = @(
    @{ Name = "card_close_x";    X = [int][math]::Round($w * 0.80); Y = [int][math]::Round($h * 0.16) },
    @{ Name = "dont_show_again"; X = [int][math]::Round($w * 0.25); Y = [int][math]::Round($h * 0.16) }
)
foreach ($c in $candidates) {
    & $adbExe -s $Serial shell input tap $c.X $c.Y 2>$null | Out-Null
    $actions += "tap_$($c.Name)@($($c.X),$($c.Y))"
    Start-Sleep -Milliseconds 700
}
& $adbExe -s $Serial shell input keyevent 4 2>$null | Out-Null
$actions += "keyevent_back"
Start-Sleep -Milliseconds 700
return $actions
}

$instRows = @()
foreach ($line in (& $ldConsole list2 2>$null)) {
$p = $line -split ","
if ($p.Count -ge 5 -and ($p[0] -match "^\d+$")) {
    $idx = [int]$p[0]
    $instRows += [PSCustomObject]@{
        Index   = $idx
        Name    = $p[1]
        Running = ($p[4] -eq "1")
        Serial  = "127.0.0.1:$(5555 + ($idx * 2))"
    }
}
}

$results = @()
foreach ($inst in @($instRows | Select-Object -First $MaxInstances)) {
$entry = [ordered]@{
    index          = $inst.Index
    name           = $inst.Name
    serial         = $inst.Serial
    booted         = $false
    app_pid        = ""
    dismiss_actions= @()
    qr_decoded     = $false
    qr_payload_file= ""
    screenshots    = @{}
    error          = ""
}

# Keep only 1 instance open at a time to reduce host contention
foreach ($other in ($instRows | Where-Object { $_.Index -ne $inst.Index })) {
    $isOtherRun = ((& $ldConsole isrunning --index $other.Index 2>$null | Out-String).Trim() -eq "running")
    if ($isOtherRun) {
        & $ldConsole quit --index $other.Index 2>$null | Out-Null
    }
}
Start-Sleep -Seconds 3

$isRun = ((& $ldConsole isrunning --index $inst.Index 2>$null | Out-String).Trim() -eq "running")
if (-not $isRun) {
    & $ldConsole launch --index $inst.Index 2>$null | Out-Null
}

$deadline = (Get-Date).AddSeconds($BootTimeoutSec)
while ((Get-Date) -lt $deadline) {
    & $adbExe connect $inst.Serial 2>$null | Out-Null
    $boot = (& $adbExe -s $inst.Serial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
    if ($boot -eq "1") { $entry.booted = $true; break }
    Start-Sleep -Seconds 2
}

if (-not $entry.booted) {
    $entry.error = "boot_timeout"
    $results += [PSCustomObject]$entry
    continue
}

Start-Sleep -Seconds 3
$s0 = Save-ScreenAndUi -Serial $inst.Serial -Prefix "idx$($inst.Index)_01_postboot"
$entry.screenshots.postboot = $s0.Png
$entry.dismiss_actions += Try-DismissUi -Serial $inst.Serial -XmlText $s0.Xml

& $ldConsole runapp --index $inst.Index --packagename $PackageName 2>$null | Out-Null
Start-Sleep -Seconds $AppWaitSec
$entry.app_pid = (& $adbExe -s $inst.Serial shell "pidof $PackageName" 2>$null | Out-String).Trim()

$s1 = Save-ScreenAndUi -Serial $inst.Serial -Prefix "idx$($inst.Index)_02_postapp"
$entry.screenshots.postapp = $s1.Png
$entry.dismiss_actions += Try-DismissUi -Serial $inst.Serial -XmlText $s1.Xml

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
& $adbExe -s $inst.Serial shell input tap $s2x $s2y 2>$null | Out-Null
Start-Sleep -Seconds $QrOpenWaitSec

$s2 = Save-ScreenAndUi -Serial $inst.Serial -Prefix "idx$($inst.Index)_03_qrstage"
$entry.screenshots.qrstage = $s2.Png

$cropPng = Join-Path $diagDir "idx$($inst.Index)_03_crop.png"
$payloadJson = Join-Path $diagDir "idx$($inst.Index)_payload.json"
if (Test-Path $s2.Png) {
    if (Test-Path $cfgPath) {
        Add-Type -AssemblyName System.Drawing
        $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
        $src = [System.Drawing.Image]::FromFile($s2.Png)
        try {
            $cw = [Math]::Min([int]$cfg.width,  [Math]::Max(1, $src.Width  - [int]$cfg.x))
            $ch = [Math]::Min([int]$cfg.height, [Math]::Max(1, $src.Height - [int]$cfg.y))
            $bmp = $src.Clone((New-Object System.Drawing.Rectangle([int]$cfg.x, [int]$cfg.y, $cw, $ch)), $src.PixelFormat)
            try { $bmp.Save($cropPng, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $bmp.Dispose() }
        } finally { $src.Dispose() }
    } else {
        Copy-Item -Path $s2.Png -Destination $cropPng -Force
    }
    if ((Test-Path $decodeScript) -and (Test-Path $pyExe)) {
        $utc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
        & $pyExe $decodeScript $cropPng $payloadJson "LD-$($inst.Name)" $s2.Png $utc 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0 -and (Test-Path $payloadJson)) {
            $entry.qr_decoded = $true
            $entry.qr_payload_file = $payloadJson
        }
    }
}

$results += [PSCustomObject]$entry
}

$report = [ordered]@{
generated_utc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
ld_console    = $ldConsole
adb_exe       = $adbExe
crop_config   = if (Test-Path $cfgPath) { (Get-Content $cfgPath -Raw) } else { "" }
qr_flow       = if (Test-Path $flowPath) { (Get-Content $flowPath -Raw) } else { "" }
instances     = $results
}
$report | ConvertTo-Json -Depth 6 | Set-Content -Path $reportPath -Encoding UTF8
Get-Content $reportPath
