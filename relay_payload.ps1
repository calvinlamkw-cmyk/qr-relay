param(
    [string]$TokenFile = "C:\qr-relay\.github_token",
    [string]$Repo = "calvinlamkw-cmyk/qr-relay",
    [string]$FilePath = "qr_meta.json",
    [string]$Branch = "main",
    [switch]$ForceRefresh
)

$ErrorActionPreference = "Continue"
$workDir = "C:\qr-relay"
$decJson = "$workDir\qr_decoded.json"
$runAll = "$workDir\run_all_stages.ps1"
$relayAuditJson = "$workDir\qr_relay_last.json"
$repoMetaJson = "$workDir\qr_repo_meta.json"

New-Item -ItemType Directory -Path $workDir -Force | Out-Null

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

function Resolve-TokenPath {
    param([string]$Preferred, [string]$Dir)
    if ($Preferred -and (Test-Path $Preferred)) { return $Preferred }
    $exactDot = Join-Path $Dir ".github_token"
    if (Test-Path $exactDot) { return $exactDot }
    $fallback = Get-ChildItem -Path $Dir -File -Force -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -match "token|github|pat" -and $_.Name -notmatch "json|ps1|py"
    } | Select-Object -First 1
    if ($fallback) { return $fallback.FullName }
    return $null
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

if ($ForceRefresh -or !(Test-Path $decJson)) {
    if (Test-Path $runAll) {
        Write-Host "[SelfHeal] Refreshing capture and decode before relay..."
        powershell -NoProfile -ExecutionPolicy Bypass -File $runAll | Out-Null
    }
}

$dec = if (Test-Path $decJson) { Get-Content $decJson -Raw | ConvertFrom-Json } else { $null }
if ((-not $dec -or -not $dec.decoded_ok -or -not $dec.decoded_value) -and (Test-Path $runAll)) {
    Write-Host "[SelfHeal] Decoded payload missing or invalid; running recovery capture and decode..."
    powershell -NoProfile -ExecutionPolicy Bypass -File $runAll | Out-Null
    $dec = if (Test-Path $decJson) { Get-Content $decJson -Raw | ConvertFrom-Json } else { $null }
}

if (-not $dec -or -not $dec.decoded_ok -or -not $dec.decoded_value) {
    Write-Host "No valid decoded QR payload available to relay."
    exit 1
}

$resolvedTokenFile = Resolve-TokenPath -Preferred $TokenFile -Dir $workDir
$token = if ($resolvedTokenFile) { Extract-Token -RawText (Get-Content $resolvedTokenFile -Raw -ErrorAction SilentlyContinue) } else { "" }
if (-not $token -or $token.Length -lt 10) {
    Write-Host "Could not read a valid token from $resolvedTokenFile"
    exit 1
}

$relayPayload = [ordered]@{
    instance_id   = 3
    serial        = "127.0.0.1:5561"
    package_name  = "hk.gov.epd.green"
    decoded_value = [string]$dec.decoded_value
    verified_ok   = [bool]$dec.verified_ok
    engines_used  = $dec.engines_used
    decoded_at    = [string]$dec.decoded_at
    relayed_at    = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK")
}
$payloadText = $relayPayload | ConvertTo-Json -Depth 5

$relayMode = "repo_contents"
$relayTarget = "$Repo/$FilePath"
$relayUrl = ""
$relayErr = ""
$relayedOk = $false
$healed = @()

try {
    $encPath = ($FilePath -split "/") | ForEach-Object { [Uri]::EscapeDataString($_) }
    $uri = "https://api.github.com/repos/$Repo/contents/" + ($encPath -join "/")
    $sha = Get-RemoteFileSha -RepoName $Repo -PathInRepo $FilePath -BranchName $Branch -Token $token
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($payloadText))
    $putBody = @{
        message = "qr-relay update ($($relayPayload.relayed_at))"
        content = $b64
        branch  = $Branch
    }
    if ($sha) { $putBody.sha = $sha }
    try {
        $resp = Invoke-GitHubApiWithRetry -Method "Put" -Uri $uri -Token $token -BodyObject $putBody
    } catch {
        $freshSha = Get-RemoteFileSha -RepoName $Repo -PathInRepo $FilePath -BranchName $Branch -Token $token
        if ($freshSha -and $freshSha -ne $sha) {
            $putBody.sha = $freshSha
            $healed += "refreshed_file_sha"
            $resp = Invoke-GitHubApiWithRetry -Method "Put" -Uri $uri -Token $token -BodyObject $putBody
        } else {
            throw $_
        }
    }
    if ($resp) {
        $relayUrl = if ($resp.content -and $resp.content.html_url) { [string]$resp.content.html_url } else { "https://github.com/$Repo/blob/$Branch/$FilePath" }
        $relayedOk = $true
        [ordered]@{
            repo       = $Repo
            file_path  = $FilePath
            branch     = $Branch
            html_url   = $relayUrl
            updated_at = $relayPayload.relayed_at
        } | ConvertTo-Json -Depth 3 | Set-Content -Path $repoMetaJson -Encoding UTF8
    }
} catch {
    $relayErr = $_.Exception.Message
}

$audit = [ordered]@{
    relayed_ok      = $relayedOk
    relay_mode      = $relayMode
    relay_target    = $relayTarget
    relay_url       = $relayUrl
    healed_actions  = $healed
    token_file_used = if ($resolvedTokenFile) { (Split-Path -Leaf $resolvedTokenFile) } else { "" }
    decoded_value   = $relayPayload.decoded_value
    verified_ok     = $relayPayload.verified_ok
    relayed_at      = $relayPayload.relayed_at
    error           = $relayErr
}
$audit | ConvertTo-Json -Depth 4 | Set-Content -Path $relayAuditJson -Encoding UTF8

[pscustomobject]@{
    relayed_ok      = $relayedOk
    relay_target    = $relayTarget
    relay_url       = $relayUrl
    token_file_used = $audit.token_file_used
    decoded_value   = $relayPayload.decoded_value
    relayed_at      = $relayPayload.relayed_at
    error           = $relayErr
} | Format-List
