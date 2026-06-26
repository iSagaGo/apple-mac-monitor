$ErrorActionPreference = 'Stop'

$Root = $PSScriptRoot
$StateDir = Join-Path $Root 'state'
$PidPath = Join-Path $StateDir 'monitor.pid'
$RunScript = Join-Path $Root 'run-monitor.ps1'
$StartScript = Join-Path $Root 'start-monitor.ps1'
$LogDir = Join-Path $Root 'logs'

New-Item -ItemType Directory -Force -Path $StateDir, $LogDir | Out-Null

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

function Get-MonitorProcess {
    param(
        [Parameter(Mandatory = $true)] [int] $ProcessId,
        [Parameter(Mandatory = $true)] [string] $ExpectedScript
    )

    $escapedScript = $ExpectedScript.Replace('\', '\\')
    $process = Get-CimInstance Win32_Process -Filter "ProcessId = $ProcessId" -ErrorAction SilentlyContinue
    if ($process -and $process.CommandLine -and $process.CommandLine.IndexOf($ExpectedScript, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
        return $process
    }
    if ($process -and $process.CommandLine -and $process.CommandLine.IndexOf($escapedScript, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
        return $process
    }
    return $null
}

function Test-MonitorRunning {
    if (-not (Test-Path -LiteralPath $PidPath)) {
        return $false
    }

    try {
        $pidValue = [int] (Get-Content -LiteralPath $PidPath -Raw)
        return [bool] (Get-MonitorProcess -ProcessId $pidValue -ExpectedScript $RunScript)
    }
    catch {
        return $false
    }
}

try {
    if (Test-MonitorRunning) {
        Write-GuardLog -Message 'Monitor already running; no action needed.'
        exit 0
    }

    Remove-Item -LiteralPath $PidPath -Force -ErrorAction SilentlyContinue
    Write-GuardLog -Message 'Monitor is not running; starting it now.'

    & $StartScript

    if (-not (Test-MonitorRunning)) {
        throw 'start-monitor.ps1 completed but monitor process is not running.'
    }

    Write-GuardLog -Message 'Monitor started successfully.'
}
catch {
    Write-GuardLog -Level 'ERROR' -Message $_.Exception.Message
    throw
}
