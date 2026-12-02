param(
    [string]$Owner = "calvinlamkw-cmyk",
    [string]$Repo = "qr-relay",
    [string]$Branch = "main",
    [string]$TokenPath = "C:\qr-relay\.github_token",
    [string]$PackageName = "hk.gov.epd.green",
    [int]$PollSeconds = 4,
    [int]$BootTimeoutSec = 120
)
$ErrorActionPreference = "Continue"
$ldConsole = @("D:\LDPlayer\LDPlayer9\ldconsole.exe","C:\LDPlayer\LDPlayer9\ldconsole.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
$adbExe = @("C:\AndroidSdk\platform-tools\adb.exe",(Join-Path (Split-Path $ldConsole -Parent) "adb.exe")) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
$flowPath = "C:\qr-relay\qr_flow.json"

function Get-Token {
    if (-not (Test-Path $TokenPath)) { throw "Token file not found: $TokenPath" }
    $t = (Get-Content $TokenPath -Raw).Trim()
    if (-not $t) { throw "Token file is empty: $TokenPath" }
    return $t
}
function Get-Headers {
    param([string]$Token)
    return @{ "Authorization" = "Bearer $Token"; "Accept" = "application/vnd.github+json"; "X-GitHub-Api-Version" = "2022-11-28"; "User-Agent" = "qr-relay-remote-agent" }
}
function Read-RepoJson {
    param([string]$RepoPath, [string]$Token)
    $uri = "https://api.github.com/repos/$Owner/$Repo/contents/$RepoPath`?ref=$Branch"
    try {
        $res = Invoke-RestMethod -Method Get -Uri $uri -Headers (Get-Headers $Token) -ErrorAction Stop
        if (-not $res.content) { return $null }
        $cleanB64 = ($res.content -replace "\s+", "")
        $txt = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($cleanB64))
        return @{ obj = ($txt | ConvertFrom-Json); sha = $res.sha }
    } catch { return $null }
}
function Write-RepoJson {
    param([string]$RepoPath, [string]$JsonText, [string]$CommitMsg, [string]$Token)
    $uri = "https://api.github.com/repos/$Owner/$Repo/contents/$RepoPath"
    $hdr = Get-Headers $Token
    $sha = $null
    try { $ex = Invoke-RestMethod -Method Get -Uri ($uri + "?ref=$Branch") -Headers $hdr -ErrorAction Stop; $sha = $ex.sha } catch {}
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($JsonText)
    $body = @{ message = $CommitMsg; content = [System.Convert]::ToBase64String($bytes); branch = $Branch }
    if ($sha) { $body["sha"] = $sha }
    [void](Invoke-RestMethod -Method Put -Uri $uri -Headers $hdr -ContentType "application/json; charset=utf-8" -Body ($body | ConvertTo-Json -Depth 5) -ErrorAction Stop)
}
function Push-Status {
    param([string]$CmdId, [int]$InstanceId, [string]$AccountName, [string]$Action, [string]$State, [string]$Message, [string]$Token)
    $now = Get-Date
    $st = [ordered]@{
        command_id     = $CmdId
        instance_index = $InstanceId
        account_name   = $AccountName
        action         = $Action
        state          = $State
        message        = $Message
        updated_local  = $now.ToString("yyyy-MM-dd HH:mm:ss")
        updated_utc    = $now.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
    }
    $txt = $st | ConvertTo-Json -Depth 5
    Set-Content -Path "C:\qr-relay\cache\agent\qr_status.json" -Value $txt -Encoding UTF8
    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] [$State] ID $InstanceId ($AccountName) - $Message"
    try { Write-RepoJson -RepoPath "qr_status.json" -JsonText $txt -CommitMsg "Status ($State): ID $InstanceId $Action" -Token $Token } catch {}
}
function Get-SerialForId { param([int]$Id) return ("127.0.0.1:" + (5555 + ($Id * 2))) }

