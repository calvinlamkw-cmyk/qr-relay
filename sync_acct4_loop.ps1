param(
    [int]$IntervalSec = 180,
    [int]$BannerX = 0,
    [int]$BannerY = 0,
    [int]$LaunchX = 419,
    [int]$LaunchY = 153,
    [int]$PopupX = 0,
    [int]$PopupY = 0,
    [int]$BackX = 431,
    [int]$BackY = 281,
    [int]$OpenX = 73,
    [int]$OpenY = 581,
    [int]$MaxPopupRetries = 4,
    [int]$SettleSec = 3
)

$ErrorActionPreference = "Continue"
$serial    = "127.0.0.1:5561"
$cfgPath   = "C:\qr-relay\crop_config.json"
$flowPath  = "C:\qr-relay\qr_flow.json"
$fullPng   = "C:\qr-relay\cache\full_screen.png"
$probePng  = "C:\qr-relay\cache\probe_screen.png"
$cachePng  = "C:\qr-relay\cache\acct_4.png"
$ghPng     = "C:\qr-relay\gh-pages\acct_4.png"
$tokenPath = "C:\qr-relay\.github_token"
$owner     = "calvinlamkw-cmyk"
$repo      = "qr-relay"
$branch    = "main"
$adb       = "D:\LDPlayer\LDPlayer9\adb.exe"
if (-not (Test-Path $adb)) { $adb = "adb" }

Add-Type -AssemblyName System.Drawing
$script:didInitialLaunch = $false

function Get-FileHashSha256([string]$Path) {
    if (-not (Test-Path $Path)) { return "" }
    return (Get-FileHash -Path $Path -Algorithm SHA256).Hash
}

function Capture-DeviceScreen([string]$OutPath) {
    & $adb -s $serial shell "screencap -p /sdcard/qr_sync.png" 2>$null | Out-Null
    & $adb -s $serial pull /sdcard/qr_sync.png $OutPath 2>$null | Out-Null
    & $adb -s $serial shell "rm -f /sdcard/qr_sync.png" 2>$null | Out-Null
    return (Test-Path $OutPath)
}

