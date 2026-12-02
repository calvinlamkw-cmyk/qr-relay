$ErrorActionPreference = "Continue"
$qrPng = "C:\qr-relay\latest_qr.png"
$relayJson = "C:\qr-relay\qr_relay_state.json"

if (!(Test-Path $qrPng)) {
    Write-Host "QR image not found at: $qrPng"
    exit 1
}

if (Test-Path $relayJson) {
    try {
        $st = Get-Content $relayJson -Raw | ConvertFrom-Json
        Write-Host "Captured At : $($st.captured_at)"
        Write-Host "Stage 4 Pass: $($st.stage4_passed)"
    } catch {}
}

Write-Host "Opening QR image: $qrPng"
$opened = $false
try {
    Start-Process -FilePath $qrPng -ErrorAction Stop
    $opened = $true
} catch {
    $paint = "$env:WINDIR\System32\mspaint.exe"
    if (Test-Path $paint) {
        Start-Process -FilePath $paint -ArgumentList "`"$qrPng`""
        $opened = $true
    } else {
        cmd /c start "" "$qrPng"
        $opened = $true
    }
}

if (-not $opened) {
    Write-Host "Could not launch an image viewer for $qrPng"
    exit 1
}