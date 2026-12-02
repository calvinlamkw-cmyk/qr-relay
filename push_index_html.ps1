param(
    [string]$TokenFile = "C:\qr-relay\.github_token",
    [string]$Repo = "calvinlamkw-cmyk/qr-relay",
    [string]$FilePath = "index.html",
    [string]$Branch = "main"
)

$ErrorActionPreference = "Continue"
$workDir = "C:\qr-relay"
$candidates = @("$workDir\index.html", "$workDir\gh-pages\index.html")
$localHtml = $null
foreach ($c in $candidates) {
    if (Test-Path $c) { $localHtml = $c; break }
}

if (-not $localHtml) {
    Write-Host "[SelfHeal] index.html not found locally; creating default viewer in $workDir\index.html..."
    $fallbackHtml = @(
        "<!DOCTYPE html><html lang=""en""><head><meta charset=""UTF-8"" /><meta name=""viewport"" content=""width=device-width, initial-scale=1.0"" /><title>QR Relay</title></head>",
        "<body style=""font-family:sans-serif;background:#0f172a;color:#f8fafc;padding:24px"">",
        "<h2>QR Relay</h2><div id=""timer"">0s</div><div id=""qr""></div><pre id=""raw""></pre>",
        "<script src=""https://cdn.jsdelivr.net/npm/qrcodejs@1.0.0/qrcode.min.js""></script>",
        "<script>",
        "let capMs = null, lastKey = '';",
        "function tick(){ if(capMs){ document.getElementById('timer').textContent = Math.max(0, Math.floor((Date.now()-capMs)/1000)) + 's'; } }",
        "async function sync(){ try{ const r = await fetch('qr_meta.json?t=' + Date.now(), {cache:'no-store'}); if(!r.ok) return; const d = await r.json();",
        "const v = (d.decoded_value || '').trim(); const ts = d.captured_at || d.decoded_at || d.relayed_at || '';",
        "const p = Date.parse(ts); if(Number.isFinite(p)) capMs = p; document.getElementById('raw').textContent = JSON.stringify(d, null, 2);",
        "const k = v + '|' + capMs; if(v && k !== lastKey){ lastKey = k; const el = document.getElementById('qr'); el.innerHTML = '';",
        "if(window.QRCode){ new window.QRCode(el, {text:v, width:240, height:240}); } else { el.innerHTML = '<img width=""240"" height=""240"" src=""https://api.qrserver.com/v1/create-qr-code/?size=240x240&data=' + encodeURIComponent(v) + '""/>'; } } tick(); }catch(_){} }",
        "setInterval(tick, 1000); setInterval(sync, 10000); sync();",
        "</script></body></html>"
    )
    $localHtml = "$workDir\index.html"
    Set-Content -Path $localHtml -Value $fallbackHtml -Encoding UTF8
}

function Extract-Token {
    param([string]$RawText)
    if (-not $RawText) { return "" }
    $trimmed = $RawText.Trim()
    if ($trimmed.StartsWith("{")) {
        try {
            $obj = $trimmed | ConvertFrom-Json
            foreach ($prop in @("github_token", "gh_token", "token", "pat", "access_token", "auth_token")) {
                if ($obj.PSObject.Properties.Name -contains $prop) {
                    $v = [string]$obj.$prop
                    if ($v -and $v.Trim().Length -ge 10) { return $v.Trim() }
                }
            }
        } catch {}
    }
    $t = $trimmed -replace "^(GITHUB_TOKEN|GH_TOKEN|TOKEN)\s*=\s*", ""
    $t = $t -replace "[\r\n\s]", ""
    $t = $t.Replace([string][char]34, "").Replace([string][char]39, "")
    return $t.Trim()
}

