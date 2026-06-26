$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $repoRoot 'src\AppleStockMonitor.psm1'
Import-Module $modulePath -Force

$script:Failures = 0

function Assert-Equal {
    param(
        [Parameter(Mandatory = $true)] $Actual,
        [Parameter(Mandatory = $true)] $Expected,
        [Parameter(Mandatory = $true)] [string] $Message
    )

    if ($Actual -ne $Expected) {
        $script:Failures += 1
        Write-Host "FAIL: $Message"
        Write-Host "  Expected: $Expected"
        Write-Host "  Actual:   $Actual"
        return
    }

    Write-Host "PASS: $Message"
}

function Assert-Match {
    param(
        [Parameter(Mandatory = $true)] [string] $Actual,
        [Parameter(Mandatory = $true)] [string] $Pattern,
        [Parameter(Mandatory = $true)] [string] $Message
    )

    if ($Actual -notmatch $Pattern) {
        $script:Failures += 1
        Write-Host "FAIL: $Message"
        Write-Host "  Expected pattern: $Pattern"
        Write-Host "  Actual:           $Actual"
        return
    }

    Write-Host "PASS: $Message"
}

function New-TestUnicodeString {
    param(
        [Parameter(Mandatory = $true)]
        [string[]] $CodePoints
    )

    return -join ($CodePoints | ForEach-Object { [char] [Convert]::ToInt32($_, 16) })
}

$addToBag = New-TestUnicodeString @('6DFB', '52A0', '5230', '8D2D', '7269', '888B')
$currentlyOutOfStock = New-TestUnicodeString @('76EE', '524D', '7F3A', '8D27')

$availableHtml = @"
<html>
  <head>
    <meta property="og:title" content="Refurbished Mac Studio Apple M3 Ultra">
  </head>
  <body>
    <span>RMB 92,399</span>
    <button>$addToBag</button>
  </body>
</html>
"@

$unavailableHtml = @"
<html>
  <head>
    <title>Refurbished Mac Studio - Apple</title>
  </head>
  <body>
    <p>$currentlyOutOfStock</p>
  </body>
</html>
"@

$structuredUnavailableHtml = @"
<html>
  <head>
    <meta property="og:title" content="Refurbished Mac Studio Apple M3 Ultra">
  </head>
  <body>
    <script>
      window.pageLevelData.PDPContent = {"purchaseInfo":{"isBuyable":false,"buyable":false,"price":{"currentPrice":{"amount":"RMB 92,399","raw_amount":"92399.00"}}}};
    </script>
    <button>$addToBag</button>
  </body>
</html>
"@

$available = Get-AppleProductAvailability -Html $availableHtml -Url 'https://www.apple.com.cn/shop/product/g1cepch/a'
Assert-Equal $available.IsAvailable $true 'detects available product when add-to-bag text is present'
Assert-Equal $available.Title 'Refurbished Mac Studio Apple M3 Ultra' 'extracts product title from Open Graph metadata'
Assert-Equal $available.Price 'RMB 92,399' 'extracts RMB price'
Assert-Match $available.Reason $addToBag 'records the availability reason'

$unavailable = Get-AppleProductAvailability -Html $unavailableHtml -Url 'https://www.apple.com.cn/shop/product/g1cepch/a'
Assert-Equal $unavailable.IsAvailable $false 'detects unavailable product when sold-out text is present'
Assert-Match $unavailable.Reason $currentlyOutOfStock 'records the unavailable reason'

$structuredUnavailable = Get-AppleProductAvailability -Html $structuredUnavailableHtml -Url 'https://www.apple.com.cn/shop/product/g1cepch/a'
Assert-Equal $structuredUnavailable.IsAvailable $false 'uses purchaseInfo buyable false before add-to-bag text'
Assert-Match $structuredUnavailable.Reason 'purchaseInfo' 'records structured purchaseInfo reason'

$id = Get-ProductId -Url 'https://www.apple.com.cn/shop/product/g1cepch/a'
Assert-Equal $id 'g1cepch-a' 'creates stable product id from Apple product URL'

$sameUrlFirstKey = Get-AppleAvailabilityStateKey -Availability ([pscustomobject]@{
        ProductId = 'g1cepch-a'
        Title     = 'Refurbished Mac Studio Apple M3 Ultra 1TB'
        Price     = 'RMB 63,099'
    })
$sameUrlSecondKey = Get-AppleAvailabilityStateKey -Availability ([pscustomobject]@{
        ProductId = 'g1cepch-a'
        Title     = 'Refurbished Mac Studio Apple M3 Ultra 2TB'
        Price     = 'RMB 65,599'
    })
Assert-Equal ($sameUrlFirstKey -ne $sameUrlSecondKey) $true 'distinguishes different products behind the same Apple URL'

