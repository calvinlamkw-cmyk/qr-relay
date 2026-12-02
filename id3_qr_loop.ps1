param(
[string]$PackageName = "hk.gov.epd.green",
[int]$InstanceIndex = 3,
[string]$Serial = "127.0.0.1:5561",
[string]$AccountName = "Henry",
[string]$RepoDir = "C:\qr-relay\repo",
[string]$GitSubDir = "green-qr",
[string]$GitBranch = "main",
[int]$RefreshIntervalSec = 150,
[int]$BootTimeoutSec = 150,
[switch]$Once
)

$ErrorActionPreference = "Continue"
$pyExe        = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$baseDir      = "C:\qr-relay"
$workDir      = Join-Path $baseDir "cache\id3"
$cfgPath      = Join-Path $baseDir "crop_config.json"
$flowPath     = Join-Path $baseDir "qr_flow.json"
$decodeScript = Join-Path $baseDir "decode_qr_local.py"

$dismissRegex = "(" +
"\u95dc\u9589\u4e26\u7121\u9700\u518d\u63d0\u793a|" +
"\u95dc\u9589|\u78ba\u5b9a|\u77e5\u9053\u4e86|\u7565\u904e|" +
"Close|Dismiss|Skip|OK|Got it|\u00d7|^X$)"

$ldConsole = @(
"D:\LDPlayer\LDPlayer9\ldconsole.exe",
"C:\LDPlayer\LDPlayer9\ldconsole.exe",
"D:\LDPlayer\LDPlayer14\ldconsole.exe",
"C:\LDPlayer\LDPlayer14\ldconsole.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not $ldConsole) {
$ldConsole = Get-ChildItem -Path @("D:\LDPlayer", "C:\LDPlayer", "D:\", "C:\") -Filter "ldconsole.exe" -Recurse -Depth 3 -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty FullName -First 1
}
if (-not $ldConsole) { Write-Error "ldconsole.exe not found."; exit 1 }

$ldDir = Split-Path $ldConsole -Parent
$adbExe = @("C:\AndroidSdk\platform-tools\adb.exe", (Join-Path $ldDir "adb.exe")) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $adbExe) { Write-Error "adb.exe not found."; exit 1 }

function Ensure-InstanceRunning {
$running = ((& $ldConsole isrunning --index $InstanceIndex 2>$null | Out-String).Trim() -eq "running")
if (-not $running) {
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] ID $InstanceIndex is closed. Launching..." -ForegroundColor Yellow
    & $ldConsole launch --index $InstanceIndex 2>$null | Out-Null
}

$deadline = (Get-Date).AddSeconds($BootTimeoutSec)
while ((Get-Date) -lt $deadline) {
    $isRun = ((& $ldConsole isrunning --index $InstanceIndex 2>$null | Out-String).Trim() -eq "running")
    if ($isRun) {
        & $adbExe connect $Serial 2>$null | Out-Null
        $boot = (& $adbExe -s $Serial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
        if ($boot -eq "1") {
            return $true
        }
    }
    Start-Sleep -Milliseconds 600
}
return $false
}

function Ensure-GreenAppActive {
$pidNow = (& $adbExe -s $Serial shell "pidof $PackageName" 2>$null | Out-String).Trim()
$focus  = (& $adbExe -s $Serial shell "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim()

if (-not $pidNow -or ($focus -notmatch [regex]::Escape($PackageName))) {
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Launching $PackageName on ID $InstanceIndex..." -ForegroundColor Cyan
    & $ldConsole runapp --index $InstanceIndex --packagename $PackageName 2>$null | Out-Null
    $deadline = (Get-Date).AddSeconds(25)
    while ((Get-Date) -lt $deadline) {
        $p = (& $adbExe -s $Serial shell "pidof $PackageName" 2>$null | Out-String).Trim()
        $f = (& $adbExe -s $Serial shell "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim()
        if ($p -and ($f -match [regex]::Escape($PackageName))) {
            Start-Sleep -Milliseconds 800
            return $true
        }
        Start-Sleep -Milliseconds 400
    }
    return $false
}
return $true
}

function Dismiss-BannersAndAnnouncements {
param([int]$MaxPasses = 4)
$sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
$w = 540; $h = 960
if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }

for ($p = 1; $p -le $MaxPasses; $p++) {
    & $adbExe -s $Serial shell uiautomator dump /sdcard/id3_ui.xml 2>$null | Out-Null
    $xml = (& $adbExe -s $Serial shell cat /sdcard/id3_ui.xml 2>$null | Out-String)
    & $adbExe -s $Serial shell rm -f /sdcard/id3_ui.xml 2>$null | Out-Null

    # If QR modal keywords are already present, do not dismiss the QR modal
    if ($xml -match "\u6383\u4e00\u6383\u8cfa\u53d6\u7a4d\u5206|\u79d2\u5f8c\u81ea\u52d5\u5237\u65b0|\u7da0\u7da0\u8cde\u6703\u54e1\u7de8\u865f") {
        return
    }

    $tapped = $false
    if ($xml -match "<hierarchy") {
        try {
            [xml]$doc = $xml
            foreach ($n in $doc.SelectNodes("//node[@clickable='true']")) {
                $label = ($n.GetAttribute("text") + " " + $n.GetAttribute("content-desc")).Trim()
                if ($label -match $dismissRegex -and $n.GetAttribute("bounds") -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                    $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2)
                    $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
                    & $adbExe -s $Serial shell input tap $cx $cy 2>$null | Out-Null
                    $tapped = $true
                    Start-Sleep -Milliseconds 450
                    break
                }
            }
        } catch {}
    }

    if (-not $tapped) {
        if ($xml -match "\u5ee3\u544a|\u516c\u544a|\u63d0\u793a|Announcement|Notice|Banner|Ad") {
            $xClose = [int][math]::Round($w * 0.80)
            $yClose = [int][math]::Round($h * 0.16)
            & $adbExe -s $Serial shell input tap $xClose $yClose 2>$null | Out-Null
            Start-Sleep -Milliseconds 450
        } else {
            break
        }
    }
}
}

