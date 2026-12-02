$ErrorActionPreference = "Continue"
$adb = "C:\AndroidSdk\platform-tools\adb.exe"
$ld  = "D:\LDPlayer\LDPlayer9\ldconsole.exe"
if (!(Test-Path $adb)) { $adb = "D:\LDPlayer\LDPlayer9\adb.exe" }
if (!(Test-Path $ld))  { $ld  = "C:\LDPlayer\LDPlayer9\ldconsole.exe" }
$ser = "127.0.0.1:5561"
$pkg = "hk.gov.epd.green"

function Get-FocusInfo {
    (& $adb -s $ser shell "dumpsys window windows 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp'" 2>&1 | Out-String).Trim()
}

function Get-VerifiedXml {
    $raw = (& $adb -s $ser shell "uiautomator dump /sdcard/s2_exact.xml >/dev/null 2>&1 && cat /sdcard/s2_exact.xml" 2>$null | Out-String)
    $idx = $raw.IndexOf("<hierarchy")
    if ($idx -lt 0) { return @{ ok = $false; xml = $null; nodes = @() } }
    $cleanXml = $raw.Substring($idx)
    $endIdx = $cleanXml.LastIndexOf("</hierarchy>")
    if ($endIdx -ge 0) { $cleanXml = $cleanXml.Substring(0, $endIdx + 12) }
    try {
        [xml]$doc = $cleanXml
        $list = New-Object System.Collections.Generic.List[object]
        foreach ($n in $doc.SelectNodes("//node")) {
            $b = [string]$n.bounds
            $cx = $null; $cy = $null
            if ($b -match "^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$") {
                $cx = [int](([int]$matches[1] + [int]$matches[3]) / 2)
                $cy = [int](([int]$matches[2] + [int]$matches[4]) / 2)
            }
            $list.Add([pscustomobject]@{
                text      = [string]$n.text
                desc      = [string]$n.'content-desc'
                cls       = [string]$n.class
                clickable = ([string]$n.clickable -eq "true")
                bounds    = $b
                cx        = $cx
                cy        = $cy
            })
        }
        return @{ ok = $true; xml = $cleanXml; nodes = $list }
    } catch {
        return @{ ok = $false; xml = $null; nodes = @() }
    }
}

function Test-AnnouncementPresent {
    param($Dump)
    if (-not $Dump.ok) { return $null } # null = unverified flag
    foreach ($n in $Dump.nodes) {
        $blob = "$($n.text) $($n.desc)"
        if ($blob -match "(\u56de\u6536\u74b0\u4fdd\u7ad9|\u4f11\u9928\u65e5|\u95dc\u9589\u4e26\u7121\u9700\u518d\u63d0\u793a)") {
            return $true
        }
    }
    return $false
}

function Find-CloseTarget {
    param($Dump)
    # Prefer explicit close / dismiss text or desc with valid center
    foreach ($n in $Dump.nodes) {
        if ($null -eq $n.cx -or $null -eq $n.cy) { continue }
        $blob = "$($n.text) $($n.desc)"
        if ($blob -match "^(\u00d7|x|X|\u95dc\u9589)$" -or $blob -match "\u95dc\u9589") {
            return $n
        }
    }
    # Fallback: top-right clickable/small node near upper announcement header (y < 320, x > 350)
    $candidates = $Dump.nodes | Where-Object {
        $null -ne $_.cx -and $null -ne $_.cy -and $_.cy -gt 50 -and $_.cy -lt 320 -and $_.cx -gt 350
    } | Sort-Object cy, @{Expression = "cx"; Descending = $true}
    return ($candidates | Select-Object -First 1)
}

& $adb connect $ser 2>$null | Out-Null

# Clear SystemUI ANR if present
$focusNow = Get-FocusInfo
if ($focusNow -match "Application Not Responding:\s*com\.android\.systemui") {
    & $adb -s $ser shell "input keyevent 4" 2>$null | Out-Null
    Start-Sleep -Milliseconds 800
    $focusNow = Get-FocusInfo
}

$dump = Get-VerifiedXml
Write-Host "XML verified: $($dump.ok) | Total nodes: $($dump.nodes.Count)"
$dump.nodes | Where-Object { $_.text -or $_.desc } | Select-Object -First 15 text, desc, bounds, cx, cy | Format-Table -AutoSize

$annPresent = Test-AnnouncementPresent -Dump $dump
$maxTries = 4
$try = 0

while (($annPresent -eq $true) -and ($try -lt $maxTries)) {
    $try++
    $target = Find-CloseTarget -Dump $dump
    if ($null -eq $target) {
        Write-Host "Try ${try}: No close target node found in XML."
        break
    }
    Write-Host "Try ${try}: Announcement flag is TRUE -> tapping [$($target.text)|$($target.desc)] at ($($target.cx), $($target.cy)) bounds=$($target.bounds)"
    & $adb -s $ser shell "input tap $($target.cx) $($target.cy)" 2>$null | Out-Null
    Start-Sleep -Milliseconds 900
    $dump = Get-VerifiedXml
    $annPresent = Test-AnnouncementPresent -Dump $dump
    Write-Host "Try ${try} post-tap flag -> announcement_present: $annPresent (xml_ok=$($dump.ok))"
}

$finalFocus = Get-FocusInfo
$anrClear = ($finalFocus -notmatch "Application Not Responding")
$greenFocused = ($finalFocus -match [regex]::Escape($pkg))
$annGone = ($dump.ok -and ($annPresent -eq $false))

[pscustomobject]@{
    xml_verified        = $dump.ok
    anr_cleared         = $anrClear
    green_still_focused = $greenFocused
    announcement_gone   = $annGone
    attempts_used       = $try
    stage2_passed       = ($dump.ok -and $anrClear -and $greenFocused -and $annGone)
    focus_now           = $finalFocus
} | Format-List