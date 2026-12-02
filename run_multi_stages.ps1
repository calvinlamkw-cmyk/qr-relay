$ErrorActionPreference = "Continue"
$workDir   = "C:\qr-relay"
$cfgPath   = "$workDir\accounts.json"
$multiJson = "$workDir\qr_decoded_multi.json"
$decJson   = "$workDir\qr_decoded.json"
$runAll = "$workDir\run_single_account.ps1"

# Locate adb.exe
$adbExe = $null
foreach ($dir in @("C:\LDPlayer\LDPlayer9", "D:\LDPlayer\LDPlayer9", "$env:ProgramFiles\LDPlayer\LDPlayer9", "${env:ProgramFiles(x86)}\LDPlayer\LDPlayer9")) {
    if (Test-Path "$dir\adb.exe") { $adbExe = "$dir\adb.exe"; break }
}
if (-not $adbExe) {
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { $adbExe = $cmd.Source }
}
if ($adbExe) { & $adbExe start-server 2>$null | Out-Null }

# Load previous multi-account results so a single instance hiccup preserves other accounts
$prevMap = @{}
if (Test-Path $multiJson) {
    try {
        $prevObj = Get-Content $multiJson -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($prevObj.accounts) {
            foreach ($item in $prevObj.accounts) {
                if ($item.id) { $prevMap[[string]$item.id] = $item }
            }
        }
    } catch {}
}

$accounts = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$results  = @()
$tStart   = Get-Date

foreach ($acc in $accounts) {
    if (-not $acc.enabled) { continue }
    $accT0 = Get-Date
    Write-Host "[SeqRefresh] Starting $($acc.name) (ID $($acc.index))..."

    # Resolve active ADB serial for this LDPlayer instance
    $activeSerial = $null
    if ($adbExe) {
        foreach ($cand in $acc.serials) {
            if ($cand -like "127.0.0.1:*") { & $adbExe connect $cand 2>$null | Out-Null }
            $st = (& $adbExe -s $cand get-state 2>$null).Trim()
            if ($st -eq "device") {
                $activeSerial = $cand
                break
            }
        }
    }

    if (-not $activeSerial) {
        Write-Host "[SeqRefresh] $($acc.name) (ID $($acc.index)) offline/not ready."
        $prev = $prevMap[[string]$acc.id]
        $results += [ordered]@{
            id            = [string]$acc.id
            name          = [string]$acc.name
            index         = [int]$acc.index
            ok            = $false
            decoded_ok    = $false
            decoded_value = $(if ($prev) { [string]$prev.decoded_value } else { "" })
            captured_at   = $(if ($prev) { [string]$prev.captured_at } else { "" })
            error         = "LDPlayer instance $($acc.name) (ID $($acc.index)) not connected via ADB"
            elapsed_sec   = [math]::Round(((Get-Date) - $accT0).TotalSeconds, 2)
        }
        continue
    }

    # Pass target serial & index via environment variables + optional parameters to run_all_stages.ps1
    $env:QR_TARGET_SERIAL = $activeSerial
    $env:QR_TARGET_INDEX  = [string]$acc.index
    $env:QR_TARGET_NAME   = [string]$acc.name
    $env:ADB_SERIAL       = $activeSerial

    # Clear stale qr_decoded.json before running single instance capture so we don't misread another account's code
    if (Test-Path $decJson) { Remove-Item $decJson -Force -ErrorAction SilentlyContinue }

    if (Test-Path $runAll) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $runAll -SkipRelay
    }

    $entry = $null
    if (Test-Path $decJson) {
        try {
            $d   = Get-Content $decJson -Raw -Encoding UTF8 | ConvertFrom-Json
            $val = ([string]$d.decoded_value).Trim()
            $ts  = if ($d.captured_at) { [string]$d.captured_at } elseif ($d.decoded_at) { [string]$d.decoded_at } else { (Get-Date).ToUniversalTime().ToString("o") }
            $ok  = ([bool]$d.decoded_ok) -and ($val.Length -gt 0)
            $entry = [ordered]@{
                id            = [string]$acc.id
                name          = [string]$acc.name
                index         = [int]$acc.index
                serial        = $activeSerial
                ok            = $ok
                decoded_ok    = $ok
                verified_ok   = [bool]$d.verified_ok
                decoded_value = $val
                captured_at   = $ts
                decoded_at    = $(if ($d.decoded_at) { [string]$d.decoded_at } else { $ts })
                error         = $(if ($ok) { "" } else { "Decode returned empty value" })
                elapsed_sec   = [math]::Round(((Get-Date) - $accT0).TotalSeconds, 2)
            }
        } catch {
            $entry = $null
        }
    }

    if (-not $entry) {
        $prev = $prevMap[[string]$acc.id]
        $entry = [ordered]@{
            id            = [string]$acc.id
            name          = [string]$acc.name
            index         = [int]$acc.index
            serial        = $activeSerial
            ok            = $false
            decoded_ok    = $false
            decoded_value = $(if ($prev) { [string]$prev.decoded_value } else { "" })
            captured_at   = $(if ($prev) { [string]$prev.captured_at } else { "" })
            error         = "No valid decoded QR produced for $($acc.name)"
            elapsed_sec   = [math]::Round(((Get-Date) - $accT0).TotalSeconds, 2)
        }
    }

    $results += $entry
    Write-Host "[SeqRefresh] Finished $($acc.name): ok=$($entry.ok) ($($entry.elapsed_sec)s)"
    Start-Sleep -Milliseconds 400
}

$anyOk = @($results | Where-Object { $_.ok }).Count -gt 0
$firstGood = $results | Where-Object { $_.ok } | Select-Object -First 1

$summary = [ordered]@{
    ok                  = $anyOk
    decoded_ok          = $anyOk
    decoded_value       = $(if ($firstGood) { $firstGood.decoded_value } else { "" })
    captured_at         = $(if ($firstGood) { $firstGood.captured_at } else { (Get-Date).ToUniversalTime().ToString("o") })
    updated_at          = (Get-Date).ToUniversalTime().ToString("o")
    refresh_elapsed_sec = [math]::Round(((Get-Date) - $tStart).TotalSeconds, 2)
    accounts            = $results
}

$summary | ConvertTo-Json -Depth 6 | Set-Content -Path $multiJson -Encoding UTF8
$summary | ConvertTo-Json -Depth 6 | Set-Content -Path $decJson -Encoding UTF8