function Is-QrModalDisplayed {
& $adbExe -s $Serial shell uiautomator dump /sdcard/id3_check.xml 2>$null | Out-Null
$xml = (& $adbExe -s $Serial shell cat /sdcard/id3_check.xml 2>$null | Out-String)
& $adbExe -s $Serial shell rm -f /sdcard/id3_check.xml 2>$null | Out-Null
if ($xml -match "\u6383\u4e00\u6383\u8cfa\u53d6\u7a4d\u5206|\u79d2\u5f8c\u81ea\u52d5\u5237\u65b0|\u7da0\u7da0\u8cde\u6703\u54e1\u7de8\u865f") {
    return $true
}
return $false
}

function Get-FlowCoords {
$sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
$w = 540; $h = 960
if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }

$coords = @{
    CloseX   = [int][math]::Round(450 * ($w / 540.0))
    CloseY   = [int][math]::Round(312 * ($h / 960.0))
    QrIconX  = [int][math]::Round(475 * ($w / 540.0))
    QrIconY  = [int][math]::Round(269 * ($h / 960.0))
    RecycleX = [int][math]::Round(90  * ($w / 540.0))
    RecycleY = [int][math]::Round(607 * ($h / 960.0))
}

if (Test-Path $flowPath) {
    try {
        $fl = Get-Content $flowPath -Raw | ConvertFrom-Json
        if ($fl.close_qr)       { $coords.CloseX   = [int]$fl.close_qr.x;       $coords.CloseY   = [int]$fl.close_qr.y }
        if ($fl.open_qr_sheet) { $coords.QrIconX  = [int]$fl.open_qr_sheet.x;  $coords.QrIconY  = [int]$fl.open_qr_sheet.y }
        if ($fl.reopen_qr)     { $coords.RecycleX = [int]$fl.reopen_qr.x;     $coords.RecycleY = [int]$fl.reopen_qr.y }
    } catch {}
}
return $coords
}

function Open-Or-Refresh-QrPage {
param([bool]$AlreadyShown)
Dismiss-BannersAndAnnouncements -MaxPasses 4
$c = Get-FlowCoords

if ($AlreadyShown) {
    # Step 2: close QR modal -> press QR icon on home page -> press 'recycle'
    & $adbExe -s $Serial shell input tap $c.CloseX $c.CloseY 2>$null | Out-Null
    Start-Sleep -Milliseconds 400
    Dismiss-BannersAndAnnouncements -MaxPasses 2
}

& $adbExe -s $Serial shell input tap $c.QrIconX $c.QrIconY 2>$null | Out-Null
Start-Sleep -Milliseconds 500
& $adbExe -s $Serial shell input tap $c.RecycleX $c.RecycleY 2>$null | Out-Null
Start-Sleep -Milliseconds 950
Dismiss-BannersAndAnnouncements -MaxPasses 2
}

