$ErrorActionPreference = "Continue"
Add-Type -AssemblyName System.Drawing

$adb = "C:\AndroidSdk\platform-tools\adb.exe"
if (!(Test-Path $adb)) { $adb = "D:\LDPlayer\LDPlayer9\adb.exe" }
$ser = "127.0.0.1:5561"
$pkg = "hk.gov.epd.green"
$outQrPng  = "C:\qr-relay\latest_qr.png"
$rawCap    = "C:\qr-relay\s4_full.png"
$relayJson = "C:\qr-relay\qr_relay_state.json"

function Get-Focus {
    (& $adb -s $ser shell "dumpsys window windows 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp'" 2>&1 | Out-String).Trim()
}

function Capture-Png {
    param([string]$RemoteName, [string]$LocalPath)
    & $adb -s $ser shell "screencap -p /sdcard/$RemoteName" 2>$null | Out-Null
    & $adb -s $ser pull "/sdcard/$RemoteName" $LocalPath 2>$null | Out-Null
    return (Test-Path $LocalPath)
}

function Get-ScreenMetrics {
    param([string]$LocalPath)
    if (!(Test-Path $LocalPath)) {
        return @{ ok = $false; sig = ""; qr_visual = $false; card_bright_ratio = 0.0; modal_likely_open = $false; width = 0; height = 0 }
    }
    $bmp = [System.Drawing.Bitmap]::new($LocalPath)
    try {
        $w = $bmp.Width; $h = $bmp.Height
        $sb = New-Object System.Text.StringBuilder
        for ($y = 30; $y -lt ($h - 20); $y += 40) {
            for ($x = 20; $x -lt ($w - 10); $x += 40) {
                $c = $bmp.GetPixel($x, $y)
                $r = [int][Math]::Round($c.R / 24.0)
                $g = [int][Math]::Round($c.G / 24.0)
                $b = [int][Math]::Round($c.B / 24.0)
                [void]$sb.Append("$r$g$b|")
            }
        }

        $qx1 = [Math]::Max(0, [int]($w * 0.40))
        $qx2 = [Math]::Min($w - 1, [int]($w * 0.88))
        $qy1 = [Math]::Max(0, [int]($h * 0.38))
        $qy2 = [Math]::Min($h - 1, [int]($h * 0.72))
        $dark = 0; $light = 0; $total = 0
        for ($y = $qy1; $y -le $qy2; $y += 4) {
            for ($x = $qx1; $x -le $qx2; $x += 4) {
                $c = $bmp.GetPixel($x, $y)
                $lum = 0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B
                $total++
                if ($lum -lt 90) { $dark++ }
                elseif ($lum -gt 210) { $light++ }
            }
        }
        $qrVisual = ($total -gt 0 -and ($dark / $total) -gt 0.12 -and ($light / $total) -gt 0.15)

        $mx1 = [Math]::Max(0, [int]($w * 0.68))
        $mx2 = [Math]::Min($w - 1, [int]($w * 0.96))
        $my1 = [Math]::Max(0, [int]($h * 0.25))
        $my2 = [Math]::Min($h - 1, [int]($h * 0.78))
        $bright = 0; $mTotal = 0
        for ($y = $my1; $y -le $my2; $y += 8) {
            for ($x = $mx1; $x -le $mx2; $x += 8) {
                $c = $bmp.GetPixel($x, $y)
                $mTotal++
                if ($c.R -gt 235 -and $c.G -gt 235 -and $c.B -gt 235) { $bright++ }
            }
        }
        $brightRatio = if ($mTotal -gt 0) { [Math]::Round($bright / $mTotal, 3) } else { 0.0 }

        return @{
            ok                = $true
            sig               = $sb.ToString()
            qr_visual         = $qrVisual
            card_bright_ratio = $brightRatio
            modal_likely_open = ($qrVisual -or ($brightRatio -gt 0.55))
            width             = $w
            height            = $h
        }
    } finally {
        $bmp.Dispose()
    }
}

