param(
    [string]$PackageName = "hk.gov.epd.green",
    [int]$InstanceIndex = 3,
    [string]$Serial = "127.0.0.1:5561",
    [string]$AccountName = "Henry",
    [string]$RepoUrl = "https://github.com/calvinlamkw-cmyk/qr-relay.git",
    [string]$RepoDir = "C:\qr-relay\repo",
    [string]$GitBranch = "main",
    [int]$RefreshIntervalSec = 150,
    [int]$BootTimeoutSec = 120,
    [switch]$Once
)
$ErrorActionPreference = "Continue"
if (-not $RefreshIntervalSec -or $RefreshIntervalSec -lt 5) { $RefreshIntervalSec = 150 }
if (-not $BootTimeoutSec -or $BootTimeoutSec -lt 15) { $BootTimeoutSec = 120 }
$pyExe = "C:\Users\calvi\AppData\Local\Programs\Python\Python313\python.exe"
$workDir = "C:\qr-relay\cache\id3"
$cfgPath = "C:\qr-relay\crop_config.json"
$flowPath = "C:\qr-relay\qr_flow.json"
$decodeScript = "C:\qr-relay\decode_qr_local.py"
$ldConsole = @("D:\LDPlayer\LDPlayer9\ldconsole.exe","C:\LDPlayer\LDPlayer9\ldconsole.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
$adbExe = @("C:\AndroidSdk\platform-tools\adb.exe",(Join-Path (Split-Path $ldConsole -Parent) "adb.exe")) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1

function Repair-StuckInstance {
    param([string]$Reason)
    Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Self-healing ID $InstanceIndex ($Reason)..."
    & $ldConsole quit --index $InstanceIndex 2>$null | Out-Null
    Start-Sleep -Seconds 3
    if (((& $ldConsole isrunning --index $InstanceIndex 2>$null | Out-String).Trim()) -eq "running") {
        Get-Process -Name "dnplayer","Ld9BoxHeadless","Ld9BoxSVC" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
    }
    & $adbExe disconnect $Serial 2>$null | Out-Null
    & $ldConsole launch --index $InstanceIndex 2>$null | Out-Null
}

function Ensure-InstanceHealthy {
    for ($a = 1; $a -le 2; $a++) {
        if (((& $ldConsole isrunning --index $InstanceIndex 2>$null | Out-String).Trim()) -ne "running") {
            & $ldConsole launch --index $InstanceIndex 2>$null | Out-Null
        }
        $dl = (Get-Date).AddSeconds($BootTimeoutSec)
        while ((Get-Date) -lt $dl) {
            if (((& $ldConsole isrunning --index $InstanceIndex 2>$null | Out-String).Trim()) -eq "running") {
                & $adbExe connect $Serial 2>$null | Out-Null
                $b = (& $adbExe -s $Serial shell getprop sys.boot_completed 2>$null | Out-String).Trim()
                $k = (& $adbExe -s $Serial shell echo ok 2>$null | Out-String).Trim()
                if ($b -eq "1" -and $k -eq "ok") { return $true }
            }
            Start-Sleep -Milliseconds 700
        }
        if ($a -lt 2) { Repair-StuckInstance -Reason "boot_timeout_$a" }
    }
    return $false
}

function Ensure-GreenAppHealthy {
    for ($a = 1; $a -le 2; $a++) {
        $pidNow = (& $adbExe -s $Serial shell "pidof $PackageName" 2>$null | Out-String).Trim()
        $focus  = (& $adbExe -s $Serial shell "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim()
        if ($pidNow -and ($focus -match [regex]::Escape($PackageName))) { return $true }
        & $ldConsole runapp --index $InstanceIndex --packagename $PackageName 2>$null | Out-Null
        $dl = (Get-Date).AddSeconds(25)
        while ((Get-Date) -lt $dl) {
            $p = (& $adbExe -s $Serial shell "pidof $PackageName" 2>$null | Out-String).Trim()
            $f = (& $adbExe -s $Serial shell "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim()
            if ($p -and ($f -match [regex]::Escape($PackageName))) { Start-Sleep -Milliseconds 800; return $true }
            Start-Sleep -Milliseconds 400
        }
        if ($a -lt 2) { & $ldConsole killapp --index $InstanceIndex --packagename $PackageName 2>$null | Out-Null; Start-Sleep -Milliseconds 600 }
    }
    return $false
}
function Dismiss-Popups {
    $rx = "(\u95dc\u9589\u4e26\u7121\u9700\u518d\u63d0\u793a|\u95dc\u9589|\u78ba\u5b9a|\u77e5\u9053\u4e86|\u7565\u904e|Close|Dismiss|Skip|OK|Got it|\u00d7|^X$)"
    for ($i = 1; $i -le 4; $i++) {
        & $adbExe -s $Serial shell uiautomator dump /sdcard/id3_ui.xml 2>$null | Out-Null
        $xml = (& $adbExe -s $Serial shell cat /sdcard/id3_ui.xml 2>$null | Out-String)
        & $adbExe -s $Serial shell rm -f /sdcard/id3_ui.xml 2>$null | Out-Null
        if ($xml -match "\u6383\u4e00\u6383\u8cfa\u53d6\u7a4d\u5206|\u79d2\u5f8c\u81ea\u52d5\u5237\u65b0|\u7da0\u7da0\u8cde\u6703\u54e1\u7de8\u865f") { return }
        $hit = $false
        if ($xml -match "<hierarchy") {
            try {
                [xml]$d = $xml
                foreach ($n in $d.SelectNodes("//node[@clickable='true']")) {
                    $t = ($n.GetAttribute("text") + " " + $n.GetAttribute("content-desc")).Trim()
                    if ($t -match $rx -and $n.GetAttribute("bounds") -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                        $x = [int](([int]$matches[1] + [int]$matches[3]) / 2)
                        $y = [int](([int]$matches[2] + [int]$matches[4]) / 2)
                        & $adbExe -s $Serial shell input tap $x $y 2>$null | Out-Null
                        $hit = $true; Start-Sleep -Milliseconds 450; break
                    }
                }
            } catch {}
        }
        if (-not $hit) { break }
    }
}

function Is-QrShown {
    & $adbExe -s $Serial shell uiautomator dump /sdcard/id3_q.xml 2>$null | Out-Null
    $xml = (& $adbExe -s $Serial shell cat /sdcard/id3_q.xml 2>$null | Out-String)
    & $adbExe -s $Serial shell rm -f /sdcard/id3_q.xml 2>$null | Out-Null
    return ($xml -match "\u6383\u4e00\u6383\u8cfa\u53d6\u7a4d\u5206|\u79d2\u5f8c\u81ea\u52d5\u5237\u65b0|\u7da0\u7da0\u8cde\u6703\u54e1\u7de8\u865f")
}

function Open-Or-Refresh-Qr {
    param([bool]$AlreadyShown)
    Dismiss-Popups
    $sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
    $w = 540; $h = 960
    if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }
    $closeX = [int][math]::Round(450 * ($w / 540.0)); $closeY = [int][math]::Round(312 * ($h / 960.0))
    $iconX  = [int][math]::Round(475 * ($w / 540.0)); $iconY  = [int][math]::Round(269 * ($h / 960.0))
    $recX   = [int][math]::Round(90  * ($w / 540.0)); $recY   = [int][math]::Round(607 * ($h / 960.0))
    if (Test-Path $flowPath) {
        try {
            $fl = Get-Content $flowPath -Raw | ConvertFrom-Json
            if ($fl.close_qr)       { $closeX = [int]$fl.close_qr.x;       $closeY = [int]$fl.close_qr.y }
            if ($fl.open_qr_sheet) { $iconX  = [int]$fl.open_qr_sheet.x;  $iconY  = [int]$fl.open_qr_sheet.y }
            if ($fl.reopen_qr)     { $recX   = [int]$fl.reopen_qr.x;     $recY   = [int]$fl.reopen_qr.y }
        } catch {}
    }
    if ($AlreadyShown) {
        & $adbExe -s $Serial shell input tap $closeX $closeY 2>$null | Out-Null
        Start-Sleep -Milliseconds 400
        Dismiss-Popups
    }
    & $adbExe -s $Serial shell input tap $iconX $iconY 2>$null | Out-Null
    Start-Sleep -Milliseconds 500
    & $adbExe -s $Serial shell input tap $recX $recY 2>$null | Out-Null
    Start-Sleep -Milliseconds 950
    Dismiss-Popups
}

function Write-IndexHtml {
    param([string]$OutHtml)
    $h = '<!DOCTYPE html><html lang="en"><head><meta charset="UTF-8"/><meta name="viewport" content="width=device-width,initial-scale=1.0"/><title>LDPlayer ID 3 - Henry QR</title><script src="https://cdn.jsdelivr.net/npm/qrcodejs@1.0.0/qrcode.min.js"></script><style>body{font-family:sans-serif;background:#0f172a;color:#f8fafc;display:flex;justify-content:center;align-items:center;min-height:100vh;margin:0;padding:16px}.card{background:#1e293b;border-radius:16px;padding:24px;max-width:360px;width:100%;text-align:center}.qr-wrap{background:#fff;padding:14px;border-radius:12px;display:inline-block;margin:10px 0 16px}.stats{text-align:left;background:#0f172a;border-radius:10px;padding:12px 14px;line-height:1.65}.elapsed{color:#38bdf8;font-weight:700}.raw{margin-top:10px;font-size:0.75rem;color:#94a3b8;word-break:break-all}</style></head><body><div class="card"><div>LDPlayer ID 3</div><h1 id="acctTitle">Account: Henry</h1><div class="qr-wrap"><div id="qrcode"></div></div><div class="stats"><div>Account: <strong id="acctVal">Henry</strong></div><div>Captured At: <strong id="capVal">-</strong></div><div>Time Since Capture: <span class="elapsed" id="elapsedVal">0s</span></div></div><div class="raw" id="rawVal">Waiting...</div></div><script>let capturedMs=null,lastStr="";async function loadData(){try{const r=await fetch("./qr_meta.json?t="+Date.now(),{cache:"no-store"});if(!r.ok)return;const d=await r.json();const acct=d.account_name||"Henry";document.getElementById("acctTitle").textContent="Account: "+acct;document.getElementById("acctVal").textContent=acct;document.getElementById("capVal").textContent=d.captured_at_local||d.captured_at_utc||"-";document.getElementById("rawVal").textContent=d.decoded_qr_string||"";capturedMs=d.captured_epoch_ms?Number(d.captured_epoch_ms):(d.captured_at_utc?Date.parse(d.captured_at_utc):null);if(d.decoded_qr_string&&d.decoded_qr_string!==lastStr&&typeof QRCode!=="undefined"){lastStr=d.decoded_qr_string;const el=document.getElementById("qrcode");el.innerHTML="";new QRCode(el,{text:d.decoded_qr_string,width:210,height:210})}}catch(e){}}function tick(){document.getElementById("elapsedVal").textContent=capturedMs?(Math.max(0,Math.floor((Date.now()-capturedMs)/1000))+"s"):"-"}loadData();tick();setInterval(loadData,5000);setInterval(tick,1000);</script></body></html>'
    [System.IO.File]::WriteAllText($OutHtml, $h, [System.Text.UTF8Encoding]::new($false))
}

function Resolve-GitExe {
    $cmd = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { return $cmd.Source }
    $candidates = @(
        "C:\Program Files\Git\cmd\git.exe",
        "C:\Program Files\Git\bin\git.exe",
        "C:\Program Files (x86)\Git\cmd\git.exe",
        (Join-Path $env:LOCALAPPDATA "Programs\Git\cmd\git.exe")
    ) | Where-Object { $_ -and (Test-Path $_) }
    if ($candidates) { return ($candidates | Select-Object -First 1) }
    $found = Get-ChildItem -Path @("C:\Program Files", "C:\Program Files (x86)", $env:LOCALAPPDATA) -Filter "git.exe" -Recurse -Depth 4 -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty FullName -First 1
    return $found
}

function Publish-FileToGitHub {
    param(
        [string]$Token,
        [string]$Owner,
        [string]$Repo,
        [string]$Branch,
        [string]$RepoPath,
        [byte[]]$Bytes,
        [string]$CommitMessage
    )
    $headers = @{
        "Authorization"        = "Bearer $Token"
        "Accept"               = "application/vnd.github+json"
        "X-GitHub-Api-Version" = "2022-11-28"
        "User-Agent"           = "qr-relay-id3-henry"
    }
    $uri = "https://api.github.com/repos/$Owner/$Repo/contents/$RepoPath"
    $sha = $null
    try {
        $existing = Invoke-RestMethod -Method Get -Uri ($uri + "?ref=$Branch") -Headers $headers -ErrorAction Stop
        if ($existing.sha) { $sha = [string]$existing.sha }
    } catch {}

    $bodyObj = @{
        message = $CommitMessage
        content = [System.Convert]::ToBase64String($Bytes)
        branch  = $Branch
    }
    if ($sha) { $bodyObj["sha"] = $sha }

    $jsonBody = $bodyObj | ConvertTo-Json -Depth 4
    [void](Invoke-RestMethod -Method Put -Uri $uri -Headers $headers -ContentType "application/json; charset=utf-8" -Body $jsonBody -ErrorAction Stop)
}

function Capture-Decode-Push {
    $fullPng = Join-Path $workDir "id3_full.png"
    $cropPng = Join-Path $workDir "id3_qr.png"
    $rawJson = Join-Path $workDir "id3_raw.json"
    $now = Get-Date
    $utcStr = $now.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
    $locStr = $now.ToString("yyyy-MM-dd HH:mm:ss")

    for ($try = 1; $try -le 2; $try++) {
        Remove-Item $fullPng -Force -ErrorAction SilentlyContinue
        & $adbExe -s $Serial shell screencap -p /sdcard/id3_qr.png 2>$null | Out-Null
        & $adbExe -s $Serial pull /sdcard/id3_qr.png $fullPng 2>$null | Out-Null
        & $adbExe -s $Serial shell rm -f /sdcard/id3_qr.png 2>$null | Out-Null

        if (-not (Test-Path $fullPng) -or ((Get-Item $fullPng).Length -eq 0)) {
            Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] screencap/pull empty on try $try ($Serial)."
            Start-Sleep -Milliseconds 600
            continue
        }

        if (Test-Path $cfgPath) {
            Add-Type -AssemblyName System.Drawing
            $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
            $src = [System.Drawing.Image]::FromFile($fullPng)
            try {
                $cw = [Math]::Min([int]$cfg.width, [Math]::Max(1, $src.Width - [int]$cfg.x))
                $ch = [Math]::Min([int]$cfg.height, [Math]::Max(1, $src.Height - [int]$cfg.y))
                $bmp = $src.Clone((New-Object System.Drawing.Rectangle([int]$cfg.x, [int]$cfg.y, $cw, $ch)), $src.PixelFormat)
                try { $bmp.Save($cropPng, [System.Drawing.Imaging.ImageFormat]::Png) } finally { $bmp.Dispose() }
            } finally { $src.Dispose() }
        } else {
            Copy-Item $fullPng $cropPng -Force
        }

        $txt = ""
        $capUtc = $utcStr
        if ((Test-Path $decodeScript) -and (Test-Path $pyExe)) {
            Remove-Item $rawJson -Force -ErrorAction SilentlyContinue
            $pyOut = & $pyExe $decodeScript $cropPng $rawJson "LDPlayer-3-$AccountName" $fullPng $utcStr 2>&1
            if ($LASTEXITCODE -eq 0 -and (Test-Path $rawJson)) {
                $rawContent = (Get-Content $rawJson -Raw).Trim()
                try {
                    $pj = $rawContent | ConvertFrom-Json
                    if ($pj.qr_text) { $txt = [string]$pj.qr_text }
                    elseif ($pj.qr_data) { $txt = [string]$pj.qr_data }
                    elseif ($pj.data) { $txt = [string]$pj.data }
                    elseif ($pj.payload) { $txt = [string]$pj.payload }
                    elseif ($pj.text) { $txt = [string]$pj.text }
                    elseif ($rawContent) { $txt = $rawContent }
                    if ($pj.captured_utc) { $capUtc = [string]$pj.captured_utc }
                } catch {
                    $txt = $rawContent
                }
            } else {
                Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Decoder exit=$LASTEXITCODE on try $try. Output: $($pyOut -join ' ')"
            }
        }

        if ($txt) {
            $capDt = $now
            try { $capDt = ([DateTimeOffset]::Parse($capUtc)).LocalDateTime } catch {}
            $locStr = $capDt.ToString("yyyy-MM-dd HH:mm:ss")

            $obj = [ordered]@{
                instance_index    = $InstanceIndex
                instance_name     = "LDPlayer-3"
                account_name      = $AccountName
                decoded_qr_string = $txt
                captured_at_local = $locStr
                captured_at_utc   = $capUtc
                captured_epoch_ms = [int64]([DateTimeOffset]$capDt).ToUnixTimeMilliseconds()
            }
            $localJson = Join-Path $workDir "qr_meta.json"
            $localHtml = Join-Path $workDir "index.html"
            $jsonText = ($obj | ConvertTo-Json -Depth 5)
            [System.IO.File]::WriteAllText($localJson, $jsonText, [System.Text.UTF8Encoding]::new($false))
            Write-IndexHtml -OutHtml $localHtml

            $tokenPath = "C:\qr-relay\.github_token"
            if (Test-Path $tokenPath) {
                $token = (Get-Content $tokenPath -Raw).Trim()
                if ($token) {
                    try {
                        $utf8 = [System.Text.UTF8Encoding]::new($false)
                        Publish-FileToGitHub -Token $token -Owner "calvinlamkw-cmyk" -Repo "qr-relay" -Branch $GitBranch -RepoPath "qr_meta.json" -Bytes $utf8.GetBytes($jsonText) -CommitMessage "Update ID 3 ($AccountName) qr_meta.json at $capUtc"
                        $htmlText = Get-Content $localHtml -Raw
                        Publish-FileToGitHub -Token $token -Owner "calvinlamkw-cmyk" -Repo "qr-relay" -Branch $GitBranch -RepoPath "index.html" -Bytes $utf8.GetBytes($htmlText) -CommitMessage "Update ID 3 ($AccountName) index.html at $capUtc"
                        Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Uploaded qr_meta.json & index.html to calvinlamkw-cmyk/qr-relay ($GitBranch)" -ForegroundColor Cyan
                    } catch {
                        Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] GitHub API upload failed: $($_.Exception.Message)"
                    }
                } else {
                    Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] C:\qr-relay\.github_token is empty."
                }
            } else {
                Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Token file not found at $tokenPath."
            }

            return $obj
        }

        Start-Sleep -Milliseconds 700
    }
    return $null
}

$first = $true
while ($true) {
    if (Ensure-InstanceHealthy) {
        $appOk = Ensure-GreenAppHealthy
        if ($appOk) {
            Dismiss-Popups
            $shown = Is-QrShown
            Open-Or-Refresh-Qr -AlreadyShown ($shown -and (-not $first))
            $res = Capture-Decode-Push
            if ($res) {
                Write-Host "[$(Get-Date -Format 'HH:mm:ss')] ID $InstanceIndex ($AccountName) OK at $($res.captured_at_local)" -ForegroundColor Green
            } else {
                Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Capture/decode did not return text this cycle (LDPlayer kept running)."
            }
        } else {
            Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Green app not active on ID $InstanceIndex."
        }
    } else {
        Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] ID $InstanceIndex unhealthy."
    }
    $first = $false
    if ($Once) { break }
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] Waiting ${RefreshIntervalSec}s..." -ForegroundColor DarkGray
    Start-Sleep -Seconds $RefreshIntervalSec
}