function Test-InstanceBooted {
    param([int]$Id, [string]$Serial)
    $run = (((& $ldConsole isrunning --index $Id 2>$null | Out-String).Trim()) -eq "running")
    if (-not $run) { return $false }
    & $adbExe connect $Serial 2>$null | Out-Null
    $boot = ((& $adbExe -s $Serial shell getprop sys.boot_completed 2>$null | Out-String).Trim())
    return ($boot -eq "1")
}
function Test-AppFocused {
    param([string]$Serial)
    $pidNow = ((& $adbExe -s $Serial shell "pidof $PackageName" 2>$null | Out-String).Trim())
    $focus  = ((& $adbExe -s $Serial shell "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim())
    return ($pidNow -and ($focus -match [regex]::Escape($PackageName)))
}
function Dismiss-OverlayIfAny {
param([string]$Serial)
$rx = "(\u95dc\u9589\u4e26\u7121\u9700\u518d\u63d0\u793a|\u95dc\u9589|\u78ba\u5b9a|\u77e5\u9053\u4e86|\u7565\u904e|^DENY$|^ALLOW$|Close|Dismiss|Skip|OK|Got it|\u00d7|^X$)"
$sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
$w = 540; $h = 960
if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }

for ($pass = 1; $pass -le 4; $pass++) {
    & $adbExe -s $Serial shell uiautomator dump /sdcard/rem_ui.xml 2>$null | Out-Null
    $xml = (& $adbExe -s $Serial shell cat /sdcard/rem_ui.xml 2>$null | Out-String)
    & $adbExe -s $Serial shell rm -f /sdcard/rem_ui.xml 2>$null | Out-Null
    if (-not $xml -or ($xml -notmatch "<hierarchy")) { break }

    $closedThisPass = $false
    try {
        [xml]$doc = $xml
        foreach ($n in $doc.SelectNodes("//node")) {
            $lbl = (($n.GetAttribute("text") + " " + $n.GetAttribute("content-desc") + " " + $n.GetAttribute("resource-id"))).Trim()
            if ($lbl -match $rx -and $n.GetAttribute("bounds") -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                $x1 = [int]$matches[1]; $y1 = [int]$matches[2]; $x2 = [int]$matches[3]; $y2 = [int]$matches[4]
                if (($x2 - $x1) -gt 0 -and ($y2 - $y1) -gt 0 -and (($x2 - $x1) -lt ($w * 0.6)) -and (($y2 - $y1) -lt ($h * 0.3))) {
                    $cx = [int](($x1 + $x2) / 2)
                    $cy = [int](($y1 + $y2) / 2)
                    & $adbExe -s $Serial shell input tap $cx $cy 2>$null | Out-Null
                    Start-Sleep -Milliseconds 500
                    $closedThisPass = $true
                    break
                }
            }
        }

        if (-not $closedThisPass) {
            $hasAdOrDialog = ($xml -match "ad_|\bbanner\b|interstitial|popup|dialog|AlertDialog|WebView|\u5099\u8a3b")
            if ($hasAdOrDialog) {
                foreach ($n in $doc.SelectNodes("//node")) {
                    if ($n.GetAttribute("bounds") -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                        $x1 = [int]$matches[1]; $y1 = [int]$matches[2]; $x2 = [int]$matches[3]; $y2 = [int]$matches[4]
                        $bw = $x2 - $x1; $bh = $y2 - $y1
                        if ($bw -gt ($w * 0.55) -and $bh -gt ($h * 0.25) -and $bh -lt ($h * 0.85)) {
                            $tapX = [int]($x2 - ($bw * 0.08))
                            $tapY = [int]($y1 + ($bh * 0.07))
                            & $adbExe -s $Serial shell input tap $tapX $tapY 2>$null | Out-Null
                            Start-Sleep -Milliseconds 500
                            $closedThisPass = $true
                            break
                        }
                    }
                }
            }
        }
    } catch {}

    if (-not $closedThisPass) { break }
}
}

function Dismiss-OverlayIfAny {
    param([string]$Serial)
    $rx = "(\u95dc\u9589\u4e26\u7121\u9700\u518d\u63d0\u793a|\u95dc\u9589|\u78ba\u5b9a|\u77e5\u9053\u4e86|\u7565\u904e|^DENY$|^ALLOW$|Close|Dismiss|Skip|OK|Got it|\u00d7|^X$)"
    $sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
    $w = 540; $h = 960
    if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }

    for ($pass = 1; $pass -le 4; $pass++) {
        & $adbExe -s $Serial shell uiautomator dump /sdcard/rem_ui.xml 2>$null | Out-Null
        $xml = (& $adbExe -s $Serial shell cat /sdcard/rem_ui.xml 2>$null | Out-String)
        & $adbExe -s $Serial shell rm -f /sdcard/rem_ui.xml 2>$null | Out-Null
        if (-not $xml -or ($xml -notmatch "<hierarchy")) { break }

        $closedThisPass = $false
        try {
            [xml]$doc = $xml
            foreach ($n in $doc.SelectNodes("//node")) {
                $lbl = (($n.GetAttribute("text") + " " + $n.GetAttribute("content-desc") + " " + $n.GetAttribute("resource-id"))).Trim()
                if ($lbl -match $rx -and $n.GetAttribute("bounds") -match "\[(\d+),(\d+)\]\[(\d+),(\d+)\]") {
                    $x1 = [int]$matches[1]; $y1 = [int]$matches[2]; $x2 = [int]$matches[3]; $y2 = [int]$matches[4]
                    if (($x2 - $x1) -gt 0 -and ($y2 - $y1) -gt 0 -and (($x2 - $x1) -lt ($w * 0.6)) -and (($y2 - $y1) -lt ($h * 0.3))) {
                        $cx = [int](($x1 + $x2) / 2)
                        $cy = [int](($y1 + $y2) / 2)
                        & $adbExe -s $Serial shell input tap $cx $cy 2>$null | Out-Null
                        Start-Sleep -Milliseconds 500
                        $closedThisPass = $true
                        break
                    }
                }
            }
        } catch {}
        if (-not $closedThisPass) { break }
    }
}

