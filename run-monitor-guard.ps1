$ErrorActionPreference = 'Stop'

$Root = $PSScriptRoot
$StateDir = Join-Path $Root 'state'
$PidPath = Join-Path $StateDir 'monitor-guard.pid'
$EnsureScript = Join-Path $Root 'ensure-monitor-running.ps1'
$LogDir = Join-Path $Root 'logs'
$CheckIntervalSeconds = 1800

New-Item -ItemType Directory -Force -Path $StateDir, $LogDir | Out-Null
Set-Content -Path $PidPath -Value $PID -Encoding ASCII

function Get-GuardLogPath {
    Join-Path $LogDir ("monitor-guard-{0}.log" -f (Get-Date -Format 'yyyy-MM-dd'))
}

function Write-GuardLog {
    param(
        [Parameter(Mandatory = $true)] [string] $Message,
        [string] $Level = 'INFO'
    )

    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
    Add-Content -Path (Get-GuardLogPath) -Value $line -Encoding UTF8
}

try {
    Write-GuardLog -Message "Monitor guard started. PID=$PID IntervalSeconds=$CheckIntervalSeconds"

    while ($true) {
        try {
            & $EnsureScript
        }
        catch {
            Write-GuardLog -Level 'ERROR' -Message "Guard check failed: $($_.Exception.Message)"
        }

        Start-Sleep -Seconds $CheckIntervalSeconds
    }
}
finally {
    Write-GuardLog -Message "Monitor guard stopped. PID=$PID"

    try {
        $pidFromFile = if (Test-Path -LiteralPath $PidPath) { [int] (Get-Content -LiteralPath $PidPath -Raw) } else { $null }
        if ($pidFromFile -eq $PID) {
            Remove-Item -LiteralPath $PidPath -Force -ErrorAction SilentlyContinue
        }
    }
    catch {
        # Best-effort cleanup only.
    }
}
