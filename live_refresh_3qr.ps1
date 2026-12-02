param(
[string]$PackageName = "hk.gov.epd.green",
[string]$RepoDir = "C:\qr-relay\repo",
[string]$GitSubDir = "green-qr",
[string]$GitBranch = "main",
[int]$IntervalSec = 45,
[switch]$Once
)

$ErrorActionPreference = "Continue"
$pyExe        = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$baseDir      = "C:\qr-relay"
$liveDir      = Join-Path $baseDir "cache\live"
$cfgPath      = Join-Path $baseDir "crop_config.json"
$flowPath     = Join-Path $baseDir "qr_flow.json"
$decodeScript = Join-Path $baseDir "decode_qr_local.py"
$healthLog    = Join-Path $baseDir "cache\live_health.jsonl"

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

function Get-RunningInstances {
$list = @()
foreach ($line in (& $ldConsole list2 2>$null)) {
    $p = $line -split ","
    if ($p.Count -ge 5 -and ($p[0] -match "^\d+$") -and ($p[4] -eq "1")) {
        $idx = [int]$p[0]
        $list += [PSCustomObject]@{
            Index  = $idx
            Name   = $p[1]
            Serial = "127.0.0.1:$(5555 + ($idx * 2))"
        }
    }
}
return @($list | Select-Object -First 3)
}

function Check-InstanceHealth {
param([int]$Index, [string]$Serial)
$run = ((& $ldConsole isrunning --index $Index 2>$null | Out-String).Trim() -eq "running")
if (-not $run) { return @{ Healthy = $false; Reason = "not_running" } }

& $adbExe connect $Serial 2>$null | Out-Null
$pong = ((& $adbExe -s $Serial shell echo ok 2>$null | Out-String).Trim() -eq "ok")
if (-not $pong) { return @{ Healthy = $false; Reason = "adb_unreachable" } }

$appPid = (& $adbExe -s $Serial shell "pidof $PackageName" 2>$null | Out-String).Trim()
if (-not $appPid) { return @{ Healthy = $false; Reason = "app_not_running" } }

return @{ Healthy = $true; Reason = "ok"; Pid = $appPid }
}

function Refresh-SingleQr {
param([int]$Slot, [int]$Index, [string]$Name, [string]$Serial)

$sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
$w = 540; $h = 960
if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }

# Default coordinates on 540x960; override via C:\qr-relay\qr_flow.json if needed
$closeX = [int][math]::Round(450 * ($w / 540.0))
$closeY = [int][math]::Round(312 * ($h / 960.0))
$qrIconX = [int][math]::Round(475 * ($w / 540.0))
$qrIconY = [int][math]::Round(269 * ($h / 960.0))
$recycleX = [int][math]::Round(90  * ($w / 540.0))
$recycleY = [int][math]::Round(607 * ($h / 960.0))

if (Test-Path $flowPath) {
    try {
        $fl = Get-Content $flowPath -Raw | ConvertFrom-Json
        if ($fl.close_qr)       { $closeX   = [int]$fl.close_qr.x;       $closeY   = [int]$fl.close_qr.y }
        if ($fl.open_qr_sheet) { $qrIconX  = [int]$fl.open_qr_sheet.x;  $qrIconY  = [int]$fl.open_qr_sheet.y }
        if ($fl.reopen_qr)     { $recycleX = [int]$fl.reopen_qr.x;     $recycleY = [int]$fl.reopen_qr.y }
    } catch {}
}

# 1) Close current QR sheet if open, then re-open QR icon -> 'recycle'
& $adbExe -s $Serial shell input tap $closeX $closeY 2>$null | Out-Null
Start-Sleep -Milliseconds 350
& $adbExe -s $Serial shell input tap $qrIconX $qrIconY 2>$null | Out-Null
Start-Sleep -Milliseconds 450
& $adbExe -s $Serial shell input tap $recycleX $recycleY 2>$null | Out-Null
Start-Sleep -Milliseconds 900

$fullPng     = Join-Path $liveDir "slot${Slot}_idx${Index}_full.png"
$cropPng     = Join-Path $liveDir "slot${Slot}_idx${Index}_qr.png"
$payloadJson = Join-Path $liveDir "slot${Slot}_idx${Index}_payload.json"
$utc         = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

if (Test-Path $fullPng) { Remove-Item $fullPng -Force -ErrorAction SilentlyContinue }
& $adbExe -s $Serial shell screencap -p /sdcard/live_qr.png 2>$null | Out-Null
& $adbExe -s $Serial pull /sdcard/live_qr.png $fullPng 2>$null | Out-Null
& $adbExe -s $Serial shell rm -f /sdcard/live_qr.png 2>$null | Out-Null

$decodedOk = $false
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
        if ($LASTEXITCODE -eq 0 -and (Test-Path $payloadJson)) { $decodedOk = $true }
    }
}

return @{ Ok = $decodedOk; PayloadPath = $payloadJson; Utc = $utc }
}