function Get-UiXml {
    param([string]$Serial)
    & $adbExe -s $Serial shell uiautomator dump /sdcard/rem_state.xml 2>$null | Out-Null
    $xml = (& $adbExe -s $Serial shell cat /sdcard/rem_state.xml 2>$null | Out-String)
    & $adbExe -s $Serial shell rm -f /sdcard/rem_state.xml 2>$null | Out-Null
    if ($xml -match "<hierarchy") { return $xml }
    return ""
}

function Get-ScreenStateSummary {
    param([string]$Serial)
    $xml = Get-UiXml -Serial $Serial
    if (-not $xml) { return @{ qr_open = $false; label = "ui_dump_empty"; xml = "" } }
    $qrOpen = ($xml -match "\u6383\u4e00\u6383\u8cfa\u53d6\u7a4d\u5206|\u79d2\u5f8c\u81ea\u52d5\u5237\u65b0|\u7da0\u7da0\u8cde\u6703\u54e1\u7de8\u865f")
    $lbl = if ($qrOpen) { "qr_code_page_open" }
           elseif ($xml -match "\u5730\u65b9\u641c\u5c0b|\u56de\u6536\u7269\u985e\u578b|\u56db\u5f0f\u56de\u6536") { "recycle_search_filter_page" }
           elseif ($xml -match "\u56de\u6536\u9ede") { "recycle_points_page" }
           elseif ($xml -match "\u6b61\u8fce\u56de\u4f86|\u9996\u9801") { "home_page" }
           else { "green_app_other_page" }
    return @{ qr_open = $qrOpen; label = $lbl; xml = $xml }
}

$script:LearnedQrFlow = $null