function Capture-Decode-And-Publish {
$fullPng     = Join-Path $workDir "id3_full.png"
$cropPng     = Join-Path $workDir "id3_qr.png"
$rawDecJson  = Join-Path $workDir "id3_raw_decoded.json"
$capturedAt  = Get-Date
$utcStr      = $capturedAt.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
$localStr    = $capturedAt.ToString("yyyy-MM-dd HH:mm:ss")

if (Test-Path $fullPng) { Remove-Item $fullPng -Force -ErrorAction SilentlyContinue }
& $adbExe -s $Serial shell screencap -p /sdcard/id3_qr.png 2>$null | Out-Null
& $adbExe -s $Serial pull /sdcard/id3_qr.png $fullPng 2>$null | Out-Null
& $adbExe -s $Serial shell rm -f /sdcard/id3_qr.png 2>$null | Out-Null

if (-not (Test-Path $fullPng) -or ((Get-Item $fullPng).Length -eq 0)) {
    return $null
}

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

$decodedText = ""
if ((Test-Path $decodeScript) -and (Test-Path $pyExe)) {
    if (Test-Path $rawDecJson) { Remove-Item $rawDecJson -Force -ErrorAction SilentlyContinue }
    & $pyExe $decodeScript $cropPng $rawDecJson "LDPlayer-3-$AccountName" $fullPng $utcStr 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0 -and (Test-Path $rawDecJson)) {
        try {
            $pj = Get-Content $rawDecJson -Raw | ConvertFrom-Json
            if ($pj.qr_data) { $decodedText = [string]$pj.qr_data }
            elseif ($pj.data) { $decodedText = [string]$pj.data }
            elseif ($pj.payload) { $decodedText = [string]$pj.payload }
            elseif ($pj.text) { $decodedText = [string]$pj.text }
            else { $decodedText = (Get-Content $rawDecJson -Raw).Trim() }
        } catch {}
    }
}

if (-not $decodedText) {
    return $null
}

$payloadObj = [ordered]@{
    instance_index     = $InstanceIndex
    instance_name      = "LDPlayer-3"
    account_name       = $AccountName
    decoded_qr_string  = $decodedText
    captured_at_local  = $localStr
    captured_at_utc    = $utcStr
    captured_epoch_ms  = [int64]([DateTimeOffset]$capturedAt).ToUnixTimeMilliseconds()
}

$localOutJson = Join-Path $workDir "id3_qr_latest.json"
($payloadObj | ConvertTo-Json -Depth 5) | Set-Content -Path $localOutJson -Encoding UTF8

if (Test-Path (Join-Path $RepoDir ".git")) {
    $destDir = if ($GitSubDir) { Join-Path $RepoDir $GitSubDir } else { $RepoDir }
    New-Item -ItemType Directory -Force -Path $destDir | Out-Null
    Copy-Item -Path $localOutJson -Destination (Join-Path $destDir "id3_qr_latest.json") -Force

    Push-Location $RepoDir
    try {
        git add -A 2>$null | Out-Null
        if (((git status --porcelain 2>$null | Out-String).Trim().Length -gt 0)) {
            git commit -m "Update ID 3 ($AccountName) QR payload ($localStr)" 2>$null | Out-Null
            git push origin $GitBranch 2>$null | Out-Null
        }
    } finally {
        Pop-Location
    }
} else {
    Write-Warning "Git repo not found at $RepoDir; saved locally to $localOutJson."
}

return $payloadObj
}

$firstCycle = $true
while ($true) {
# Step 1: open LDPlayer ID 3 if not opened and launch green app if not opened
$booted = Ensure-InstanceRunning
if (-not $booted) {
    Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] ID $InstanceIndex failed to boot in time."
} else {
    $appOk = Ensure-GreenAppActive
    if ($appOk) {
        Dismiss-BannersAndAnnouncements -MaxPasses 4
        $qrAlreadyShown = Is-QrModalDisplayed

        # Step 1 (if not yet shown) or Step 2 (if already displayed -> close, QR icon, recycle)
        Open-Or-Refresh-QrPage -AlreadyShown ($qrAlreadyShown -and (-not $firstCycle))

        # Step 3: capture, decode, save/push to GitHub
        $res = Capture-Decode-And-Publish
        if ($res) {
            Write-Host "[$(Get-Date -Format 'HH:mm:ss')] ID $InstanceIndex ($AccountName) QR decoded & published at $($res.captured_at_local)" -ForegroundColor Green
        } else {
            Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] ID $InstanceIndex QR capture or decode failed."
        }
    }
}

$firstCycle = $false
if ($Once) { break }

# Step 4: wait 150 seconds then repeat from Step 2
Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Waiting ${RefreshIntervalSec}s before next refresh cycle..." -ForegroundColor DarkGray
Start-Sleep -Seconds $RefreshIntervalSec
}