function Sample-Now {
    param([string]$Tag)
    if (Capture-Png -RemoteName "s4_${Tag}.png" -LocalPath $rawCap) {
        return (Get-ScreenMetrics -LocalPath $rawCap)
    }
    return @{ ok = $false; sig = ""; qr_visual = $false; card_bright_ratio = 0.0; modal_likely_open = $false; width = 0; height = 0 }
}

& $adb connect $ser 2>$null | Out-Null
$s0 = Sample-Now -Tag "s0"

# Step 1: Close tap near modal X
$closeX = 496; $closeY = 260
Write-Host "Step 1/3: Tapping ($closeX, $closeY)..."
& $adb -s $ser shell "input tap $closeX $closeY" 2>$null | Out-Null
Start-Sleep -Milliseconds 1500
$s1 = Sample-Now -Tag "s1"
$chg1 = ($s0.ok -and $s1.ok -and ($s1.sig -ne $s0.sig))
$closedAfterStep1 = ($s1.ok -and (-not $s1.modal_likely_open))

# Step 2: QR icon tap
$iconX = 462; $iconY = 296
Write-Host "Step 2/3: Tapping ($iconX, $iconY)..."
& $adb -s $ser shell "input tap $iconX $iconY" 2>$null | Out-Null
Start-Sleep -Milliseconds 1500
$s2 = Sample-Now -Tag "s2"
$chg2 = ($s1.ok -and $s2.ok -and ($s2.sig -ne $s1.sig))

# Step 3: Recycle tap
$recX = 90; $recY = 608
Write-Host "Step 3/3: Tapping ($recX, $recY)..."
& $adb -s $ser shell "input tap $recX $recY" 2>$null | Out-Null
Start-Sleep -Milliseconds 2000
$s3 = Sample-Now -Tag "s3"
$chg3 = ($s2.ok -and $s3.ok -and ($s3.sig -ne $s2.sig))

$anyChange = ($chg1 -or $chg2 -or $chg3)

$savedFullOk = $false
$fullDims = ""
$capturedAt = Get-Date -Format "yyyy-MM-ddTHH:mm:ssK"
if ($s3.ok -and (Capture-Png -RemoteName "s4_latest.png" -LocalPath $outQrPng)) {
    $capturedAt = Get-Date -Format "yyyy-MM-ddTHH:mm:ssK"
    $savedFullOk = (Test-Path $outQrPng)
    if ($savedFullOk) {
        $bmp = [System.Drawing.Bitmap]::new($outQrPng)
        try { $fullDims = "$($bmp.Width)x$($bmp.Height)" } finally { $bmp.Dispose() }
    }
}

$focusNow = Get-Focus
$greenFocused = ($focusNow -match [regex]::Escape($pkg))
$honestPassed = ($anyChange -and $s3.modal_likely_open -and $savedFullOk -and $greenFocused)

[ordered]@{
    stage               = 4
    instance_id         = 3
    serial              = $ser
    package_name        = $pkg
    cropped             = $false
    chg_step1           = $chg1
    chg_step2           = $chg2
    chg_step3           = $chg3
    any_screen_change   = $anyChange
    closed_after_step1  = $closedAfterStep1
    qr_visible_after    = $s3.modal_likely_open
    qr_full_saved       = $savedFullOk
    image_dimensions    = $fullDims
    green_still_focused = $greenFocused
    stage4_passed       = $honestPassed
    qr_image_path       = $outQrPng
    captured_at         = $capturedAt
} | ConvertTo-Json -Depth 5 | Set-Content -Path $relayJson -Encoding UTF8

[pscustomobject]@{
    cropped             = $false
    image_dimensions    = $fullDims
    qr_full_saved       = $savedFullOk
    stage4_passed       = $honestPassed
    captured_at         = $capturedAt
} | Format-List