function Build-ThreeQrHtml {
param([array]$Cards, [string]$OutHtml)
$cardsJson = ($Cards | ConvertTo-Json -Depth 5)
$html = @"
<!DOCTYPE html>
<html lang="zh-HK">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<meta http-equiv="refresh" content="15" />
<title>GREEN$ 3-Instance Live QR</title>
<script src="https://cdn.jsdelivr.net/npm/qrcodejs@1.0.0/qrcode.min.js"></script>
<style>
body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; background: #111827; color: #f9fafb; margin: 0; padding: 16px; }
h1 { font-size: 1.1rem; margin: 0 0 12px; }
.grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 14px; }
.card { background: #1f2937; border-radius: 12px; padding: 14px; text-align: center; }
.qr-box { background: #ffffff; padding: 12px; border-radius: 10px; display: inline-block; margin: 8px 0; }
.meta { font-size: 0.85rem; color: #d1d5db; line-height: 1.45; word-break: break-all; }
.ok { color: #34d399; font-weight: 600; }
.warn { color: #fbbf24; font-weight: 600; }
</style>
</head>
<body>
<h1>GREEN$ Live QR Codes (3 Instances)</h1>
<div id="grid" class="grid"></div>
<script>
const cards = $cardsJson;
const grid = document.getElementById("grid");
cards.forEach((c, i) => {
  const div = document.createElement("div");
  div.className = "card";
  const statusCls = c.ok ? "ok" : "warn";
  div.innerHTML = `
    <div><strong>Slot ${i + 1}: ${c.name}</strong> (idx ${c.index}) — <span class="${statusCls}">${c.status}</span></div>
    <div class="qr-box"><div id="qr_${i}"></div></div>
    <div class="meta">Updated: ${c.updated_utc || "-"}<br/>Payload: ${c.payload_text ? c.payload_text : "No payload"}</div>
  `;
  grid.appendChild(div);
  if (c.payload_text && typeof QRCode !== "undefined") {
    new QRCode(document.getElementById("qr_" + i), { text: c.payload_text, width: 196, height: 196 });
  }
});
</script>
</body>
</html>
"@
[System.IO.File]::WriteAllText($OutHtml, $html, [System.Text.UTF8Encoding]::new($false))
}

function Sync-ToGitHub {
param([array]$Cards, [string]$LocalHtml)
if (-not (Test-Path (Join-Path $RepoDir ".git"))) {
    Write-Warning "Git repo not found at $RepoDir; skipping git push."
    return
}
$destDir = if ($GitSubDir) { Join-Path $RepoDir $GitSubDir } else { $RepoDir }
New-Item -ItemType Directory -Force -Path $destDir | Out-Null

foreach ($c in $Cards) {
    if ($c.payload_file -and (Test-Path $c.payload_file)) {
        Copy-Item -Path $c.payload_file -Destination (Join-Path $destDir "slot$($c.slot)_payload.json") -Force
    }
}
$summaryFile = Join-Path $destDir "slots_latest.json"
($Cards | ConvertTo-Json -Depth 5) | Set-Content -Path $summaryFile -Encoding UTF8
if (Test-Path $LocalHtml) {
    Copy-Item -Path $LocalHtml -Destination (Join-Path $destDir "index.html") -Force
}

Push-Location $RepoDir
try {
    git add -A 2>$null | Out-Null
    $hasChanges = ((git status --porcelain 2>$null | Out-String).Trim().Length -gt 0)
    if ($hasChanges) {
        $msg = "Update 3 GREEN$ QR payloads ($(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))"
        git commit -m $msg 2>$null | Out-Null
        git push origin $GitBranch 2>$null | Out-Null
    }
} finally {
    Pop-Location
}
}

while ($true) {
$running = Get-RunningInstances
$cards = @()
$slotNum = 0

foreach ($inst in $running) {
    $slotNum++
    $hCheck = Check-InstanceHealth -Index $inst.Index -Serial $inst.Serial
    $ok = $false
    $status = $hCheck.Reason
    $payloadText = ""
    $payloadFile = Join-Path $liveDir "slot${slotNum}_idx$($inst.Index)_payload.json"
    $utc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")

    if ($hCheck.Healthy) {
        $res = Refresh-SingleQr -Slot $slotNum -Index $inst.Index -Name $inst.Name -Serial $inst.Serial
        $ok = $res.Ok
        $utc = $res.Utc
        $status = if ($ok) { "ok" } else { "decode_failed" }
        if ($ok -and (Test-Path $payloadFile)) {
            try {
                $pj = Get-Content $payloadFile -Raw | ConvertFrom-Json
                if ($pj.qr_data) { $payloadText = [string]$pj.qr_data }
                elseif ($pj.data) { $payloadText = [string]$pj.data }
                elseif ($pj.payload) { $payloadText = [string]$pj.payload }
                else { $payloadText = (Get-Content $payloadFile -Raw).Trim() }
            } catch {}
        }
    }

    $cards += [PSCustomObject]@{
        slot         = $slotNum
        index        = $inst.Index
        name         = $inst.Name
        serial       = $inst.Serial
        ok           = $ok
        status       = $status
        updated_utc  = $utc
        payload_file = if (Test-Path $payloadFile) { $payloadFile } else { "" }
        payload_text = $payloadText
    }

    $logRow = [ordered]@{
        ts_utc      = $utc
        slot        = $slotNum
        index       = $inst.Index
        name        = $inst.Name
        healthy     = $hCheck.Healthy
        status      = $status
    }
    ($logRow | ConvertTo-Json -Compress) | Add-Content -Path $healthLog -Encoding UTF8
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Slot $slotNum [$($inst.Index)] $($inst.Name) -> $status" -ForegroundColor Cyan
}

$htmlPath = Join-Path $liveDir "index.html"
Build-ThreeQrHtml -Cards $cards -OutHtml $htmlPath
Sync-ToGitHub -Cards $cards -LocalHtml $htmlPath

if ($Once) { break }
Start-Sleep -Seconds $IntervalSec
}
