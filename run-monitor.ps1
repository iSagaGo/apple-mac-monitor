param(
    [switch] $Once,
    [switch] $NoNotify
)

$ErrorActionPreference = 'Stop'

$Root = $PSScriptRoot
$ConfigPath = Join-Path $Root 'config\products.json'
$ModulePath = Join-Path $Root 'src\AppleStockMonitor.psm1'
$StateDir = Join-Path $Root 'state'
$LogDir = Join-Path $Root 'logs'
$PidPath = Join-Path $StateDir 'monitor.pid'
$StatePath = Join-Path $StateDir 'alert-state.json'

New-Item -ItemType Directory -Force -Path $StateDir, $LogDir | Out-Null
Set-Content -Path $PidPath -Value $PID -Encoding ASCII
Import-Module $ModulePath -Force

function Get-LogPath {
    Join-Path $LogDir ("monitor-{0}.log" -f (Get-Date -Format 'yyyy-MM-dd'))
}

function Write-MonitorLog {
    param(
        [Parameter(Mandatory = $true)] [string] $Message,
        [string] $Level = 'INFO'
    )

    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
    Add-Content -Path (Get-LogPath) -Value $line -Encoding UTF8
}

function Read-MonitorConfig {
    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        throw "Config file not found: $ConfigPath"
    }

    Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Read-AlertState {
    if (-not (Test-Path -LiteralPath $StatePath)) {
        return @{}
    }

    $raw = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8

    if ([string]::IsNullOrWhiteSpace($raw)) {
        return @{}
    }

    $json = $raw | ConvertFrom-Json
    $state = @{}

    foreach ($property in $json.PSObject.Properties) {
        $state[$property.Name] = $property.Value
    }

    return $state
}

function Write-AlertState {
    param(
        [Parameter(Mandatory = $true)] [hashtable] $State
    )

    $State | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $StatePath -Encoding UTF8
}

function Get-AppleCurlArguments {
    param(
        [Parameter(Mandatory = $true)] [string] $Url,
        [Parameter(Mandatory = $true)] [string] $UserAgent,
        [Parameter(Mandatory = $true)] [int] $TimeoutSeconds,
        [Parameter(Mandatory = $true)] [string] $OutputPath
    )

    @(
        '-L',
        '-sS',
        '--compressed',
        '--max-time', ([string] $TimeoutSeconds),
        '-A', $UserAgent,
        '-H', 'Accept: text/html,application/json;q=0.9,*/*;q=0.8',
        '-H', 'Accept-Language: zh-CN,zh;q=0.9,en;q=0.8',
        '-H', 'Cache-Control: no-cache',
        '-H', 'Pragma: no-cache',
        '-o', $OutputPath,
        $Url
    )
}

