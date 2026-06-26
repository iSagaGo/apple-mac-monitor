[CmdletBinding()]
param(
    [switch] $Follow,
    [switch] $LocalOnly,
    [switch] $RemoteOnly,
    [int] $Tail = 80,
    [string] $RemoteHost = 'dafu',
    [string] $RemotePath = '/opt/apple-mac-monitor/server',
    [string] $RemoteFallbackPath = '/opt/apple-mac-monitor',
    [string] $RemotePublicUrl = 'http://43.153.173.109:5155',
    [string] $LocalServerUrl = 'http://127.0.0.1:8788',
    [int] $HealthIntervalSeconds = 30
)

$ErrorActionPreference = 'Continue'
$Root = $PSScriptRoot

function Write-Section {
    param([Parameter(Mandatory = $true)] [string] $Title)

    Write-Host ''
    Write-Host "==== $Title ===="
}

function Write-Warn {
    param([Parameter(Mandatory = $true)] [string] $Message)

    Write-Host "[WARN] $Message"
}

function ConvertTo-ShellSingleQuoted {
    param([Parameter(Mandatory = $true)] [string] $Value)

    return "'" + $Value.Replace("'", "'\''") + "'"
}

function Invoke-JsonGet {
    param(
        [Parameter(Mandatory = $true)] [string] $Url,
        [int] $TimeoutSeconds = 5
    )

    try {
        return Invoke-RestMethod -Uri $Url -Method Get -TimeoutSec $TimeoutSeconds -ErrorAction Stop
    }
    catch {
        Write-Warn "$Url failed: $($_.Exception.Message)"
        return $null
    }
}

function Show-ApiSnapshot {
    param(
        [Parameter(Mandatory = $true)] [string] $Name,
        [Parameter(Mandatory = $true)] [string] $BaseUrl
    )

    if ([string]::IsNullOrWhiteSpace($BaseUrl)) {
        Write-Warn "$Name API skipped: empty base URL"
        return
    }

    $base = $BaseUrl.TrimEnd('/')
    Write-Host "$Name base: $base"

    $health = Invoke-JsonGet -Url "$base/api/health"
    if ($health) {
        Write-Host "$Name health: ok=$($health.ok) now=$($health.now)"
    }

    $summary = Invoke-JsonGet -Url "$base/api/summary"
    if (-not $summary) {
        return
    }

    $scans = @($summary.scans)
    $latestScan = $scans | Select-Object -First 1
    if ($latestScan) {
        Write-Host "$Name latest scan: status=$($latestScan.status) scanned=$($latestScan.scanned_offers) matched=$($latestScan.matched_offers) alerts=$($latestScan.alerts_created) started=$($latestScan.started_at) finished=$($latestScan.finished_at)"
        if ($latestScan.error_message) {
            Write-Host "$Name latest scan error: $($latestScan.error_message)"
        }
    }
    else {
        Write-Host "$Name latest scan: none"
    }

    $sources = $summary.sources
    if ($sources) {
        $manualCount = @($sources.manualUrls).Count
        $listingCount = @($sources.listingUrls).Count
        Write-Host "$Name sources: manualUrls=$manualCount listingUrls=$listingCount listingEnabled=$($sources.listingEnabled) dynamicVariantsEnabled=$($sources.dynamicVariantsEnabled) dynamicVariantMode=$($sources.dynamicVariantMode)"
    }

    $coreCount = @($summary.coreOffers).Count
    $offerCount = @($summary.offers).Count
    Write-Host "$Name offers: core=$coreCount total=$offerCount"

    if ($summary.eventCounts) {
        $eventCounts = $summary.eventCounts
        Write-Host "$Name events: alerts=$($eventCounts.alert_count) deliveries=$($eventCounts.delivery_count) local=$($eventCounts.local_count)"
    }
}

function Show-LocalStrongMonitor {
    Write-Section 'Local strong-alert monitor'

    $statusScript = Join-Path $Root 'status-monitor.ps1'
    if (Test-Path -LiteralPath $statusScript) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $statusScript
    }
    else {
        Write-Warn "Missing $statusScript"
    }

    $logDir = Join-Path $Root 'logs'
    $latestLog = Get-ChildItem -LiteralPath $logDir -Filter 'monitor-*.log' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if ($latestLog) {
        Write-Section "Local strong-alert log tail: $($latestLog.FullName)"
        Get-Content -LiteralPath $latestLog.FullName -Tail $Tail -ErrorAction SilentlyContinue
    }
    else {
        Write-Warn 'No local strong-alert log found'
    }
}

function Show-LocalServerSnapshot {
    Write-Section 'Local web service API'
    Show-ApiSnapshot -Name 'local-server' -BaseUrl $LocalServerUrl

    $serverLogDir = Join-Path $Root 'server\logs'
    $serverLogs = Get-ChildItem -LiteralPath $serverLogDir -Filter '*.log' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 2

    foreach ($log in $serverLogs) {
        Write-Section "Local web service log tail: $($log.FullName)"
        Get-Content -LiteralPath $log.FullName -Tail $Tail -ErrorAction SilentlyContinue
    }
}

function Invoke-RemoteCommand {
    param([Parameter(Mandatory = $true)] [string] $Command)

    if (-not (Get-Command ssh.exe -ErrorAction SilentlyContinue)) {
        Write-Warn 'ssh.exe was not found in PATH'
        return
    }

    & ssh.exe -o BatchMode=yes -o ConnectTimeout=8 $RemoteHost $Command 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Warn "ssh $RemoteHost exited with code $LASTEXITCODE"
    }
}

