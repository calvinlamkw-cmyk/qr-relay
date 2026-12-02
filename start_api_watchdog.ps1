param([int]$Port = 8787, [int]$CheckIntervalSec = 3)
$ErrorActionPreference = "Continue"
$py = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$scriptPath = "C:\qr-relay\serve_qr_api.py"
$healthUrl = "http://127.0.0.1:$Port/health"
Write-Host "=== Self-Healing Watchdog active on port $Port ===" -ForegroundColor Cyan
while ($true) {
    if (-not (Test-Path $scriptPath) -or (Get-Item $scriptPath).Length -lt 100) {
        Write-Warning "serve_qr_api.py missing or empty."
    }
    $healthy = $false
    try { $r = Invoke-RestMethod -Uri $healthUrl -TimeoutSec 2 -ErrorAction Stop; if ($r.ok -eq $true) { $healthy = $true } } catch {}
    if (-not $healthy) {
        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Starting/recovering serve_qr_api.py..." -ForegroundColor Yellow
        Start-Process -FilePath $py -ArgumentList "-u", $scriptPath -WindowStyle Hidden
        Start-Sleep -Seconds 2
    }
    Start-Sleep -Seconds $CheckIntervalSec
}
