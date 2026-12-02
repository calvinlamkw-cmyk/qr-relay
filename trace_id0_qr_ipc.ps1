param(
[string]$PackageName = "hk.gov.epd.green",
[string]$Serial = "127.0.0.1:5555",
[int]$PollMs = 1000
)

$ErrorActionPreference = "Continue"
$logPath = "C:\qr-relay\cache\id0_qr_trace.jsonl"

$adbExe = @(
"C:\AndroidSdk\platform-tools\adb.exe",
"D:\LDPlayer\LDPlayer9\adb.exe",
"C:\LDPlayer\LDPlayer9\adb.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1

if (-not $adbExe) {
$ld = Get-ChildItem -Path @("C:\LDPlayer", "D:\LDPlayer") -Filter "adb.exe" -Recurse -Depth 3 -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty FullName -First 1
$adbExe = $ld
}
if (-not $adbExe) { Write-Error "adb.exe not found."; exit 1 }

function Write-TraceEvent {
param(
    [string]$Direction,   # "app_to_host" (request) | "host_to_app" (response)
    [string]$Channel,     # "logcat" | "host_socket" | "app_lifecycle"
    [string]$Summary,
    [string]$Raw = ""
)
$entry = [ordered]@{
    ts_utc    = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ")
    ts_local  = (Get-Date).ToString("HH:mm:ss.fff")
    instance  = "id_0"
    serial    = $Serial
    direction = $Direction
    channel   = $Channel
    summary   = $Summary
    raw       = $Raw
}
($entry | ConvertTo-Json -Compress) | Add-Content -Path $logPath -Encoding UTF8
$color = if ($Direction -eq "app_to_host") { "Cyan" } else { "Yellow" }
Write-Host "[$($entry.ts_local)] [$Direction | $Channel] $Summary" -ForegroundColor $color
}

& $adbExe connect $Serial 2>$null | Out-Null
$appPid = (& $adbExe -s $Serial shell "pidof $PackageName" 2>$null | Out-String).Trim()

Write-Host "Tracking ID 0 ($Serial) for $PackageName (PID: $appPid) -> $logPath" -ForegroundColor Green
Write-Host "Press Ctrl+C to stop." -ForegroundColor DarkGray

# Start streaming logcat filtered to app PID and QR/refresh/network/HTTP tags
$logcatFilter = if ($appPid) { "--pid=$appPid" } else { "*:V" }
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $adbExe
$psi.Arguments = "-s $Serial logcat -v time $logcatFilter"
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true

$proc = New-Object System.Diagnostics.Process
$proc.StartInfo = $psi
[void]$proc.Start()

$seenConns = @{}
$lastPid = $appPid

try {
while (-not $proc.HasExited) {
    # Drain available logcat lines without blocking poll loop
    while (-not $proc.StandardOutput.EndOfStream) {
        # Peek/read line if available
        $line = $proc.StandardOutput.ReadLine()
        if ($null -eq $line) { break }

        if ($line -match "qr|refresh|code|token|http|https|socket|dns|okhttp|flutter|dart|post|get|response|200|500|error|timeout") {
            $dir = if ($line -match "response|recv|<-|200|onResponse|body|decoded") { "host_to_app" } else { "app_to_host" }
            $shortLine = if ($line.Length -gt 240) { $line.Substring(0, 240) + "..." } else { $line }
            Write-TraceEvent -Direction $dir -Channel "logcat" -Summary $shortLine -Raw $line
        }
        if ($proc.StandardOutput.Peek() -lt 0) { break }
    }

    # Monitor host-side TCP connections involving LDPlayer/ADB processes
    $emuPids = @(Get-Process -Name "dnplayer","Ld9BoxHeadless","adb" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
    if ($emuPids.Count -gt 0) {
        $conns = Get-NetTCPConnection -ErrorAction SilentlyContinue | Where-Object {
            $emuPids -contains $_.OwningProcess -and $_.RemoteAddress -notmatch "^(0\.0\.0\.0|127\.0\.0\.1|::1)$"
        }
        foreach ($c in $conns) {
            $key = "$($c.LocalAddress):$($c.LocalPort)->$($c.RemoteAddress):$($c.RemotePort):$($c.State)"
            if (-not $seenConns.ContainsKey($key)) {
                $seenConns[$key] = Get-Date
                Write-TraceEvent -Direction "app_to_host" -Channel "host_socket" -Summary "Outbound TCP $($c.RemoteAddress):$($c.RemotePort) ($($c.State), PID $($c.OwningProcess))" -Raw $key
            }
        }
    }

    # Check if app PID changed (e.g. restart/refresh cycle)
    $curPid = (& $adbExe -s $Serial shell "pidof $PackageName" 2>$null | Out-String).Trim()
    if ($curPid -and ($curPid -ne $lastPid)) {
        Write-TraceEvent -Direction "host_to_app" -Channel "app_lifecycle" -Summary "$PackageName active PID changed: '$lastPid' -> '$curPid'" -Raw "pid=$curPid"
        $lastPid = $curPid
    }

    Start-Sleep -Milliseconds $PollMs
}
} finally {
if ($proc -and (-not $proc.HasExited)) {
    try { $proc.Kill() } catch {}
}
$proc.Dispose()
}
