$adb = "D:\LDPlayer\LDPlayer9\adb.exe"
$ld  = "D:\LDPlayer\LDPlayer9\ldconsole.exe"
$serial = "127.0.0.1:5561"
$idx = 3
$pkg = "hk.gov.epd.green"
$outPng = "C:\qr-relay\cache\acct_4.png"

$hui = [char]0x56DE
$shou = [char]0x6536
$reclaimLabel = "$hui$shou"
$welcomeLabel = "$([char]0x6B61)$([char]0x8FCE)$([char]0x56DE)$([char]0x4F86)"
$greenCardLabel = "$([char]0x7DA0)$([char]0x7DA0)$([char]0x8CDE)"
$scanHintLabel = "$([char]0x6383)$([char]0x4E00)$([char]0x6383)"
$memberNoLabel = "$([char]0x6703)$([char]0x54E1)$([char]0x7DE8)$([char]0x865F)"
$closeLabel = "$([char]0x95DC)$([char]0x9589)"
$skipLabel = "$([char]0x7565)$([char]0x904E)"
$okLabel = "$([char]0x78BA)$([char]0x5B9A)"
$gotItLabel = "$([char]0x77E5)$([char]0x9053)$([char]0x4E86)"
$understandLabel = "$([char]0x660E)$([char]0x767D)"

function Get-UiXml {
    & $adb -s $serial shell uiautomator dump /sdcard/window_dump.xml 2>$null | Out-Null
    $xmlText = & $adb -s $serial shell cat /sdcard/window_dump.xml 2>$null
    try { [xml]$xmlText } catch { $null }
}

function Tap-Point {
    param([int]$X, [int]$Y, [int]$WaitMs = 800)
    & $adb -s $serial shell input tap $X $Y 2>$null | Out-Null
    Start-Sleep -Milliseconds $WaitMs
}

function Tap-Pattern {
    param([xml]$Xml, [string]$Pattern, [int]$WaitMs = 800)
    if (-not $Xml) { return $false }
    foreach ($n in $Xml.SelectNodes("//node")) {
        $label = (($n.text + " " + $n.'content-desc')).Trim()
        if ($label -and ($label -match $Pattern) -and ($n.bounds -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]")) {
            $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2)
            $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
            Tap-Point -X $cx -Y $cy -WaitMs $WaitMs
            return $true
        }
    }
    return $false
}

function Has-Pattern {
    param([xml]$Xml, [string]$Pattern)
    if (-not $Xml) { return $false }
    foreach ($n in $Xml.SelectNodes("//node")) {
        $label = (($n.text + " " + $n.'content-desc')).Trim()
        if ($label -and ($label -match $Pattern)) { return $true }
    }
    return $false
}

# 1. Boot Android index 3 and wait until boot_completed == 1
& $ld launch --index $idx 2>$null | Out-Null
for ($i = 0; $i -lt 45; $i++) {
    Start-Sleep -Seconds 2
    & $adb connect $serial 2>$null | Out-Null
    $boot = (& $adb -s $serial shell getprop sys.boot_completed 2>$null).Trim()
    if ($boot -eq "1") { break }
}

# 2. Clear any post-boot banner/overlay and bring GREEN$ to foreground
$dismissPat = "^($closeLabel|Close|Skip|$skipLabel|x|X)$"
for ($i = 0; $i -lt 5; $i++) {
    $focus = (& $adb -s $serial shell dumpsys window windows 2>$null | Select-String "mCurrentFocus").ToString()
    if ($focus -match $pkg) { break }
    $xml = Get-UiXml
    if (-not (Tap-Pattern -Xml $xml -Pattern $dismissPat)) {
        & $adb -s $serial shell input keyevent 4 2>$null | Out-Null
        Start-Sleep -Milliseconds 600
    }
    & $ld runapp --index $idx --packagename $pkg 2>$null | Out-Null
    Start-Sleep -Seconds 2
}

# 3. Dismiss optional first-page announcement popup if present
$homePat = "$welcomeLabel|$greenCardLabel|^$reclaimLabel$"
$noticePat = "^($okLabel|OK|$gotItLabel|Got it|$understandLabel|$closeLabel|Close|$skipLabel|Skip)$"
for ($i = 0; $i -lt 4; $i++) {
    Start-Sleep -Milliseconds 900
    $xml = Get-UiXml
    if (Has-Pattern -Xml $xml -Pattern $homePat) { break }
    $closed = Tap-Pattern -Xml $xml -Pattern $noticePat
    if (-not $closed) { break }
}

# 4. Step A: Open the action sheet via QR icon (if reclaim tile isn't already visible)
$qrReadyPat = "$scanHintLabel|$memberNoLabel"
for ($i = 0; $i -lt 3; $i++) {
    $xml = Get-UiXml
    if (Has-Pattern -Xml $xml -Pattern $qrReadyPat) { break }
    if (Has-Pattern -Xml $xml -Pattern "^$reclaimLabel$") { break }
    if (-not (Tap-Pattern -Xml $xml -Pattern "QR|$([char]0x4E8C)$([char]0x7DAD)$([char]0x78BC)")) {
        Tap-Point -X 485 -Y 340 -WaitMs 900
    }
}

# 5. Step B: Tap reclaim tile on the action sheet to reveal the QR code
for ($i = 0; $i -lt 3; $i++) {
    $xml = Get-UiXml
    if (Has-Pattern -Xml $xml -Pattern $qrReadyPat) { break }
    if (-not (Tap-Pattern -Xml $xml -Pattern "^$reclaimLabel$" -WaitMs 1200)) {
        Tap-Point -X 135 -Y 565 -WaitMs 1200
    }
}

# 6. Capture clean PNG and quit index 3
& $adb -s $serial shell screencap -p /sdcard/qr.png 2>$null | Out-Null
& $adb -s $serial pull /sdcard/qr.png $outPng

# Crop to QR box only
Add-Type -AssemblyName System.Drawing
$tmpCrop = "$outPng.tmp.png"
$srcImg = [System.Drawing.Image]::FromFile($outPng)
try {
    $cropRect = New-Object System.Drawing.Rectangle(70, 382, 412, 404)
    $cropBmp = $srcImg.Clone($cropRect, $srcImg.PixelFormat)
    try {
        $cropBmp.Save($tmpCrop, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $cropBmp.Dispose()
    }
} finally {
    $srcImg.Dispose()
}
if (Test-Path $tmpCrop) { Move-Item -Path $tmpCrop -Destination $outPng -Force }
 2>$null | Out-Null
& $ld quit --index $idx 2>$null | Out-Null
Write-Host "Saved $outPng"