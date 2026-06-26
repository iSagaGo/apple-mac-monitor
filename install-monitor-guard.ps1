$ErrorActionPreference = 'Stop'

$Root = $PSScriptRoot
$TaskName = 'AppleMacStockMonitorGuard'
$StartScript = Join-Path $Root 'start-monitor-guard.ps1'
$ShortcutPath = Join-Path ([Environment]::GetFolderPath('Startup')) "$TaskName.lnk"

if (-not (Test-Path -LiteralPath $StartScript)) {
    throw "Guard starter not found: $StartScript"
}

$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($ShortcutPath)
$shortcut.TargetPath = 'powershell.exe'
$shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $StartScript
$shortcut.WorkingDirectory = $Root
$shortcut.WindowStyle = 7
$shortcut.Description = 'Starts the Apple Mac monitor guard for the current Windows user.'
$shortcut.Save()

& $StartScript

Write-Host "Installed startup guard: $ShortcutPath"
Write-Host "Guard starter: $StartScript"
Write-Host 'Interval: 30 minutes while the user session is running'
