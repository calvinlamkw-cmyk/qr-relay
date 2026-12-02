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

# Read touch axis max ranges if available (LDPlayer often uses screen coords or raw maxes)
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
Write-Host ">>> Now manually tap the banner close button in LDPlayer (waiting up to 25 seconds)..."

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $adb
$psi.Arguments = "-s $ser shell getevent -l"
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true

$proc = [System.Diagnostics.Process]::Start($psi)
$rawX = $null; $rawY = $null; $captured = $false
$deadline = (Get-Date).AddSeconds(25)

while ((Get-Date) -lt $deadline) {
    while (-not $proc.StandardOutput.EndOfStream) {
        $line = $proc.StandardOutput.ReadLine()
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match "ABS_MT_POSITION_X\s+([0-9a-fA-F]+)") {
            $rawX = [Convert]::ToInt32($matches[1], 16)
        } elseif ($line -match "ABS_MT_POSITION_Y\s+([0-9a-fA-F]+)") {
            $rawY = [Convert]::ToInt32($matches[1], 16)
        } elseif ($line -match "BTN_TOUCH\s+UP|SYN_REPORT" -and $null -ne $rawX -and $null -ne $rawY -and ($line -match "BTN_TOUCH\s+UP" -or $captured)) {
            $captured = $true
            break
        }
    }
    if ($captured) { break }
    Start-Sleep -Milliseconds 100
}

try { if (-not $proc.HasExited) { $proc.Kill() } } catch {}

if ($null -eq $rawX -or $null -eq $rawY) {
    Write-Host "No touch event captured within 25s."
    exit 1
}

$tapX = if ($maxX -eq $screenW) { [int]$rawX } else { [int][math]::Round(($rawX / [double]$maxX) * $screenW) }
$tapY = if ($maxY -eq $screenH) { [int]$rawY } else { [int][math]::Round(($rawY / [double]$maxY) * $screenH) }

$existing = [ordered]@{}
if (Test-Path $learnedPath) {
    try {
        $loaded = Get-Content $learnedPath -Raw | ConvertFrom-Json
        foreach ($p in $loaded.PSObject.Properties) { $existing[$p.Name] = $p.Value }
    } catch {}
}

$existing["banner_close"] = [ordered]@{
    x           = $tapX
    y           = $tapY
    raw_x       = $rawX
    raw_y       = $rawY
    screen_w    = $screenW
    screen_h    = $screenH
    learned_at  = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK")
}

$existing | ConvertTo-Json -Depth 5 | Set-Content -Path $learnedPath -Encoding UTF8

[pscustomobject]@{
    learned_banner_close_x = $tapX
    learned_banner_close_y = $tapY
    raw_hex_coords         = "($rawX, $rawY)"
    saved_to               = $learnedPath
} | Format-List