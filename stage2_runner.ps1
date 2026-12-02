$ErrorActionPreference = "Continue"
$adb = "C:\AndroidSdk\platform-tools\adb.exe"
$ld  = "D:\LDPlayer\LDPlayer9\ldconsole.exe"
if (!(Test-Path $adb)) { $adb = "D:\LDPlayer\LDPlayer9\adb.exe" }
if (!(Test-Path $ld))  { $ld  = "C:\LDPlayer\LDPlayer9\ldconsole.exe" }
$ser = "127.0.0.1:5561"
$pkg = "hk.gov.epd.green"

function Get-Focus {
    (& $adb -s $ser shell "dumpsys window windows 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp'" 2>&1 | Out-String).Trim()
}

function Get-ScreenSize {
    $sz = ((& $adb -s $ser shell "wm size" 2>$null | Out-String).Trim())
    if ($sz -match "(\d+)x(\d+)") {
        return @{ W = [int]$matches[1]; H = [int]$matches[2] }
    }
    return @{ W = 540; H = 960 }
}

function Clear-SystemUiAnrIfPresent {
    $f = Get-Focus
    if ($f -match "Application Not Responding:\s*com\.android\.systemui") {
        & $adb -s $ser shell "input keyevent 4" 2>$null | Out-Null
        Start-Sleep -Milliseconds 700
        if ((Get-Focus) -match "Application Not Responding:\s*com\.android\.systemui") {
            $sz = Get-ScreenSize
            & $adb -s $ser shell "input tap $([int]($sz.W * 0.35)) $([int]($sz.H * 0.62))" 2>$null | Out-Null
            Start-Sleep -Seconds 2
        }
        if ((Get-Focus) -match "Application Not Responding:\s*com\.android\.systemui") {
            & $ld runapp --index 3 --packagename $pkg 2>$null | Out-Null
            Start-Sleep -Seconds 2
        }
        return $true
    }
    return $false
}

function Try-DumpXml {
    $raw = (& $adb -s $ser shell "rm -f /sdcard/s2_tmp.xml && uiautomator dump /sdcard/s2_tmp.xml >/dev/null 2>&1 && cat /sdcard/s2_tmp.xml" 2>$null | Out-String)
    if ($raw -match "<hierarchy") {
        return @{ ok = $true; xml = $raw }
    }
    return @{ ok = $false; xml = "" }
}

function Dismiss-AnnouncementIfPresent {
    $sz = Get-ScreenSize
    $dump = Try-DumpXml
    $hasAnnText = ($dump.ok -and ($dump.xml -match "(\u56de\u6536\u74b0\u4fdd\u7ad9|\u4f11\u9928\u65e5|\u95dc\u9589\u4e26\u7121\u9700\u518d\u63d0\u793a|\u516c\u544a)"))

    # If announcement text is detected OR XML dump failed while green app is focused, try dismissing card close (X)
    if ($hasAnnText -or (-not $dump.ok)) {
        # Tap top-right 'X' button on the announcement modal card
        $closeX = [int][math]::Round($sz.W * 0.90)
        $closeY = [int][math]::Round($sz.H * 0.145)
        & $adb -s $ser shell "input tap $closeX $closeY" 2>$null | Out-Null
        Start-Sleep -Milliseconds 700
    }

    $after = Try-DumpXml
    if (-not $after.ok) {
        return @{ verified = $false; gone = $false; detail = "XML dump unavailable after dismiss attempt" }
    }
    $stillPresent = ($after.xml -match "(\u56de\u6536\u74b0\u4fdd\u7ad9|\u4f11\u9928\u65e5|\u95dc\u9589\u4e26\u7121\u9700\u518d\u63d0\u793a)")
    return @{
        verified = $true
        gone     = (-not $stillPresent)
        detail   = if ($stillPresent) { "Announcement text still present in XML" } else { "Announcement text not present in verified XML" }
    }
}

& $adb connect $ser 2>$null | Out-Null
$anrSeen = Clear-SystemUiAnrIfPresent
Start-Sleep -Milliseconds 600
$annRes = Dismiss-AnnouncementIfPresent

$focusAfter = Get-Focus
$stillAnr = ($focusAfter -match "Application Not Responding")
$stillGreenFocused = ($focusAfter -match [regex]::Escape($pkg))
$annGone = ($annRes.verified -and $annRes.gone)

[pscustomobject]@{
    anr_seen            = $anrSeen
    anr_cleared         = (-not $stillAnr)
    green_still_focused = $stillGreenFocused
    announcement_gone   = $annGone
    announcement_detail = $annRes.detail
    stage2_passed       = ((-not $stillAnr) -and $stillGreenFocused -and $annGone)
    focus_now           = $focusAfter
} | Format-List