$runMonitorSource = Get-Content -LiteralPath (Join-Path $repoRoot 'run-monitor.ps1') -Raw -Encoding UTF8
Assert-Match $runMonitorSource 'ShowDialog\(' 'uses a manual-close desktop alert dialog'
Assert-Match $runMonitorSource 'url\s*=\s*\$Url' 'passes the product URL into the desktop alert payload'
Assert-Match $runMonitorSource '0x6253,\s*0x5f00,\s*0x8d2d,\s*0x4e70,\s*0x9875' 'desktop alert dialog includes a purchase-page button'
Assert-Match $runMonitorSource 'Start-Process\s+\(\[string\]\s*\$payload\.url\)' 'purchase-page button opens the alert product URL'
Assert-Equal ([bool] ($runMonitorSource -match 'ShowBalloonTip\(10000\)|Popup\(\$Message,\s*10')) $false 'does not use auto-closing desktop alert timers'
Assert-Match $runMonitorSource "-STA" 'launches desktop alert dialog in an STA PowerShell process'
Assert-Match $runMonitorSource "WindowStyle Normal" 'launches desktop alert dialog from a visible PowerShell process'
Assert-Match $runMonitorSource "Desktop notification closed" 'logs when the manual-close desktop alert dialog is closed'
Assert-Match $runMonitorSource '/api/local/events' 'polls server local events for strong local alerts'
Assert-Match $runMonitorSource '/ack' 'acknowledges server local events after delivery'
Assert-Match $runMonitorSource 'LOCAL_SCRIPT_TOKEN' 'supports local script token for server event polling'

$startMonitorSource = Get-Content -LiteralPath (Join-Path $repoRoot 'start-monitor.ps1') -Raw -Encoding UTF8
$stopMonitorSource = Get-Content -LiteralPath (Join-Path $repoRoot 'stop-monitor.ps1') -Raw -Encoding UTF8
$statusMonitorSource = Get-Content -LiteralPath (Join-Path $repoRoot 'status-monitor.ps1') -Raw -Encoding UTF8
Assert-Match $startMonitorSource 'Win32_Process' 'start script verifies monitor process command line'
Assert-Match $stopMonitorSource 'Win32_Process' 'stop script verifies monitor process command line before stopping'
Assert-Match $statusMonitorSource 'Win32_Process' 'status script verifies monitor process command line'

$watchScriptPath = Join-Path $repoRoot 'watch-monitor-logs.ps1'
Assert-Equal (Test-Path -LiteralPath $watchScriptPath) $true 'provides a combined local and remote log watcher script'
if (Test-Path -LiteralPath $watchScriptPath) {
    $watchScriptSource = Get-Content -LiteralPath $watchScriptPath -Raw -Encoding UTF8
    $watchParseTokens = $null
    $watchParseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($watchScriptPath, [ref] $watchParseTokens, [ref] $watchParseErrors) | Out-Null
    Assert-Equal @($watchParseErrors).Count 0 'watcher script parses as PowerShell'
    Assert-Match $watchScriptSource 'param\s*\(' 'watcher script exposes parameters'
    Assert-Match $watchScriptSource 'docker compose logs' 'watcher script can read remote Docker logs'
    Assert-Match $watchScriptSource 'status-monitor\.ps1' 'watcher script includes local strong-alert status'
    Assert-Equal ([bool] ($watchScriptSource -match '(Get-Content|cat|type)\s+.*\.env')) $false 'watcher script does not print raw env files'
}

$guardScriptPath = Join-Path $repoRoot 'ensure-monitor-running.ps1'
Assert-Equal (Test-Path -LiteralPath $guardScriptPath) $true 'provides a local monitor guard script'
if (Test-Path -LiteralPath $guardScriptPath) {
    $guardScriptSource = Get-Content -LiteralPath $guardScriptPath -Raw -Encoding UTF8
    $guardParseTokens = $null
    $guardParseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($guardScriptPath, [ref] $guardParseTokens, [ref] $guardParseErrors) | Out-Null
    Assert-Equal @($guardParseErrors).Count 0 'guard script parses as PowerShell'
    Assert-Match $guardScriptSource 'start-monitor\.ps1' 'guard script starts the local monitor when missing'
    Assert-Match $guardScriptSource 'monitor-guard-\{0\}\.log' 'guard script writes a separate daily guard log'
    Assert-Match $guardScriptSource 'Win32_Process' 'guard script verifies monitor process command line'
    Assert-Equal ([bool] ($guardScriptSource -match 'Start-Process[\s\S]*-Wait')) $false 'guard script does not wait on a nested starter process'
}