function Get-ScreenTexts {
    param([string]$Serial)
    & $adbExe -s $Serial shell uiautomator dump /sdcard/rem_qr.xml 2>$null | Out-Null
    $xml = (& $adbExe -s $Serial shell cat /sdcard/rem_qr.xml 2>$null | Out-String)
    & $adbExe -s $Serial shell rm -f /sdcard/rem_qr.xml 2>$null | Out-Null
    if (-not $xml -or ($xml -notmatch "<hierarchy")) { return @{ xml = ""; texts = @() } }
    $list = New-Object System.Collections.Generic.List[string]
    try {
        [xml]$doc = $xml
        foreach ($n in $doc.SelectNodes("//node")) {
            foreach ($attr in @("text", "content-desc")) {
                $v = ([string]$n.GetAttribute($attr)).Trim()
                if ($v) { [void]$list.Add($v) }
            }
        }
    } catch {}
    return @{ xml = $xml; texts = ($list.ToArray()) }
}

function Test-QrModalOpen {
    param([string]$Serial, [string]$Xml = "")
    if (-not $Xml) {
        $snap = Get-ScreenTexts -Serial $Serial
        $Xml = $snap.xml
    }
    if (-not $Xml -or ($Xml -notmatch "<hierarchy")) { return $false }
    return ($Xml -match "\u6383\u4e00\u6383\u8cfa\u53d6\u7a4d\u5206|\u79d2\u5f8c\u81ea\u52d5\u5237\u65b0|\u7da0\u7da0\u8cde\u6703\u54e1\u7de8\u865f")
}

function Get-LearnedQrFlow {
    param([int]$W, [int]$H)
    if ($script:LearnedQrFlow -and $script:LearnedQrFlow.trigger_x -gt 0 -and $script:LearnedQrFlow.recycle_x -gt 0) {
        return @{
            tx = [int]$script:LearnedQrFlow.trigger_x
            ty = [int]$script:LearnedQrFlow.trigger_y
            rx = [int]$script:LearnedQrFlow.recycle_x
            ry = [int]$script:LearnedQrFlow.recycle_y
            src = "learned_memory"
        }
    }
    if (Test-Path $flowPath) {
        try {
            $fl = Get-Content $flowPath -Raw | ConvertFrom-Json
            if ($fl.open_qr_sheet -and $fl.reopen_qr -and [int]$fl.open_qr_sheet.x -gt 0 -and [int]$fl.reopen_qr.x -gt 0) {
                $pair = @{
                    tx = [int]$fl.open_qr_sheet.x
                    ty = [int]$fl.open_qr_sheet.y
                    rx = [int]$fl.reopen_qr.x
                    ry = [int]$fl.reopen_qr.y
                    src = "qr_flow.json"
                }
                $script:LearnedQrFlow = @{
                    trigger_x = $pair.tx; trigger_y = $pair.ty
                    recycle_x = $pair.rx; recycle_y = $pair.ry
                }
                return $pair
            }
        } catch {}
    }
    return $null
}

function Save-LearnedQrFlow {
    param([int]$TriggerX, [int]$TriggerY, [int]$RecycleX, [int]$RecycleY)
    $script:LearnedQrFlow = @{
        trigger_x = $TriggerX
        trigger_y = $TriggerY
        recycle_x = $RecycleX
        recycle_y = $RecycleY
    }
    try {
        $obj = @{
            open_qr_sheet = @{ x = $TriggerX; y = $TriggerY }
            reopen_qr     = @{ x = $RecycleX; y = $RecycleY }
            updated_at    = (Get-Date).ToString("s")
        }
        [System.IO.File]::WriteAllText($flowPath, ($obj | ConvertTo-Json -Depth 3), [System.Text.UTF8Encoding]::new($false))
    } catch {}
}

function Get-FallbackQrFlowPairs {
    param([int]$W, [int]$H)
    $sx = $W / 540.0
    $sy = $H / 960.0
    return @(
        @{ tx = [int][math]::Round(475 * $sx); ty = [int][math]::Round(269 * $sy); rx = [int][math]::Round(90  * $sx); ry = [int][math]::Round(607 * $sy); src = "default_1" },
        @{ tx = [int][math]::Round(475 * $sx); ty = [int][math]::Round(269 * $sy); rx = [int][math]::Round(135 * $sx); ry = [int][math]::Round(760 * $sy); src = "default_2" },
        @{ tx = [int][math]::Round(456 * $sx); ty = [int][math]::Round(302 * $sy); rx = [int][math]::Round(90  * $sx); ry = [int][math]::Round(607 * $sy); src = "default_3" },
        @{ tx = [int][math]::Round(456 * $sx); ty = [int][math]::Round(302 * $sy); rx = [int][math]::Round(135 * $sx); ry = [int][math]::Round(760 * $sy); src = "default_4" }
    )
}