function Invoke-GitHubApiWithRetry {
    param(
        [string]$Method,
        [string]$Uri,
        [string]$Token,
        [object]$BodyObject = $null,
        [int]$MaxAttempts = 3
    )
    $headers = @{
        "Authorization"        = "Bearer $Token"
        "Accept"               = "application/vnd.github+json"
        "X-GitHub-Api-Version" = "2022-11-28"
        "User-Agent"           = "qr-relay-self-healing"
    }
    $jsonBody = if ($null -ne $BodyObject) { $BodyObject | ConvertTo-Json -Depth 8 } else { $null }
    for ($i = 1; $i -le $MaxAttempts; $i++) {
        try {
            if ($null -ne $jsonBody) {
                return Invoke-RestMethod -Method $Method -Uri $Uri -Headers $headers -Body ([System.Text.Encoding]::UTF8.GetBytes($jsonBody)) -ContentType "application/json; charset=utf-8" -TimeoutSec 25
            } else {
                return Invoke-RestMethod -Method $Method -Uri $Uri -Headers $headers -TimeoutSec 25
            }
        } catch {
            if ($i -eq $MaxAttempts) { throw $_ }
            Start-Sleep -Milliseconds (1000 * $i)
        }
    }
}

function Get-RemoteFileSha {
    param([string]$RepoName, [string]$PathInRepo, [string]$BranchName, [string]$Token)
    $encPath = ($PathInRepo -split "/") | ForEach-Object { [Uri]::EscapeDataString($_) }
    $uri = "https://api.github.com/repos/$RepoName/contents/" + ($encPath -join "/") + "?ref=" + [Uri]::EscapeDataString($BranchName)
    try {
        $existing = Invoke-GitHubApiWithRetry -Method "Get" -Uri $uri -Token $Token -MaxAttempts 2
        if ($existing -and $existing.sha) { return [string]$existing.sha }
    } catch {}
    return $null
}

if (!(Test-Path $TokenFile)) {
    Write-Host "Token file not found: $TokenFile"
    exit 1
}
$token = Extract-Token -RawText (Get-Content $TokenFile -Raw -ErrorAction SilentlyContinue)
if (-not $token -or $token.Length -lt 10) {
    Write-Host "Invalid or empty token in $TokenFile"
    exit 1
}

$htmlBytes = [System.IO.File]::ReadAllBytes($localHtml)
$b64 = [Convert]::ToBase64String($htmlBytes)
$encPath = ($FilePath -split "/") | ForEach-Object { [Uri]::EscapeDataString($_) }
$uri = "https://api.github.com/repos/$Repo/contents/" + ($encPath -join "/")
$stamp = Get-Date -Format "yyyy-MM-ddTHH:mm:ssK"
$sha = Get-RemoteFileSha -RepoName $Repo -PathInRepo $FilePath -BranchName $Branch -Token $token
$putBody = @{
    message = "Update index.html with QR renderer and elapsed seconds timer ($stamp)"
    content = $b64
    branch  = $Branch
}
if ($sha) { $putBody.sha = $sha }

$pushedOk = $false
$htmlUrl = ""
$errMsg = ""

try {
    try {
        $resp = Invoke-GitHubApiWithRetry -Method "Put" -Uri $uri -Token $token -BodyObject $putBody
    } catch {
        $freshSha = Get-RemoteFileSha -RepoName $Repo -PathInRepo $FilePath -BranchName $Branch -Token $token
        if ($freshSha -and $freshSha -ne $sha) {
            $putBody.sha = $freshSha
            $resp = Invoke-GitHubApiWithRetry -Method "Put" -Uri $uri -Token $token -BodyObject $putBody
        } else {
            throw $_
        }
    }
    if ($resp) {
        $pushedOk = $true
        $htmlUrl = if ($resp.content -and $resp.content.html_url) { [string]$resp.content.html_url } else { "https://github.com/$Repo/blob/$Branch/$FilePath" }
    }
} catch {
    $errMsg = $_.Exception.Message
}

[pscustomobject]@{
    pushed_ok   = $pushedOk
    source_file = $localHtml
    target      = "$Repo/$FilePath ($Branch)"
    html_url    = $htmlUrl
    pushed_at   = $stamp
    error       = $errMsg
} | Format-List