$installGuardScriptPath = Join-Path $repoRoot 'install-monitor-guard.ps1'
Assert-Equal (Test-Path -LiteralPath $installGuardScriptPath) $true 'provides an installer for the 30-minute monitor guard'
if (Test-Path -LiteralPath $installGuardScriptPath) {
    $installGuardSource = Get-Content -LiteralPath $installGuardScriptPath -Raw -Encoding UTF8
    $installGuardParseTokens = $null
    $installGuardParseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($installGuardScriptPath, [ref] $installGuardParseTokens, [ref] $installGuardParseErrors) | Out-Null
    Assert-Equal @($installGuardParseErrors).Count 0 'guard installer parses as PowerShell'
    Assert-Match $installGuardSource 'AppleMacStockMonitorGuard' 'guard installer uses a stable scheduled task name'
    Assert-Match $installGuardSource 'start-monitor-guard\.ps1' 'guard installer starts the user-mode monitor guard'
    Assert-Match $installGuardSource 'Startup' 'guard installer creates a startup shortcut without requiring scheduler permissions'
}

$runGuardScriptPath = Join-Path $repoRoot 'run-monitor-guard.ps1'
Assert-Equal (Test-Path -LiteralPath $runGuardScriptPath) $true 'provides a long-running 30-minute guard loop'
if (Test-Path -LiteralPath $runGuardScriptPath) {
    $runGuardSource = Get-Content -LiteralPath $runGuardScriptPath -Raw -Encoding UTF8
    $runGuardParseTokens = $null
    $runGuardParseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($runGuardScriptPath, [ref] $runGuardParseTokens, [ref] $runGuardParseErrors) | Out-Null
    Assert-Equal @($runGuardParseErrors).Count 0 'guard loop parses as PowerShell'
    Assert-Match $runGuardSource 'ensure-monitor-running\.ps1' 'guard loop calls the single-check guard script'
    Assert-Match $runGuardSource '1800' 'guard loop checks every 30 minutes'
}

$startGuardScriptPath = Join-Path $repoRoot 'start-monitor-guard.ps1'
Assert-Equal (Test-Path -LiteralPath $startGuardScriptPath) $true 'provides a starter for the long-running guard'
if (Test-Path -LiteralPath $startGuardScriptPath) {
    $startGuardSource = Get-Content -LiteralPath $startGuardScriptPath -Raw -Encoding UTF8
    $startGuardParseTokens = $null
    $startGuardParseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($startGuardScriptPath, [ref] $startGuardParseTokens, [ref] $startGuardParseErrors) | Out-Null
    Assert-Equal @($startGuardParseErrors).Count 0 'guard starter parses as PowerShell'
    Assert-Match $startGuardSource 'run-monitor-guard\.ps1' 'guard starter launches the long-running guard'
    Assert-Match $startGuardSource 'Win32_Process' 'guard starter verifies guard process command line'
}

$now = [DateTime]::Parse('2026-05-18T18:30:00+08:00')
$repeatAfter = [TimeSpan]::FromSeconds(60)

$firstDecision = Get-AppleAlertDecision `
    -IsAvailable $true `
    -PreviousState $null `
    -Now $now `
    -RepeatAfter $repeatAfter `
    -OpenBrowserEnabled $true
Assert-Equal $firstDecision.ShouldAlert $true 'alerts when product is first seen as available'
Assert-Equal $firstDecision.ShouldOpenBrowser $true 'opens browser on first available alert'

$previousAvailableState = [pscustomobject]@{
    lastAvailable    = $true
    lastAlertAt      = $now.AddSeconds(-90).ToString('o')
    lastBrowserOpenAt = $now.AddSeconds(-90).ToString('o')
}
$repeatDecision = Get-AppleAlertDecision `
    -IsAvailable $true `
    -PreviousState $previousAvailableState `
    -Now $now `
    -RepeatAfter $repeatAfter `
    -OpenBrowserEnabled $true
Assert-Equal $repeatDecision.ShouldAlert $true 'allows repeated audible notifications while still available'
Assert-Equal $repeatDecision.ShouldOpenBrowser $false 'does not reopen browser while the same availability window continues'

$oldStateWithoutBrowserMarker = [pscustomobject]@{
    lastAvailable = $true
    lastAlertAt   = $now.AddSeconds(-90).ToString('o')
}
$migrationDecision = Get-AppleAlertDecision `
    -IsAvailable $true `
    -PreviousState $oldStateWithoutBrowserMarker `
    -Now $now `
    -RepeatAfter $repeatAfter `
    -OpenBrowserEnabled $true
Assert-Equal $migrationDecision.ShouldOpenBrowser $false 'treats existing available state as already opened when upgrading from old state files'

$previousUnavailableState = [pscustomobject]@{
    lastAvailable     = $false
    lastAlertAt       = $now.AddSeconds(-20).ToString('o')
    lastBrowserOpenAt = $null
}
$restockDecision = Get-AppleAlertDecision `
    -IsAvailable $true `
    -PreviousState $previousUnavailableState `
    -Now $now `
    -RepeatAfter $repeatAfter `
    -OpenBrowserEnabled $true
Assert-Equal $restockDecision.ShouldAlert $true 'alerts immediately when availability returns after being unavailable'
Assert-Equal $restockDecision.ShouldOpenBrowser $true 'opens browser again for a new availability window'

if ($script:Failures -gt 0) {
    throw "$script:Failures test(s) failed"
}

Write-Host 'All tests passed'
