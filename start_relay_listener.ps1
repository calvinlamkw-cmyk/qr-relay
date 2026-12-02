$ErrorActionPreference = "Continue"
$pyExe = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$scriptPath = "C:\qr-relay\relay_listener.py"

if (!(Test-Path $pyExe)) {
    $cmd = Get-Command python -ErrorAction SilentlyContinue
    if ($cmd) { $pyExe = $cmd.Source }
}

while ($true) {
    if (Test-Path $scriptPath) {
        & $pyExe $scriptPath
    } else {
        Write-Host "[SelfHeal] Missing $scriptPath; waiting 3s..."
    }
    Start-Sleep -Seconds 3
}