function Get-RemoteCdCommand {
    $primary = ConvertTo-ShellSingleQuoted -Value $RemotePath
    $fallback = ConvertTo-ShellSingleQuoted -Value $RemoteFallbackPath
    return "if [ -d $primary ]; then cd $primary; elif [ -d $fallback ]; then cd $fallback; else echo '[ERROR] remote monitor path not found'; exit 2; fi"
}

function Show-RemoteSnapshot {
    Write-Section 'Remote web service API'
    Show-ApiSnapshot -Name 'remote-server' -BaseUrl $RemotePublicUrl

    Write-Section 'Remote service via SSH'
    $cdCommand = Get-RemoteCdCommand
    $remoteCommand = "$cdCommand; pwd; (docker compose ps || docker-compose ps); echo '--- docker logs ---'; (docker compose logs --tail=$Tail --timestamps || docker-compose logs --tail=$Tail --timestamps)"
    Invoke-RemoteCommand -Command $remoteCommand
}

function Get-LatestLocalLogPath {
    $logDir = Join-Path $Root 'logs'
    $latestLog = Get-ChildItem -LiteralPath $logDir -Filter 'monitor-*.log' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if ($latestLog) {
        return $latestLog.FullName
    }
    return $null
}

function Get-LatestLocalServerLogPath {
    $serverLogDir = Join-Path $Root 'server\logs'
    $latestLog = Get-ChildItem -LiteralPath $serverLogDir -Filter '*.log' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if ($latestLog) {
        return $latestLog.FullName
    }
    return $null
}

function Start-LocalTailJob {
    param(
        [Parameter(Mandatory = $true)] [string] $Label,
        [Parameter(Mandatory = $true)] [string] $Path
    )

    return Start-Job -Name $Label -ScriptBlock {
        param($JobLabel, $JobPath, $JobTail)

        Get-Content -LiteralPath $JobPath -Tail $JobTail -Wait -ErrorAction SilentlyContinue 2>&1 |
            ForEach-Object { "[$JobLabel] $_" }
    } -ArgumentList $Label, $Path, $Tail
}

function Start-RemoteLogsJob {
    $cdCommand = Get-RemoteCdCommand
    $remoteCommand = "$cdCommand; docker compose logs -f --tail=$Tail --timestamps"

    return Start-Job -Name 'remote-docker-logs' -ScriptBlock {
        param($JobRemoteHost, $JobCommand)

        & ssh.exe -o BatchMode=yes -o ConnectTimeout=8 $JobRemoteHost $JobCommand 2>&1 |
            ForEach-Object { "[remote-docker] $_" }
    } -ArgumentList $RemoteHost, $remoteCommand
}

function Start-FollowMode {
    Write-Section 'Follow mode'
    Write-Host 'Press Ctrl+C to stop watching logs.'

    $jobs = @()

    if (-not $RemoteOnly) {
        $localLogPath = Get-LatestLocalLogPath
        if ($localLogPath) {
            Write-Host "Following local strong-alert log: $localLogPath"
            $jobs += Start-LocalTailJob -Label 'local-strong' -Path $localLogPath
        }
        else {
            Write-Warn 'Local strong-alert log follow skipped: no log found'
        }

        $localServerLogPath = Get-LatestLocalServerLogPath
        if ($localServerLogPath) {
            Write-Host "Following local web service log: $localServerLogPath"
            $jobs += Start-LocalTailJob -Label 'local-server' -Path $localServerLogPath
        }
        else {
            Write-Warn 'Local web service log follow skipped: no log found'
        }
    }

    if (-not $LocalOnly) {
        Write-Host "Following remote Docker logs on $RemoteHost"
        $jobs += Start-RemoteLogsJob
    }

    if ($jobs.Count -eq 0) {
        Write-Warn 'No logs available to follow'
        return
    }

    $lastHealthAt = [DateTime]::MinValue
    try {
        while ($true) {
            Receive-Job -Job $jobs | ForEach-Object { Write-Host $_ }
            $runningJobs = @($jobs | Where-Object { $_.State -eq 'Running' })
            if ($runningJobs.Count -eq 0) {
                Receive-Job -Job $jobs | ForEach-Object { Write-Host $_ }
                Write-Warn 'All follow jobs stopped'
                break
            }

            if (((Get-Date) - $lastHealthAt).TotalSeconds -ge $HealthIntervalSeconds) {
                $lastHealthAt = Get-Date
                Write-Section "Health snapshot $($lastHealthAt.ToString('s'))"
                if (-not $RemoteOnly) {
                    Show-ApiSnapshot -Name 'local-server' -BaseUrl $LocalServerUrl
                }
                if (-not $LocalOnly) {
                    Show-ApiSnapshot -Name 'remote-server' -BaseUrl $RemotePublicUrl
                }
            }

            Start-Sleep -Seconds 1
        }
    }
    finally {
        Stop-Job -Job $jobs -ErrorAction SilentlyContinue | Out-Null
        Remove-Job -Job $jobs -Force -ErrorAction SilentlyContinue | Out-Null
    }
}

Write-Host "Apple Mac monitor log watcher started at $((Get-Date).ToString('s'))"
Write-Host "Tail=$Tail Follow=$Follow LocalOnly=$LocalOnly RemoteOnly=$RemoteOnly"

if (-not $RemoteOnly) {
    Show-LocalStrongMonitor
    Show-LocalServerSnapshot
}

if (-not $LocalOnly) {
    Show-RemoteSnapshot
}

if ($Follow) {
    Start-FollowMode
}