function ConvertTo-ProcessArgumentLine {
    param(
        [Parameter(Mandatory = $true)] [string[]] $Arguments
    )

    $escaped = foreach ($argument in $Arguments) {
        if ($argument -notmatch '[\s"]') {
            $argument
        }
        else {
            '"' + $argument.Replace('\', '\\').Replace('"', '\"') + '"'
        }
    }

    return $escaped -join ' '
}

function Invoke-ApplePageFetch {
    param(
        [Parameter(Mandatory = $true)] [string] $Url,
        [Parameter(Mandatory = $true)] [string] $UserAgent,
        [Parameter(Mandatory = $true)] [int] $TimeoutSeconds
    )

    $curl = Get-Command curl.exe -ErrorAction Stop
    $tempPath = [System.IO.Path]::GetTempFileName()

    try {
        $arguments = Get-AppleCurlArguments -Url $Url -UserAgent $UserAgent -TimeoutSeconds $TimeoutSeconds -OutputPath $tempPath
        $curlOutput = & $curl.Source @arguments 2>&1

        if ($LASTEXITCODE -ne 0) {
            throw "curl.exe exited with $LASTEXITCODE. $curlOutput"
        }

        return [System.IO.File]::ReadAllText($tempPath, [System.Text.Encoding]::UTF8)
    }
    finally {
        Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-ApplePageFetchMany {
    param(
        [Parameter(Mandatory = $true)] [object[]] $Requests,
        [Parameter(Mandatory = $true)] [string] $UserAgent,
        [Parameter(Mandatory = $true)] [int] $TimeoutSeconds
    )

    if ($Requests.Count -eq 0) {
        return @()
    }

    $curl = Get-Command curl.exe -ErrorAction Stop
    $started = New-Object System.Collections.Generic.List[object]
    $results = New-Object System.Collections.Generic.List[object]

    foreach ($request in $Requests) {
        $tempPath = [System.IO.Path]::GetTempFileName()
        $arguments = Get-AppleCurlArguments `
            -Url ([string] $request.Url) `
            -UserAgent $UserAgent `
            -TimeoutSeconds $TimeoutSeconds `
            -OutputPath $tempPath

        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = New-Object System.Diagnostics.ProcessStartInfo
        $process.StartInfo.FileName = $curl.Source
        $process.StartInfo.Arguments = ConvertTo-ProcessArgumentLine -Arguments $arguments
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.CreateNoWindow = $true
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true

        try {
            [void] $process.Start()
            $started.Add([pscustomobject]@{
                    Request   = $request
                    Process   = $process
                    TempPath  = $tempPath
                    StartedAt = Get-Date
                })
        }
        catch {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
            $results.Add([pscustomobject]@{
                    Request   = $request
                    Url       = [string] $request.Url
                    Html      = $null
                    Error     = $_.Exception.Message
                    ElapsedMs = 0
                })
        }
    }

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds + 2)
    while ((Get-Date) -lt $deadline) {
        $runningCount = 0
        foreach ($entry in $started.ToArray()) {
            if (-not $entry.Process.HasExited) {
                $runningCount += 1
            }
        }

        if ($runningCount -eq 0) {
            break
        }

        Start-Sleep -Milliseconds 50
    }

    foreach ($entry in $started.ToArray()) {
        $process = $entry.Process
        $elapsedMs = [int] ((Get-Date) - $entry.StartedAt).TotalMilliseconds

        if (-not $process.HasExited) {
            try {
                $process.Kill()
            }
            catch {
                # Best-effort cleanup only.
            }

            $results.Add([pscustomobject]@{
                    Request   = $entry.Request
                    Url       = [string] $entry.Request.Url
                    Html      = $null
                    Error     = "curl.exe timed out after $TimeoutSeconds seconds"
                    ElapsedMs = $elapsedMs
                })
            Remove-Item -LiteralPath $entry.TempPath -Force -ErrorAction SilentlyContinue
            $process.Dispose()
            continue
        }

        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $exitCode = $process.ExitCode

        if ($exitCode -ne 0) {
            $message = "curl.exe exited with $exitCode. $stderr $stdout".Trim()
            $results.Add([pscustomobject]@{
                    Request   = $entry.Request
                    Url       = [string] $entry.Request.Url
                    Html      = $null
                    Error     = $message
                    ElapsedMs = $elapsedMs
                })
        }
        else {
            $html = [System.IO.File]::ReadAllText($entry.TempPath, [System.Text.Encoding]::UTF8)
            $results.Add([pscustomobject]@{
                    Request   = $entry.Request
                    Url       = [string] $entry.Request.Url
                    Html      = $html
                    Error     = $null
                    ElapsedMs = $elapsedMs
                })
        }

        Remove-Item -LiteralPath $entry.TempPath -Force -ErrorAction SilentlyContinue
        $process.Dispose()
    }

    return $results.ToArray()
}

function Send-DesktopNotification {
    param(
        [Parameter(Mandatory = $true)] [string] $Title,
        [Parameter(Mandatory = $true)] [string] $Message,
        [Parameter(Mandatory = $true)] [string] $Url
    )

    $alertId = [Guid]::NewGuid().ToString('N')
    $payloadPath = Join-Path ([System.IO.Path]::GetTempPath()) "apple-monitor-alert-$alertId.json"
    $scriptPath = Join-Path ([System.IO.Path]::GetTempPath()) "apple-monitor-alert-$alertId.ps1"

    try {
        [ordered]@{
            title   = $Title
            message = $Message
            url     = $Url
        } | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath $payloadPath -Encoding UTF8

        @'
param(
    [Parameter(Mandatory = $true)] [string] $PayloadPath
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$payload = Get-Content -LiteralPath $PayloadPath -Raw -Encoding UTF8 | ConvertFrom-Json

$form = New-Object System.Windows.Forms.Form
$form.Text = [string] $payload.title
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.Size = New-Object System.Drawing.Size(760, 300)
$form.TopMost = $true
$form.MaximizeBox = $false
$form.MinimizeBox = $false
$form.ShowInTaskbar = $true
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog

$label = New-Object System.Windows.Forms.Label
$label.AutoSize = $false
$label.Location = New-Object System.Drawing.Point(24, 24)
$label.Size = New-Object System.Drawing.Size(696, 170)
$label.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 11)
$label.Text = [string] $payload.message

$openButton = New-Object System.Windows.Forms.Button
$openButton.Text = [string]::Concat([char[]] @(0x6253, 0x5f00, 0x8d2d, 0x4e70, 0x9875))
$openButton.Size = New-Object System.Drawing.Size(140, 36)
$openButton.Location = New-Object System.Drawing.Point(430, 214)
$openButton.Enabled = -not [string]::IsNullOrWhiteSpace([string] $payload.url)
$openButton.Add_Click({
    Start-Process ([string] $payload.url)
    $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $form.Close()
})

$button = New-Object System.Windows.Forms.Button
$button.Text = [string]::Concat([char[]] @(0x7ee7, 0x7eed, 0x63d0, 0x9192))
$button.Size = New-Object System.Drawing.Size(120, 36)
$button.Location = New-Object System.Drawing.Point(600, 214)
$button.DialogResult = [System.Windows.Forms.DialogResult]::OK

$form.Controls.Add($label)
$form.Controls.Add($openButton)
$form.Controls.Add($button)
$form.AcceptButton = $button
$form.Add_Shown({
    $form.Activate()
    $form.BringToFront()
})

[void] $form.ShowDialog()
$form.Dispose()
'@ | Set-Content -LiteralPath $scriptPath -Encoding UTF8

        Write-MonitorLog -Message 'Showing desktop notification dialog.'
        $process = Start-Process `
            -FilePath 'powershell.exe' `
            -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$scriptPath`"", "`"$payloadPath`"") `
            -WindowStyle Normal `
            -PassThru `
            -Wait

        if ($process.ExitCode -ne 0) {
            throw "Desktop notification process exited with code $($process.ExitCode)."
        }

        Write-MonitorLog -Message 'Desktop notification closed.'
    }
    catch {
        Write-MonitorLog -Level 'WARN' -Message "Desktop notification failed: $($_.Exception.Message)"
    }
    finally {
        Remove-Item -LiteralPath $payloadPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $scriptPath -Force -ErrorAction SilentlyContinue
    }
}

function Send-Alert {
    param(
        [Parameter(Mandatory = $true)] $Availability,
        [Parameter(Mandatory = $true)] $Config,
        [bool] $OpenBrowser = $false
    )

    $title = 'Apple refurbished Mac is available'
    $price = if ($Availability.Price) { $Availability.Price } else { 'price unknown' }
    $message = "$($Availability.Title) | $price | $($Availability.Url)"

    if ($NoNotify) {
        Write-MonitorLog -Message "Notification suppressed by -NoNotify: $message"
        return
    }

    if ($Config.notifications.openBrowser -and $OpenBrowser) {
        Write-MonitorLog -Message "Opening browser for $($Availability.Url)"
        Start-Process $Availability.Url
    }
    elseif ($Config.notifications.openBrowser) {
        Write-MonitorLog -Message "Browser open skipped; product page was already opened for this availability window."
    }

    if ($Config.notifications.beep) {
        try {
            [console]::Beep(1100, 250)
            Start-Sleep -Milliseconds 120
            [console]::Beep(1350, 250)
            Start-Sleep -Milliseconds 120
            [console]::Beep(1600, 350)
        }
        catch {
            Write-MonitorLog -Level 'WARN' -Message "Beep failed: $($_.Exception.Message)"
        }
    }

    if ($Config.notifications.desktop) {
        Send-DesktopNotification -Title $title -Message $message -Url ([string] $Availability.Url)
    }
}

function Get-LocalServerEventConfig {
    param(
        [Parameter(Mandatory = $true)] $Config
    )

    if (-not $Config.serverEvents -or $Config.serverEvents.enabled -eq $false) {
        return $null
    }

    $baseUrl = [string] $Config.serverEvents.baseUrl
    if ([string]::IsNullOrWhiteSpace($baseUrl)) {
        $baseUrl = 'http://127.0.0.1:8788'
    }

    $token = [string] $Config.serverEvents.localScriptToken
    if ([string]::IsNullOrWhiteSpace($token)) {
        $token = [string] $env:LOCAL_SCRIPT_TOKEN
    }

    if ([string]::IsNullOrWhiteSpace($token)) {
        Write-MonitorLog -Level 'WARN' -Message 'Server local events enabled but LOCAL_SCRIPT_TOKEN is empty.'
        return $null
    }

    $timeoutSeconds = 5
    if ($Config.serverEvents.timeoutSeconds) {
        $timeoutSeconds = [int] $Config.serverEvents.timeoutSeconds
    }

    [pscustomobject]@{
        BaseUrl        = $baseUrl.TrimEnd('/')
        Token          = $token
        TimeoutSeconds = $timeoutSeconds
    }
}

function Send-LocalEventAck {
    param(
        [Parameter(Mandatory = $true)] $ServerConfig,
        [Parameter(Mandatory = $true)] [int] $EventId,
        [Parameter(Mandatory = $true)] [string] $Status,
        [string] $ErrorMessage = $null
    )

    $headers = @{ Authorization = "Bearer $($ServerConfig.Token)" }
    $body = @{ status = $Status }
    if ($ErrorMessage) {
        $body.error = $ErrorMessage
    }

    Invoke-RestMethod `
        -Method Post `
        -Uri "$($ServerConfig.BaseUrl)/api/local/events/$EventId/ack" `
        -Headers $headers `
        -ContentType 'application/json' `
        -Body ($body | ConvertTo-Json -Depth 4) `
        -TimeoutSec $ServerConfig.TimeoutSeconds | Out-Null
}

function ConvertTo-AvailabilityFromLocalEvent {
    param(
        [Parameter(Mandatory = $true)] $Event
    )

    $payload = $Event.payload
    $url = if ($payload.canonicalUrl) { [string] $payload.canonicalUrl } else { [string] $payload.url }
    $title = if ($payload.title) { [string] $payload.title } elseif ($payload.productLabel) { [string] $payload.productLabel } else { 'Apple Mac' }
    [pscustomobject]@{
        Url         = $url
        ProductId   = [string] $payload.productId
        Title       = $title
        Price       = [string] $payload.price
        IsAvailable = $true
        Reason      = "server local event $($Event.id)"
        CheckedAt   = (Get-Date).ToString('o')
    }
}

function Invoke-ServerLocalEvents {
    param(
        [Parameter(Mandatory = $true)] $Config
    )

    $serverConfig = Get-LocalServerEventConfig -Config $Config
    if (-not $serverConfig) {
        return
    }

    try {
        $headers = @{ Authorization = "Bearer $($serverConfig.Token)" }
        $response = Invoke-RestMethod `
            -Method Get `
            -Uri "$($serverConfig.BaseUrl)/api/local/events" `
            -Headers $headers `
            -TimeoutSec $serverConfig.TimeoutSeconds

        foreach ($event in @($response.events)) {
            try {
                $availability = ConvertTo-AvailabilityFromLocalEvent -Event $event
                Write-MonitorLog -Level 'ALERT' -Message ("Server local event: {0} | {1}" -f $availability.Title, $availability.Url)
                Send-Alert -Availability $availability -Config $Config -OpenBrowser $true
                Send-LocalEventAck -ServerConfig $serverConfig -EventId ([int] $event.id) -Status 'delivered'
            }
            catch {
                Write-MonitorLog -Level 'ERROR' -Message "Failed to deliver server local event $($event.id): $($_.Exception.Message)"
                try {
                    Send-LocalEventAck -ServerConfig $serverConfig -EventId ([int] $event.id) -Status 'failed' -ErrorMessage $_.Exception.Message
                }
                catch {
                    Write-MonitorLog -Level 'WARN' -Message "Failed to acknowledge server local event $($event.id): $($_.Exception.Message)"
                }
            }
        }
    }
    catch {
        Write-MonitorLog -Level 'WARN' -Message "Failed to poll server local events: $($_.Exception.Message)"
    }
}

function Get-ListingScanConfig {
    param(
        [Parameter(Mandatory = $true)] $Config
    )

    if (-not $Config.listingScan -or $Config.listingScan.enabled -eq $false) {
        return $null
    }

    $url = [string] $Config.listingScan.url
    if ([string]::IsNullOrWhiteSpace($url)) {
        $url = 'https://www.apple.com.cn/shop/refurbished/mac/mac-studio'
    }

    $titleContains = [string] $Config.listingScan.titleContains
    if ([string]::IsNullOrWhiteSpace($titleContains)) {
        $titleContains = 'Mac Studio'
    }

    [pscustomobject]@{
        Url                  = $url
        TitleContains        = $titleContains
        AlertOnListingSignal = [bool] $Config.listingScan.alertOnListingSignal
    }
}

function Update-AvailabilityStateAndAlert {
    param(
        [Parameter(Mandatory = $true)] $Availability,
        [Parameter(Mandatory = $true)] [hashtable] $State,
        [Parameter(Mandatory = $true)] [DateTime] $Now,
        [Parameter(Mandatory = $true)] [TimeSpan] $RepeatAfter,
        [Parameter(Mandatory = $true)] $Config,
        [Parameter(Mandatory = $true)] [hashtable] $AlertedProductIds,
        [string] $StateUrl = $null
    )

    $productId = $Availability.ProductId
    $stateKey = Get-AppleAvailabilityStateKey -Availability $Availability
    $previous = $State[$stateKey]
    $decision = Get-AppleAlertDecision `
        -IsAvailable ([bool] $Availability.IsAvailable) `
        -PreviousState $previous `
        -Now $Now `
        -RepeatAfter $RepeatAfter `
        -OpenBrowserEnabled ([bool] $Config.notifications.openBrowser) `
        -NoNotify ([bool] $NoNotify)

    $source = if ($Availability.Source) { [string] $Availability.Source } else { 'product' }
    $displayUrl = if ($StateUrl) { $StateUrl } else { [string] $Availability.Url }
    Write-MonitorLog -Message ("Checked {0}: source={1}; available={2}; price={3}; reason={4}" -f $displayUrl, $source, $Availability.IsAvailable, $Availability.Price, $Availability.Reason)

    if ($decision.ShouldAlert) {
        $excludedUrls = @()
        if ($Config.alertExclusions -and $Config.alertExclusions.urls) {
            $excludedUrls = @($Config.alertExclusions.urls)
        }

        if (Test-AppleAvailabilityAlertExcluded -Availability $Availability -ExcludedUrls $excludedUrls) {
            Write-MonitorLog -Message ("Alert suppressed by exclusion: {0} | {1}" -f $Availability.ProductId, $Availability.Url)
        }
        elseif (-not $AlertedProductIds.ContainsKey($productId)) {
            Write-MonitorLog -Level 'ALERT' -Message ("Available: {0} | {1} | {2}" -f $Availability.Title, $Availability.Price, $Availability.Url)
            Send-Alert -Availability $Availability -Config $Config -OpenBrowser ([bool] $decision.ShouldOpenBrowser)
            $AlertedProductIds[$productId] = $true
        }
        else {
            Write-MonitorLog -Message ("Duplicate alert suppressed in same cycle for productId={0}" -f $productId)
        }
    }

    $State[$stateKey] = [ordered]@{
        url               = $Availability.Url
        discoveredUrl     = $Availability.DiscoveredUrl
        productId         = $productId
        productCode       = $Availability.ProductCode
        stateKey          = $stateKey
        source            = $source
        title             = $Availability.Title
        price             = $Availability.Price
        lastAvailable     = $Availability.IsAvailable
        lastReason        = $Availability.Reason
        lastCheckedAt     = $Now.ToString('o')
        lastAlertAt       = if ($decision.LastAlertAt) { $decision.LastAlertAt.ToString('o') } else { $null }
        lastBrowserOpenAt = if ($decision.LastBrowserOpenAt) { $decision.LastBrowserOpenAt.ToString('o') } else { $null }
    }
}

function Invoke-MonitorCycle {
    param(
        [Parameter(Mandatory = $true)] $Config
    )

    $cycleStartedAt = Get-Date
    $state = Read-AlertState
    $now = Get-Date
    $repeatAfter = [TimeSpan]::FromSeconds([int] $Config.repeatAlertAfterSeconds)
    $alertedProductIds = @{}
    $requests = New-Object System.Collections.Generic.List[object]
    $listingConfig = Get-ListingScanConfig -Config $Config

    Invoke-ServerLocalEvents -Config $Config

    foreach ($product in @($Config.products)) {
        if ($product.enabled -eq $false) {
            continue
        }

        $requests.Add([pscustomobject]@{
                Kind    = 'product'
                Url     = [string] $product.url
                Product = $product
            })
    }

    if ($listingConfig) {
        $requests.Add([pscustomobject]@{
                Kind          = 'listing'
                Url           = $listingConfig.Url
                ListingConfig = $listingConfig
            })
    }

    $requestArray = $requests.ToArray()
    $fetchResults = Invoke-ApplePageFetchMany `
        -Requests $requestArray `
        -UserAgent $Config.userAgent `
        -TimeoutSeconds ([int] $Config.requestTimeoutSeconds)

    foreach ($result in @($fetchResults | Where-Object { $_.Request.Kind -eq 'product' })) {
        if ($result.Error) {
            Write-MonitorLog -Level 'ERROR' -Message ("Failed to check {0}: {1}" -f $result.Url, $result.Error)
            continue
        }

        try {
            $availability = Get-AppleProductAvailability -Html $result.Html -Url $result.Url
            Update-AvailabilityStateAndAlert `
                -Availability $availability `
                -State $state `
                -Now $now `
                -RepeatAfter $repeatAfter `
                -Config $Config `
                -AlertedProductIds $alertedProductIds `
                -StateUrl $result.Url
        }
        catch {
            Write-MonitorLog -Level 'ERROR' -Message ("Failed to parse {0}: {1}" -f $result.Url, $_.Exception.Message)
        }
    }

    foreach ($result in @($fetchResults | Where-Object { $_.Request.Kind -eq 'listing' })) {
        if ($result.Error) {
            Write-MonitorLog -Level 'ERROR' -Message ("Failed to check {0}: {1}" -f $result.Url, $result.Error)
            continue
        }

        try {
            $listingScan = $result.Request.ListingConfig
            $listingAvailabilities = @(
                Get-AppleRefurbListingAvailabilities `
                    -Html $result.Html `
                    -Url $result.Url `
                    -TitleContains $listingScan.TitleContains
            )
            Write-MonitorLog -Message ("Listing scan {0}: matched={1}; elapsedMs={2}" -f $result.Url, $listingAvailabilities.Count, $result.ElapsedMs)

            if (-not $listingScan.AlertOnListingSignal) {
                continue
            }

            foreach ($availability in $listingAvailabilities) {
                Update-AvailabilityStateAndAlert `
                    -Availability $availability `
                    -State $state `
                    -Now $now `
                    -RepeatAfter $repeatAfter `
                    -Config $Config `
                    -AlertedProductIds $alertedProductIds `
                    -StateUrl $result.Url
            }
        }
        catch {
            Write-MonitorLog -Level 'ERROR' -Message ("Failed to parse listing {0}: {1}" -f $result.Url, $_.Exception.Message)
        }
    }

    Write-AlertState -State $state
    $cycleElapsedMs = [int] ((Get-Date) - $cycleStartedAt).TotalMilliseconds
    Write-MonitorLog -Message ("Cycle completed: requests={0}; elapsedMs={1}" -f $requestArray.Count, $cycleElapsedMs)
}

try {
    Write-MonitorLog -Message "Monitor started. PID=$PID Once=$Once NoNotify=$NoNotify"

    do {
        $config = Read-MonitorConfig
        Invoke-MonitorCycle -Config $config

        if (-not $Once) {
            Start-Sleep -Seconds ([int] $config.intervalSeconds)
        }
    }
    while (-not $Once)
}
finally {
    Write-MonitorLog -Message "Monitor stopped. PID=$PID"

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
