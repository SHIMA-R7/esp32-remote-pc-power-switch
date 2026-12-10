$ErrorActionPreference = 'Stop'
Import-Module Microsoft.PowerShell.Utility -ErrorAction Stop
$repoRoot = Split-Path -Parent $PSScriptRoot
$installDir = Join-Path $env:LOCALAPPDATA 'PCPowerSwitch'
New-Item -ItemType Directory -Path $installDir -Force | Out-Null

$assetsDir = Join-Path $repoRoot 'assets'
foreach ($iconName in @('power_on.ico', 'power_off.ico')) {
  $iconSource = Join-Path $assetsDir $iconName
  if (-not (Test-Path -LiteralPath $iconSource)) { throw "Required icon asset is missing: $iconSource" }
  Copy-Item -LiteralPath $iconSource -Destination (Join-Path $installDir $iconName) -Force
}
& (Join-Path $PSScriptRoot 'copy_icons.ps1') -OutputDirectory $installDir
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'pc_power_toggle.ps1') -Destination $installDir -Force
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'refresh_toggle_icon.ps1') -Destination $installDir -Force

$configPath = Join-Path $installDir 'pc_power_toggle.config.psd1'
$configExample = Join-Path $PSScriptRoot 'pc_power_toggle.config.example.psd1'
if (-not (Test-Path -LiteralPath $configPath)) {
  Copy-Item -LiteralPath $configExample -Destination $configPath
}

# Windows PowerShell 5.1 reads BOM-less UTF-8 as the active ANSI code page.
# Preserve existing settings while making non-ASCII values (such as shortcut names) readable.
$configBytes = [System.IO.File]::ReadAllBytes($configPath)
$hasEncodingBom = $false
if ($configBytes.Length -ge 3 -and $configBytes[0] -eq 0xEF -and $configBytes[1] -eq 0xBB -and $configBytes[2] -eq 0xBF) {
  $hasEncodingBom = $true
} elseif ($configBytes.Length -ge 2 -and
  (($configBytes[0] -eq 0xFF -and $configBytes[1] -eq 0xFE) -or
   ($configBytes[0] -eq 0xFE -and $configBytes[1] -eq 0xFF))) {
  $hasEncodingBom = $true
} elseif ($configBytes.Length -ge 4 -and
  (($configBytes[0] -eq 0x00 -and $configBytes[1] -eq 0x00 -and $configBytes[2] -eq 0xFE -and $configBytes[3] -eq 0xFF) -or
   ($configBytes[0] -eq 0xFF -and $configBytes[1] -eq 0xFE -and $configBytes[2] -eq 0x00 -and $configBytes[3] -eq 0x00))) {
  $hasEncodingBom = $true
}
if (-not $hasEncodingBom) {
  $strictUtf8 = [System.Text.UTF8Encoding]::new($false, $true)
  $configText = [System.IO.File]::ReadAllText($configPath, $strictUtf8)
  $utf8WithBom = [System.Text.UTF8Encoding]::new($true)
  [System.IO.File]::WriteAllText($configPath, $configText, $utf8WithBom)
}

$secretPath = Join-Path $installDir 'mqtt_secrets.h'
$secretExample = Join-Path $repoRoot 'firmware\esp32_pc_switch\mqtt_secrets.example.h'
if (-not (Test-Path -LiteralPath $secretPath)) {
  Copy-Item -LiteralPath $secretExample -Destination $secretPath
}

$config = Microsoft.PowerShell.Utility\Import-PowerShellDataFile -LiteralPath $configPath
$shortcutName = [string]$config.DesktopShortcutName
if ([string]::IsNullOrWhiteSpace($shortcutName)) { $shortcutName = 'Remote PC Power Switch.lnk' }
$shortcutPath = Join-Path ([Environment]::GetFolderPath('Desktop')) $shortcutName
$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($shortcutPath)
$powershellExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$shortcut.TargetPath = $powershellExe
$scriptPath = Join-Path $installDir 'pc_power_toggle.ps1'
$shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $scriptPath + '"'
$shortcut.WorkingDirectory = $installDir
$shortcut.IconLocation = (Join-Path $installDir 'power_unknown.ico') + ',0'
$shortcut.Description = 'Toggle the configured remote PC power state'
$shortcut.Save()

$refreshScript = Join-Path $installDir 'refresh_toggle_icon.ps1'
$startupDir = [Environment]::GetFolderPath('Startup')
New-Item -ItemType Directory -Path $startupDir -Force | Out-Null
$monitorShortcutPath = Join-Path $startupDir 'PCPowerSwitch Icon Sync.lnk'
$monitorShortcut = $shell.CreateShortcut($monitorShortcutPath)
$monitorShortcut.TargetPath = $powershellExe
$monitorShortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $refreshScript + '"'
$monitorShortcut.WorkingDirectory = $installDir
$monitorShortcut.Description = 'Keeps the JAZZ power shortcut icon synchronized with Tailscale status'
$monitorShortcut.Save()

$oldMonitors = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object {
  $_.CommandLine -and $_.CommandLine.IndexOf($refreshScript, [StringComparison]::OrdinalIgnoreCase) -ge 0
})
foreach ($oldMonitor in $oldMonitors) {
  Stop-Process -Id $oldMonitor.ProcessId -Force -ErrorAction SilentlyContinue
}
if ($oldMonitors.Count -gt 0) { Start-Sleep -Seconds 1 }

$null = & $refreshScript -Once
$monitorArguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $refreshScript + '"'
Start-Process -FilePath $powershellExe -ArgumentList $monitorArguments -WindowStyle Hidden

Write-Output "Installed to $installDir"
Write-Output "Shortcut: $shortcutPath"
Write-Output "Icon monitor starts at sign-in and checks Tailscale in the background: $monitorShortcutPath"
Write-Output 'Edit pc_power_toggle.config.psd1 and mqtt_secrets.h before using the shortcut.'
