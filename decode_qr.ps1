$ErrorActionPreference = "Continue"
$qrPng = "C:\qr-relay\latest_qr.png"
$pyScript = "C:\qr-relay\_decode_qr_local.py"
$outJson = "C:\qr-relay\qr_decoded.json"
$prevVal = ""
if (Test-Path $outJson) {
    try { $prevVal = [string](Get-Content $outJson -Raw | ConvertFrom-Json).decoded_value } catch {}
}
if (!(Test-Path $qrPng)) { Write-Host "Missing $qrPng"; exit 1 }
$pyCmd = $null
foreach ($c in @("python", "python3", "py")) { $f = Get-Command $c -ErrorAction SilentlyContinue; if ($f) { $pyCmd = $f.Source; break } }
if (-not $pyCmd) { Write-Host "Python not found in PATH"; exit 1 }
$raw = (& $pyCmd $pyScript $qrPng $prevVal 2>&1 | Out-String).Trim()
$jsonLine = ($raw -split "`r?`n" | Where-Object { $_.Trim().StartsWith("{") } | Select-Object -Last 1)
if ($jsonLine) {
    $parsed = $jsonLine | ConvertFrom-Json
    $parsed | ConvertTo-Json -Depth 5 | Set-Content -Path $outJson -Encoding UTF8
    [pscustomobject]@{
        decoded_ok            = $parsed.decoded_ok
        verified_ok           = $parsed.verified_ok
        decoded_value         = $parsed.decoded_value
        engines_used          = ($parsed.engines_used -join ", ")
        engines_agreed        = $parsed.engines_agreed
        clean_charset         = $parsed.clean_charset
        changed_from_prev     = $parsed.changed_from_prev
        healed_actions        = ($parsed.healed_actions -join ", ")
        errors                = ($parsed.errors -join " | ")
        decoded_at            = $parsed.decoded_at
    } | Format-List
} else {
    Write-Host "Decoder raw output: $raw"
}
