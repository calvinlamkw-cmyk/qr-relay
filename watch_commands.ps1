param(
    [string]$TokenFile = "C:\qr-relay\.github_token",
    [string]$Repo = "calvinlamkw-cmyk/qr-relay",
    [string]$Branch = "main",
    [int]$PollSeconds = 5,
    [switch]$Once
)

$ErrorActionPreference = "Continue"
$workDir = "C:\qr-relay"
$runAll = "$workDir\run_all_stages.ps1"
$stateFile = "$workDir\qr_cmd_watcher_state.json"
$q = [string][char]34
$s = [string][char]39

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
    $t = $t.Replace($q, "").Replace($s, "")
    return $t.Trim()
}

function Invoke-GhApi {
    param([string]$Method, [string]$Uri, [string]$Token, [object]$Body = $null)
    $headers = @{
        "Authorization"        = "Bearer $Token"
        "Accept"               = "application/vnd.github+json"
        "X-GitHub-Api-Version" = "2022-11-28"
        "User-Agent"           = "qr-relay-cmd-watcher"
    }
    for ($i = 1; $i -le 3; $i++) {
        try {
            if ($null -ne $Body) {
                $json = $Body | ConvertTo-Json -Depth 8
                return Invoke-RestMethod -Method $Method -Uri $Uri -Headers $headers -Body ([System.Text.Encoding]::UTF8.GetBytes($json)) -ContentType "application/json; charset=utf-8" -TimeoutSec 25
            } else {
                return Invoke-RestMethod -Method $Method -Uri $Uri -Headers $headers -TimeoutSec 25
            }
        } catch {
            if ($i -eq 3) { throw $_ }
            Start-Sleep -Milliseconds (1000 * $i)
        }
    }
}

function Get-RepoJsonFile {
    param([string]$RepoName, [string]$PathInRepo, [string]$BranchName, [string]$Token)
    $enc = ($PathInRepo -split "/") | ForEach-Object { [Uri]::EscapeDataString($_) }
    $uri = "https://api.github.com/repos/$RepoName/contents/" + ($enc -join "/") + "?ref=" + [Uri]::EscapeDataString($BranchName)
    try {
        $res = Invoke-GhApi -Method "Get" -Uri $uri -Token $Token
        if ($res -and $res.content) {
            $cleanB64 = ($res.content -replace "\s", "")
            $text = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($cleanB64))
            return @{ obj = ($text | ConvertFrom-Json); sha = [string]$res.sha }
        }
    } catch {}
    return $null
}

function Put-RepoJsonFile {
    param([string]$RepoName, [string]$PathInRepo, [string]$BranchName, [string]$Token, [object]$DataObj, [string]$Message)
    $enc = ($PathInRepo -split "/") | ForEach-Object { [Uri]::EscapeDataString($_) }
    $uri = "https://api.github.com/repos/$RepoName/contents/" + ($enc -join "/")
    $cur = Get-RepoJsonFile -RepoName $RepoName -PathInRepo $PathInRepo -BranchName $BranchName -Token $Token
    $jsonText = $DataObj | ConvertTo-Json -Depth 6
    $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($jsonText))
    $body = @{ message = $Message; content = $b64; branch = $BranchName }
    if ($cur -and $cur.sha) { $body.sha = $cur.sha }
    Invoke-GhApi -Method "Put" -Uri $uri -Token $Token -Body $body | Out-Null
}

$lastHandledId = ""
if (Test-Path $stateFile) {
    try { $lastHandledId = [string](Get-Content $stateFile -Raw | ConvertFrom-Json).last_handled_id } catch {}
}

Write-Host "[Watcher] Monitoring $Repo ($Branch) for refresh commands..."
while ($true) {
    try {
        if (!(Test-Path $TokenFile)) {
            Write-Host "[SelfHeal] Token file missing ($TokenFile); waiting..."
            Start-Sleep -Seconds $PollSeconds
            if ($Once) { break }
            continue
        }
        $token = Extract-Token -RawText (Get-Content $TokenFile -Raw -ErrorAction SilentlyContinue)
        if (-not $token) {
            Write-Host "[SelfHeal] Empty token; waiting..."
            Start-Sleep -Seconds $PollSeconds
            if ($Once) { break }
            continue
        }
        $cmdEntry = Get-RepoJsonFile -RepoName $Repo -PathInRepo "qr_command.json" -BranchName $Branch -Token $token
        if ($cmdEntry -and $cmdEntry.obj) {
            $cmdId = [string]$cmdEntry.obj.command_id
            $action = [string]$cmdEntry.obj.action
            if ($action -eq "refresh" -and $cmdId -and ($cmdId -ne $lastHandledId)) {
                Write-Host "[Watcher] New refresh command detected: $cmdId"
                Put-RepoJsonFile -RepoName $Repo -PathInRepo "qr_status.json" -BranchName $Branch -Token $token -Message "Status (running): $cmdId" -DataObj ([ordered]@{
                    command_id = $cmdId
                    status     = "running"
                    updated_at = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK")
                })
                if (Test-Path $runAll) {
                    powershell -NoProfile -ExecutionPolicy Bypass -File $runAll -TokenFile $TokenFile -Repo $Repo -FilePath "qr_meta.json" -Branch $Branch | Out-Null
                }
                $dec = if (Test-Path "$workDir\qr_decoded.json") { Get-Content "$workDir\qr_decoded.json" -Raw | ConvertFrom-Json } else { $null }
                $ok = [bool]($dec -and $dec.decoded_ok)
                Put-RepoJsonFile -RepoName $Repo -PathInRepo "qr_status.json" -BranchName $Branch -Token $token -Message "Complete command $cmdId" -DataObj ([ordered]@{
                    command_id   = $cmdId
                    status       = $(if ($ok) { "completed" } else { "error" })
                    decoded_ok   = $ok
                    verified_ok  = $(if ($dec) { [bool]$dec.verified_ok } else { $false })
                    completed_at = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK")
                })
                $lastHandledId = $cmdId
                @{ last_handled_id = $lastHandledId; updated_at = (Get-Date -Format "yyyy-MM-ddTHH:mm:ssK") } | ConvertTo-Json | Set-Content -Path $stateFile -Encoding UTF8
            }
        }
    } catch {
        Write-Host "[SelfHeal] Watcher loop error: $($_.Exception.Message)"
    }
    if ($Once) { break }
    Start-Sleep -Seconds $PollSeconds
}