function Clear-WhileChanging([int]$x, [int]$y, [string]$label, [int]$maxTries) {
    if ($x -le 0 -or $y -le 0) { return }
    for ($i = 1; $i -le $maxTries; $i++) {
        $beforeOk = Capture-DeviceScreen $probePng
        $beforeHash = if ($beforeOk) { Get-FileHashSha256 $probePng } else { "" }

        & $adb -s $serial shell input tap $x $y 2>$null | Out-Null
        Start-Sleep -Milliseconds 900

        $afterOk = Capture-DeviceScreen $probePng
        $afterHash = if ($afterOk) { Get-FileHashSha256 $probePng } else { "" }

        if ($beforeHash -and $afterHash -and ($beforeHash -eq $afterHash)) {
            break
        }
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Cleared $label (#$i) at ($x,$y)." -ForegroundColor Yellow
    }
}

function Load-FlowFallback {
    if (-not (Test-Path $flowPath)) { return }
    try {
        $f = Get-Content $flowPath -Raw | ConvertFrom-Json
        if ($script:BannerX -le 0 -and $f.launcher_banner_dismiss) { $script:BannerX = [int]$f.launcher_banner_dismiss.x; $script:BannerY = [int]$f.launcher_banner_dismiss.y }
        if ($script:LaunchX -le 0 -and $f.launch_app)               { $script:LaunchX = [int]$f.launch_app.x;               $script:LaunchY = [int]$f.launch_app.y }
        if ($script:PopupX  -le 0 -and $f.app_popup_dismiss)       { $script:PopupX  = [int]$f.app_popup_dismiss.x;       $script:PopupY  = [int]$f.app_popup_dismiss.y }
        if ($script:BackX   -le 0 -and $f.close_qr)                { $script:BackX   = [int]$f.close_qr.x;                $script:BackY   = [int]$f.close_qr.y }
        if ($script:OpenX   -le 0 -and $f.reopen_qr)               { $script:OpenX   = [int]$f.reopen_qr.x;               $script:OpenY   = [int]$f.reopen_qr.y }
    } catch {}
}

function Prepare-AppAndFreshQr {
    Load-FlowFallback

    if (-not $script:didInitialLaunch) {
        # 1) Dismiss optional tablet/launcher banner before launching GREEN
        Clear-WhileChanging $BannerX $BannerY "launcher banner" 3

        # 2) Launch GREEN app if coordinates are set
        if ($LaunchX -gt 0 -and $LaunchY -gt 0) {
            & $adb -s $serial shell input tap $LaunchX $LaunchY 2>$null | Out-Null
            Start-Sleep -Seconds $SettleSec
        }
        $script:didInitialLaunch = $true
    }

    # 3) Dismiss 0..N post-launch announcement popups
    Clear-WhileChanging $PopupX $PopupY "announcement popup" $MaxPopupRetries

    # 4) Close and re-open QR view so a fresh QR token is generated
    if ($OpenX -gt 0 -and $OpenY -gt 0) {
        if ($BackX -gt 0 -and $BackY -gt 0) {
            & $adb -s $serial shell input tap $BackX $BackY 2>$null | Out-Null
        } else {
            & $adb -s $serial shell input keyevent 4 2>$null | Out-Null
        }
        Start-Sleep -Seconds 1
        Clear-WhileChanging $PopupX $PopupY "announcement popup" $MaxPopupRetries

        & $adb -s $serial shell input tap $OpenX $OpenY 2>$null | Out-Null
        Start-Sleep -Seconds $SettleSec
        Clear-WhileChanging $PopupX $PopupY "announcement popup" $MaxPopupRetries
    }
}

function Sync-Once {
    if (-not (Test-Path $cfgPath)) { Write-Warning "Missing $cfgPath"; return }
    if (-not (Test-Path $tokenPath)) { Write-Warning "Missing $tokenPath"; return }

    $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
    & $adb connect $serial 2>$null | Out-Null
    Prepare-AppAndFreshQr

    if (-not (Capture-DeviceScreen $fullPng)) {
        Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Capture failed (check LDPlayer index 3 on $serial)."
        return
    }

    $tmpCrop = "$cachePng.tmp.png"
    $srcImg = [System.Drawing.Image]::FromFile($fullPng)
    try {
        $rect = New-Object System.Drawing.Rectangle([int]$cfg.x, [int]$cfg.y, [int]$cfg.width, [int]$cfg.height)
        $cropBmp = $srcImg.Clone($rect, $srcImg.PixelFormat)
        try {
            $cropBmp.Save($tmpCrop, [System.Drawing.Imaging.ImageFormat]::Png)
        } finally {
            $cropBmp.Dispose()
        }
    } finally {
        $srcImg.Dispose()
    }
    Move-Item -Path $tmpCrop -Destination $cachePng -Force
    Copy-Item -Path $cachePng -Destination $ghPng -Force

    $newB64 = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($ghPng))
    $token = (Get-Content $tokenPath -Raw).Trim()
    $headers = @{
        Authorization        = "Bearer $token"
        Accept               = "application/vnd.github+json"
        "X-GitHub-Api-Version" = "2022-11-28"
        "User-Agent"         = "qr-relay-sync"
    }
    $uri = "https://api.github.com/repos/$owner/$repo/contents/acct_4.png"

    $existingSha = $null
    $existingB64 = $null
    try {
        $remote = Invoke-RestMethod -Uri "$uri`?ref=$branch" -Headers $headers -Method Get -ErrorAction Stop
        $existingSha = $remote.sha
        $existingB64 = ($remote.content -replace "\s+", "")
    } catch {}

    if ($existingB64 -and ($existingB64 -eq $newB64)) {
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] QR unchanged; skipped GitHub push." -ForegroundColor DarkGray
        return
    }

    $body = @{
        message = "Sync fresh acct_4 QR at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
        content = $newB64
        branch  = $branch
    }
    if ($existingSha) { $body.sha = $existingSha }

    Invoke-RestMethod -Uri $uri -Headers $headers -Method Put -Body ($body | ConvertTo-Json -Depth 4) -ContentType "application/json" | Out-Null
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Pushed fresh acct_4.png to GitHub." -ForegroundColor Green
}

Write-Host "Starting Account 4 3-stage sync loop every $IntervalSec sec (Ctrl+C to stop)..." -ForegroundColor Cyan
while ($true) {
    try { Sync-Once } catch { Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Loop error: $($_.Exception.Message)" }
    Start-Sleep -Seconds $IntervalSec
}