function Test-QrModalOpen {
    param([string]$Serial, [string]$Xml = "")
    if (-not $Xml) {
        & $adbExe -s $Serial shell uiautomator dump /sdcard/rem_chk.xml 2>$null | Out-Null
        $Xml = (& $adbExe -s $Serial shell cat /sdcard/rem_chk.xml 2>$null | Out-String)
        & $adbExe -s $Serial shell rm -f /sdcard/rem_chk.xml 2>$null | Out-Null
    }
    if (-not $Xml -or ($Xml -notmatch "<hierarchy")) { return $false }
    return ($Xml -match "(\u6383\u4e00\u6383\u8cfa\u53d6\u7a4d\u5206|\u6383\u4e00\u6383\u8cfa\u53d6\u7a4d\u4efd|\u79d2\u5f8c\u81ea\u52d5\u5237\u65b0|\u79d2\u540e\u81ea\u52a8\u5237\u65b0|\u7da0\u7da0\u8cde\u6703\u54e1\u7de8\u865f|\u7eff\u7eff\u8d4f\u4f1a\u5458\u7f16\u53f7)")
}

function Invoke-QrTapPair {
    param([string]$Serial, $Pair)
    & $adbExe -s $Serial shell input tap $Pair.tx $Pair.ty 2>$null | Out-Null
    Start-Sleep -Milliseconds 350
    if (Test-QrModalOpen -Serial $Serial) { return $true }

    & $adbExe -s $Serial shell input tap $Pair.rx $Pair.ry 2>$null | Out-Null
    Start-Sleep -Milliseconds 650
    Dismiss-OverlayIfAny -Serial $Serial
    return (Test-QrModalOpen -Serial $Serial)
}

function Reset-ToHomeIfStrayed {
    param([string]$Serial, [int]$W, [int]$H)
    $snap = Get-ScreenTexts -Serial $Serial
    if ($snap.xml -match "(\u5730\u65b9\u641c\u5c0b|\u56de\u6536\u7269\u985e\u578b|\u56db\u5f0f\u56de\u6536|\u7a4d\u5206\u514c\u63db|\u79ef\u5206\u5151\u6362|\u56de\u6536\u70b9|\u56de\u6536\u9ede)") {
        & $adbExe -s $Serial shell input keyevent 4 2>$null | Out-Null
        Start-Sleep -Milliseconds 500
        $homeX = [int][math]::Round(54  * ($W / 540.0))
        $homeY = [int][math]::Round(915 * ($H / 960.0))
        & $adbExe -s $Serial shell input tap $homeX $homeY 2>$null | Out-Null
        Start-Sleep -Milliseconds 450
        Dismiss-OverlayIfAny -Serial $Serial
        return $true
    }
    return $false
}

