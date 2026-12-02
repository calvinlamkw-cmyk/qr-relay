Set-StrictMode -Version Latest

function Resolve-LdConsole {
    param([string]$Preferred = "D:\LDPlayer\LDPlayer9\ldconsole.exe")
    if ($Preferred -and (Test-Path $Preferred)) { return $Preferred }
    foreach ($cand in @(
        "D:\LDPlayer\LDPlayer9\ldconsole.exe",
        "C:\LDPlayer\LDPlayer9\ldconsole.exe",
        "D:\LDPlayer\ldconsole.exe",
        "C:\LDPlayer\ldconsole.exe"
    )) {
        if (Test-Path $cand) { return $cand }
    }
    throw "ldconsole.exe not found"
}

function Resolve-AdbExe {
    param([string]$Preferred = "C:\AndroidSdk\platform-tools\adb.exe", [string]$LdConsolePath = "")
    if ($Preferred -and (Test-Path $Preferred)) { return $Preferred }
    if ($LdConsolePath) {
        $ldDir = Split-Path -Parent $LdConsolePath
        $ldAdb = Join-Path $ldDir "adb.exe"
        if (Test-Path $ldAdb) { return $ldAdb }
    }
    foreach ($cand in @(
        "C:\AndroidSdk\platform-tools\adb.exe",
        "D:\LDPlayer\LDPlayer9\adb.exe",
        "C:\LDPlayer\LDPlayer9\adb.exe"
    )) {
        if (Test-Path $cand) { return $cand }
    }
    throw "adb.exe not found"
}

function Get-SerialForInstance {
    param([int]$InstanceId)
    $port = 5555 + ($InstanceId * 2)
    return "127.0.0.1:$port"
}

function Test-InstanceRunning {
    param([string]$LdConsole, [int]$InstanceId)
    $out = (& $LdConsole isrunning --index $InstanceId 2>$null | Out-String).Trim().ToLower()
    return ($out -eq "running")
}

function Ensure-AdbConnected {
    param([string]$AdbExe, [string]$Serial, [int]$Retries = 4)
    for ($i = 1; $i -le $Retries; $i++) {
        & $AdbExe connect $Serial 2>$null | Out-Null
        $state = ((& $AdbExe -s $Serial get-state 2>$null | Out-String).Trim().ToLower())
        if ($state -eq "device") { return $true }
        Start-Sleep -Milliseconds 800
    }
    return $false
}

function Test-InstanceBooted {
    param([string]$LdConsole, [string]$AdbExe, [int]$InstanceId, [string]$Serial)
    if (-not (Test-InstanceRunning -LdConsole $LdConsole -InstanceId $InstanceId)) { return $false }
    if (-not (Ensure-AdbConnected -AdbExe $AdbExe -Serial $Serial -Retries 3)) { return $false }
    $boot = ((& $AdbExe -s $Serial shell getprop sys.boot_completed 2>$null | Out-String).Trim())
    if ($boot -eq "1") { return $true }
    $pmReady = ((& $AdbExe -s $Serial shell "pm path android" 2>$null | Out-String).Trim())
    return ($pmReady -match "package:")
}

function Get-ForegroundFocus {
    param([string]$AdbExe, [string]$Serial)
    if (-not (Ensure-AdbConnected -AdbExe $AdbExe -Serial $Serial -Retries 3)) { return "" }
    $winLines = ((& $AdbExe -s $Serial shell "dumpsys window windows 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp'" 2>$null | Out-String).Trim())
    $actLines = ((& $AdbExe -s $Serial shell "dumpsys activity activities 2>/dev/null | grep -E 'mResumedActivity|topResumedActivity'" 2>$null | Out-String).Trim())
    $combined = @($winLines, $actLines) | Where-Object { $_ }
    return (($combined -join " | ").Trim())
}

function Test-GreenAppFocused {
    param([string]$AdbExe, [string]$Serial, [string]$PackageName = "hk.gov.epd.green")
    $focus = Get-ForegroundFocus -AdbExe $AdbExe -Serial $Serial
    if (-not $focus) { return $false }
    return ($focus -match [regex]::Escape($PackageName))
}

function Ensure-Stage1InstanceAndGreenFocus {
    param(
        [int]$InstanceId = 3,
        [string]$PackageName = "hk.gov.epd.green",
        [int]$BootTimeoutSec = 90,
        [int]$AppTimeoutSec = 25,
        [string]$LdConsolePath = "",
        [string]$AdbPath = ""
    )

    $ld = Resolve-LdConsole -Preferred $LdConsolePath
    $adb = Resolve-AdbExe -Preferred $AdbPath -LdConsolePath $ld
    $serial = Get-SerialForInstance -InstanceId $InstanceId

    $result = [ordered]@{
        stage           = 1
        instance_id     = $InstanceId
        serial          = $serial
        package_name    = $PackageName
        ldplayer_booted = $false
        skipped_boot    = $false
        skipped_launch  = $false
        green_focused   = $false
        focus_dump      = ""
        detail          = ""
    }

    if (Test-InstanceBooted -LdConsole $ld -AdbExe $adb -InstanceId $InstanceId -Serial $serial) {
        $result.ldplayer_booted = $true
        $result.skipped_boot = $true
    } else {
        if (-not (Test-InstanceRunning -LdConsole $ld -InstanceId $InstanceId)) {
            & $ld launch --index $InstanceId 2>$null | Out-Null
        }
        $deadline = (Get-Date).AddSeconds($BootTimeoutSec)
        while ((Get-Date) -lt $deadline) {
            if (Test-InstanceBooted -LdConsole $ld -AdbExe $adb -InstanceId $InstanceId -Serial $serial) {
                $result.ldplayer_booted = $true
                break
            }
            Start-Sleep -Seconds 2
        }
        if (-not $result.ldplayer_booted) {
            $result.detail = "Instance ID $InstanceId did not finish booting within ${BootTimeoutSec}s"
            return [pscustomobject]$result
        }
        Start-Sleep -Seconds 3
    }

    if (Test-GreenAppFocused -AdbExe $adb -Serial $serial -PackageName $PackageName) {
        $result.green_focused = $true
        $result.skipped_launch = $true
        $result.focus_dump = Get-ForegroundFocus -AdbExe $adb -Serial $serial
        $result.detail = "Instance booted and $PackageName already focused"
        return [pscustomobject]$result
    }

    for ($attempt = 1; $attempt -le 2; $attempt++) {
        & $ld runapp --index $InstanceId --packagename $PackageName 2>$null | Out-Null
        $appDeadline = (Get-Date).AddSeconds($AppTimeoutSec)
        while ((Get-Date) -lt $appDeadline) {
            if (Test-GreenAppFocused -AdbExe $adb -Serial $serial -PackageName $PackageName) {
                $result.green_focused = $true
                break
            }
            Start-Sleep -Seconds 2
        }
        if ($result.green_focused) { break }
        Start-Sleep -Seconds 2
    }

    $result.focus_dump = Get-ForegroundFocus -AdbExe $adb -Serial $serial
    if ($result.green_focused) {
        $result.detail = "Instance booted and $PackageName verified in foreground"
    } else {
        $result.detail = "Instance booted, but $PackageName not in foreground. Focus: $($result.focus_dump)"
    }
    return [pscustomobject]$result
}