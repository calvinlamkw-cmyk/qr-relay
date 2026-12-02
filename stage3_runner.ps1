$ErrorActionPreference = "Continue"
Add-Type -AssemblyName System.Drawing

$adb = "C:\AndroidSdk\platform-tools\adb.exe"
if (!(Test-Path $adb)) { $adb = "D:\LDPlayer\LDPlayer9\adb.exe" }
$ser = "127.0.0.1:5561"
$pkg = "hk.gov.epd.green"
$outJson = "C:\qr-relay\qr_flow.json"
$capLocal = "C:\qr-relay\s3_verified_qr.png"

& $adb connect $ser 2>$null | Out-Null
$focusNow = ((& $adb -s $ser shell "dumpsys window windows 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp'" 2>&1 | Out-String).Trim())
$greenFocused = ($focusNow -match [regex]::Escape($pkg))

& $adb -s $ser shell "screencap -p /sdcard/s3_verified_qr.png" 2>$null | Out-Null
& $adb -s $ser pull /sdcard/s3_verified_qr.png $capLocal 2>$null | Out-Null

$qrVisualOk = $false
$w = 540; $h = 960
if (Test-Path $capLocal) {
    $bmp = [System.Drawing.Bitmap]::new($capLocal)
    try {
        $w = $bmp.Width; $h = $bmp.Height
        # Check QR matrix area in the modal on 540x960 (roughly x=220..425, y=365..630 when banner is gone)
        $qx1 = [Math]::Max(0, [int]($w * 0.41))
        $qx2 = [Math]::Min($w - 1, [int]($w * 0.79))
        $qy1 = [Math]::Max(0, [int]($h * 0.38))
        $qy2 = [Math]::Min($h - 1, [int]($h * 0.66))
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
        $qrVisualOk = ($total -gt 0 -and ($dark / $total) -gt 0.12 -and ($light / $total) -gt 0.15)
    } finally {
        $bmp.Dispose()
    }
}

$passed = ($greenFocused -and $qrVisualOk)

[ordered]@{
    stage               = 3
    instance_id         = 3
    serial              = $ser
    package_name        = $pkg
    resolution          = "${w}x${h}"
    qr_screen_open      = $qrVisualOk
    green_still_focused = $greenFocused
    stage3_passed       = $passed
    screenshot_path     = $capLocal
    verified_at         = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK")
} | ConvertTo-Json -Depth 4 | Set-Content -Path $outJson -Encoding UTF8

[pscustomobject]@{
    qr_screen_open      = $qrVisualOk
    green_still_focused = $greenFocused
    stage3_passed       = $passed
    saved_to            = $outJson
} | Format-List