function Invoke-OpenQrIfNeeded {
    param([string]$Serial)

    if (Test-QrModalOpen -Serial $Serial) {
        return @{ ok = $true; mode = "already_open"; detail = "QR modal already open" }
    }

    $sz = (& $adbExe -s $Serial shell wm size 2>$null | Out-String).Trim()
    $w = 540; $h = 960
    if ($sz -match "(\d+)x(\d+)") { $w = [int]$matches[1]; $h = [int]$matches[2] }

    [void](Reset-ToHomeIfStrayed -Serial $Serial -W $w -H $h)
    if (Test-QrModalOpen -Serial $Serial) {
        return @{ ok = $true; mode = "opened"; detail = "QR modal visible after returning to home" }
    }

    # 1) Use learned flow first if available
    $learned = Get-LearnedQrFlow -W $w -H $h
    if ($learned) {
        if (Invoke-QrTapPair -Serial $Serial -Pair $learned) {
            return @{ ok = $true; mode = "opened"; detail = "QR opened via learned flow ($($learned.tx),$($learned.ty)) -> ($($learned.rx),$($learned.ry)) [$($learned.src)]" }
        }
        [void](Reset-ToHomeIfStrayed -Serial $Serial -W $w -H $h)
    }

    # 2) Otherwise test up to 4 candidate pairs and stop on first match
    $fallbacks = Get-FallbackQrFlowPairs -W $w -H $h
    foreach ($pair in $fallbacks) {
        if (Test-QrModalOpen -Serial $Serial) {
            return @{ ok = $true; mode = "opened"; detail = "QR modal already open" }
        }
        if (Invoke-QrTapPair -Serial $Serial -Pair $pair) {
            Save-LearnedQrFlow -TriggerX $pair.tx -TriggerY $pair.ty -RecycleX $pair.rx -RecycleY $pair.ry
            return @{ ok = $true; mode = "opened"; detail = "Learned & opened QR via ($($pair.tx),$($pair.ty)) -> ($($pair.rx),$($pair.ry)) [$($pair.src)]" }
        }
        if (Reset-ToHomeIfStrayed -Serial $Serial -W $w -H $h) {
            if (Test-QrModalOpen -Serial $Serial) {
                return @{ ok = $true; mode = "opened"; detail = "QR modal open after home reset" }
            }
        }
    }

    $snapEnd = Get-ScreenTexts -Serial $Serial
    $sample = (($snapEnd.texts | Select-Object -First 6) -join " | ")
    if (-not $sample) { $sample = "no text nodes" }
    return @{
        ok = $false
        mode = "not_opened"
        detail = "QR modal NOT shown. Visible text: $sample"
    }
}
function Handle-Command {
    param($Cmd, [string]$Token)
    $cmdId = [string]$Cmd.command_id
    $id    = [int]$Cmd.instance_index
    $acct  = if ($Cmd.account_name) { [string]$Cmd.account_name } else { "ID $id" }
    $act   = ([string]$Cmd.action).ToLower()
    $ser   = Get-SerialForId -Id $id

    if ($act -eq "launch") {
        Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "running" -Message "Checking LDPlayer ID $id ($acct)..." -Token $Token
        $freshBoot = $false
        if (Test-InstanceBooted -Id $id -Serial $ser) {
            Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "running" -Message "LDPlayer ID $id already running (skipped launch)." -Token $Token
        } else {
            $freshBoot = $true
            Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "running" -Message "Launching LDPlayer ID $id..." -Token $Token
            & $ldConsole launch --index $id 2>$null | Out-Null
            $dl = (Get-Date).AddSeconds($BootTimeoutSec)
            $ok = $false
            while ((Get-Date) -lt $dl) {
                if (Test-InstanceBooted -Id $id -Serial $ser) { $ok = $true; break }
                Start-Sleep -Seconds 2
            }
            if (-not $ok) {
                Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "error" -Message "LDPlayer ID $id did not finish booting within ${BootTimeoutSec}s." -Token $Token
                return
            }
            Start-Sleep -Seconds 4
        }

        if (Test-AppFocused -Serial $ser) {
            Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "running" -Message "Green app already focused on ID $id (skipped app launch)." -Token $Token
        } else {
            Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "running" -Message "Launching green app on ID $id..." -Token $Token
            & $ldConsole runapp --index $id --packagename $PackageName 2>$null | Out-Null
            $appOk = Wait-ForAppFocused -Serial $ser -TimeoutSec 18
            if (-not $appOk) {
                # Retry runapp once after package manager settles
                Start-Sleep -Seconds 3
                & $ldConsole runapp --index $id --packagename $PackageName 2>$null | Out-Null
                $appOk = Wait-ForAppFocused -Serial $ser -TimeoutSec 15
            }
            if (-not $appOk) {
                $focusNow = ((& $adbExe -s $ser shell "dumpsys window windows | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim())
                Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "error" -Message "Green app did NOT open on ID $id ($acct). Current focus: $focusNow" -Token $Token
                return
            }
        }

        Start-Sleep -Seconds 2
        Dismiss-OverlayIfAny -Serial $ser
        Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "running" -Message "Green app open on ID $id. Opening QR code page..." -Token $Token

        $qrRes = Invoke-OpenQrIfNeeded -Serial $ser
        if ($qrRes.ok) {
            $msg = if ($qrRes.mode -eq "already_open") {
                "QR code page is open on ID $id ($acct) [already open]."
            } else {
                "QR code page is open on ID $id ($acct) [$($qrRes.detail)]."
            }
            Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "completed" -Message $msg -Token $Token
        } else {
            Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "error" -Message "Green app opened on ID $id ($acct), but QR page NOT open: $($qrRes.detail)" -Token $Token
        }
    }
    elseif ($act -eq "close") {
        Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "running" -Message "Closing LDPlayer ID $id..." -Token $Token
        $wasRun = (((& $ldConsole isrunning --index $id 2>$null | Out-String).Trim()) -eq "running")
        if (-not $wasRun) {
            Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "completed" -Message "LDPlayer ID $id was already closed." -Token $Token
            return
        }
        & $ldConsole quit --index $id 2>$null | Out-Null
        Start-Sleep -Seconds 3
        $still = (((& $ldConsole isrunning --index $id 2>$null | Out-String).Trim()) -eq "running")
        if ($still) {
            Get-Process -Name "dnplayer","Ld9BoxHeadless" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 2
            $still = (((& $ldConsole isrunning --index $id 2>$null | Out-String).Trim()) -eq "running")
        }
        if ($still) {
            Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "error" -Message "Failed to close LDPlayer ID $id cleanly." -Token $Token
        } else {
            Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "completed" -Message "LDPlayer ID $id ($acct) closed successfully." -Token $Token
        }
    }
    else {
        Push-Status -CmdId $cmdId -InstanceId $id -AccountName $acct -Action $act -State "error" -Message "Unsupported action: $act" -Token $Token
    }
}
$lastHandledId = ""
$lastHeartbeat = [DateTime]::MinValue
try {
    $initTok = Get-Token
    Push-Status -CmdId "startup" -InstanceId 3 -AccountName "Henry" -Action "heartbeat" -State "listening" -Message "Remote control agent online and waiting for commands." -Token $initTok
    $lastHeartbeat = Get-Date
} catch {
    Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Startup heartbeat error: $($_.Exception.Message)"
}
Write-Host "Remote control agent started for $Owner/$Repo ($Branch)..."
while ($true) {
    try {
        $tok = Get-Token
        $entry = Read-RepoJson -RepoPath "qr_command.json" -Token $tok
        if ($entry -and $entry.obj -and $entry.obj.command_id) {
            $cid = [string]$entry.obj.command_id
            $st  = ([string]$entry.obj.status).ToLower()
            if ($st -eq "pending" -and $cid -ne $lastHandledId) {
                $lastHandledId = $cid
                $doneCmd = [ordered]@{
                    command_id     = $cid
                    instance_index = [int]$entry.obj.instance_index
                    account_name   = [string]$entry.obj.account_name
                    action         = [string]$entry.obj.action
                    status         = "processing"
                    requested_at   = [string]$entry.obj.requested_at
                }
                Write-RepoJson -RepoPath "qr_command.json" -JsonText ($doneCmd | ConvertTo-Json -Depth 4) -CommitMsg "Claim command $cid" -Token $tok
                Handle-Command -Cmd $entry.obj -Token $tok
                $doneCmd["status"] = "handled"
                Write-RepoJson -RepoPath "qr_command.json" -JsonText ($doneCmd | ConvertTo-Json -Depth 4) -CommitMsg "Complete command $cid" -Token $tok
            }
        }
    } catch {
        Write-Warning "[$(Get-Date -Format 'HH:mm:ss')] Agent poll error: $($_.Exception.Message)"
    }
    Start-Sleep -Seconds $PollSeconds
}
