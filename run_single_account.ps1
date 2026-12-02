param([switch]$SkipRelay)
$ErrorActionPreference = "Continue"

$workDir   = "C:\qr-relay"
$pkg       = "hk.gov.epd.green"
$outQrPng  = "$workDir\latest_qr.png"
$rawCap    = "$workDir\s4_full.png"
$decScript = "$workDir\decode_qr.ps1"
$decJson   = "$workDir\qr_decoded.json"

$adb = @("C:\AndroidSdk\platform-tools\adb.exe", "D:\LDPlayer\LDPlayer9\adb.exe", "C:\LDPlayer\LDPlayer9\adb.exe") |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $adb) {
    $c = Get-Command adb -ErrorAction SilentlyContinue
    if ($c) { $adb = $c.Source }
}

$ser = if ($env:QR_TARGET_SERIAL) { $env:QR_TARGET_SERIAL.Trim() }
       elseif ($env:ADB_SERIAL) { $env:ADB_SERIAL.Trim() }
       else { "127.0.0.1:5555" }

function Invoke-TapSequence {
    param([string]$Serial, [object[]]$Steps)
    foreach ($t in $Steps) {
        & $adb -s $Serial shell "input tap $($t.x) $($t.y)" 2>$null | Out-Null
        Start-Sleep -Milliseconds $t.wait
    }
}

function Capture-And-Decode {
    param([string]$Serial)
    & $adb -s $Serial shell "screencap -p /sdcard/qr_relay_cap.png" 2>$null | Out-Null
    & $adb -s $Serial pull "/sdcard/qr_relay_cap.png" $rawCap 2>$null | Out-Null
    if (Test-Path $rawCap) {
        Copy-Item -Path $rawCap -Destination $outQrPng -Force
    }
    if (Test-Path $decScript) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $decScript | Out-Null
    }
    if (Test-Path $decJson) {
        try {
            $d = Get-Content $decJson -Raw -Encoding UTF8 | ConvertFrom-Json
            return ([bool]$d.decoded_ok -and (-not [string]::IsNullOrWhiteSpace([string]$d.decoded_value)))
        } catch {}
    }
    return $false
}

if ($adb) {
    if ($ser -like "127.0.0.1:*") { & $adb connect $ser 2>$null | Out-Null }
    $st = ((& $adb -s $ser get-state 2>$null) | Out-String).Trim()
    if ($st -eq "device") {
        & $adb -s $ser shell "monkey -p $pkg -c android.intent.category.LAUNCHER 1" 2>$null | Out-Null
        Start-Sleep -Milliseconds 1200

        $primaryTaps = @(
            @{ x = 496; y = 260; wait = 1200 },
            @{ x = 462; y = 296; wait = 1500 },
            @{ x = 90;  y = 608; wait = 1800 }
        )
        Invoke-TapSequence -Serial $ser -Steps $primaryTaps
        $ok = Capture-And-Decode -Serial $ser

        if (-not $ok) {
            $fallbackTaps = @(
                @{ x = 270; y = 780; wait = 1000 },
                @{ x = 496; y = 260; wait = 1200 },
                @{ x = 462; y = 296; wait = 1500 },
                @{ x = 90;  y = 608; wait = 2000 }
            )
            Invoke-TapSequence -Serial $ser -Steps $fallbackTaps
            [void](Capture-And-Decode -Serial $ser)
        }
    }
}

if (-not (Test-Path $decJson)) {
    [ordered]@{
        decoded_ok    = $false
        verified_ok   = $false
        decoded_value = ""
        captured_at   = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK")
        decoded_at    = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK")
        errors        = @("qr_decoded.json not produced for $ser")
    } | ConvertTo-Json -Depth 4 | Set-Content -Path $decJson -Encoding UTF8
}
