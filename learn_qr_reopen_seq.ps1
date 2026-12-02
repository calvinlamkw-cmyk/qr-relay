$ErrorActionPreference = "Continue"
$adb = "C:\AndroidSdk\platform-tools\adb.exe"
if (!(Test-Path $adb)) { $adb = "D:\LDPlayer\LDPlayer9\adb.exe" }
$ser = "127.0.0.1:5561"
$learnedPath = "C:\qr-relay\learned_coords.json"

& $adb connect $ser 2>$null | Out-Null

$wmSize = ((& $adb -s $ser shell "wm size" 2>$null | Out-String).Trim())
$screenW = 540; $screenH = 960
if ($wmSize -match "(\d+)x(\d+)") {
    $screenW = [int]$matches[1]
    $screenH = [int]$matches[2]
}

$evInfo = (& $adb -s $ser shell "getevent -p 2>/dev/null" 2>$null | Out-String)
$maxX = $screenW; $maxY = $screenH
if ($evInfo -match "ABS_MT_POSITION_X\s*:.*?max\s+(\d+)") {
    $v = [int]$matches[1]
    if ($v -gt 0) { $maxX = $v }
}
if ($evInfo -match "ABS_MT_POSITION_Y\s*:.*?max\s+(\d+)") {
    $v = [int]$matches[1]
    if ($v -gt 0) { $maxY = $v }
}

Write-Host "Screen: ${screenW}x${screenH} | Touch Max: ${maxX}x${maxY}"
Write-Host ">>> Starting from the OPEN QR page, tap through closing it and reopening the NEW QR page."
Write-Host ">>> Auto-completes 3.0s after your last tap (hard cap 35s)..."

$job = Start-Job -ScriptBlock {
    param($adbPath, $serial)
    & $adbPath -s $serial shell "getevent -l" 2>&1
} -ArgumentList $adb, $ser

$taps = New-Object System.Collections.Generic.List[object]
$curX = $null; $curY = $null
$lastTapTime = $null
$lastSavedX = $null; $lastSavedY = $null
$deadline = (Get-Date).AddSeconds(35)

while ((Get-Date) -lt $deadline) {
    $chunk = Receive-Job -Job $job -Keep:$false 2>$null
    if ($chunk) {
        foreach ($line in @($chunk)) {
            $s = [string]$line
            if ([string]::IsNullOrWhiteSpace($s)) { continue }
            if ($s -match "ABS_MT_POSITION_X\s+([0-9a-fA-F]+)") {
                $curX = [Convert]::ToInt32($matches[1], 16)
            } elseif ($s -match "ABS_MT_POSITION_Y\s+([0-9a-fA-F]+)") {
                $curY = [Convert]::ToInt32($matches[1], 16)
            } elseif ($s -match "SYN_REPORT|BTN_TOUCH\s+UP" -and $null -ne $curX -and $null -ne $curY) {
                $tx = if ($maxX -eq $screenW) { [int]$curX } else { [int][math]::Round(($curX / [double]$maxX) * $screenW) }
                $ty = if ($maxY -eq $screenH) { [int]$curY } else { [int][math]::Round(($curY / [double]$maxY) * $screenH) }
                $now = Get-Date
                $isDuplicateBurst = ($null -ne $lastTapTime) -and (($now - $lastTapTime).TotalMilliseconds -lt 250) -and ($tx -eq $lastSavedX) -and ($ty -eq $lastSavedY)
                if (-not $isDuplicateBurst) {
                    $idx = $taps.Count + 1
                    $taps.Add([ordered]@{
                        step  = $idx
                        x     = $tx
                        y     = $ty
                        raw_x = $curX
                        raw_y = $curY
                    })
                    $lastTapTime = $now
                    $lastSavedX = $tx; $lastSavedY = $ty
                    Write-Host "  Recorded Tap #${idx}: ($tx, $ty)"
                }
                $curX = $null; $curY = $null
            }
        }
    }
    if ($null -ne $lastTapTime -and ((Get-Date) - $lastTapTime).TotalSeconds -ge 3.0) {
        break
    }
    Start-Sleep -Milliseconds 150
}

& $adb -s $ser shell "killall getevent" 2>$null | Out-Null
Stop-Job -Job $job 2>$null | Out-Null
Remove-Job -Job $job -Force 2>$null | Out-Null

if ($taps.Count -eq 0) {
    Write-Host "No taps captured."
    exit 1
}

$existing = [ordered]@{}
if (Test-Path $learnedPath) {
    try {
        $loaded = Get-Content $learnedPath -Raw | ConvertFrom-Json
        foreach ($p in $loaded.PSObject.Properties) { $existing[$p.Name] = $p.Value }
    } catch {}
}

$existing["qr_reopen_sequence"] = [ordered]@{
    screen_w   = $screenW
    screen_h   = $screenH
    taps       = @($taps)
    learned_at = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK")
}

$existing | ConvertTo-Json -Depth 6 | Set-Content -Path $learnedPath -Encoding UTF8

Write-Host "`nSaved $($taps.Count) tap(s) to $learnedPath"
$taps | ForEach-Object { [pscustomobject]$_ } | Format-Table -AutoSize