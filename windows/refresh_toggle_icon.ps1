$ErrorActionPreference = 'Stop'
$configPath = Join-Path $PSScriptRoot 'pc_power_toggle.config.psd1'
$tailscaleExe = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
$powerOnIcon = Join-Path $PSScriptRoot 'power_on.ico'
$powerOffIcon = Join-Path $PSScriptRoot 'power_off.ico'
$powerUnknownIcon = Join-Path $PSScriptRoot 'power_unknown.ico'

function Get-NextAction([string]$PeerName) {
  try {
    if (-not (Test-Path -LiteralPath $tailscaleExe)) { return 'UNKNOWN' }
    $statusLines = @(& $tailscaleExe status --json 2>$null)
    if ($LASTEXITCODE -ne 0 -or $statusLines.Count -eq 0) { return 'UNKNOWN' }
    $status = ($statusLines -join [Environment]::NewLine) | ConvertFrom-Json
    if ($status.BackendState -ne 'Running' -or $null -eq $status.Peer) { return 'UNKNOWN' }

    $escapedPeer = [regex]::Escape($PeerName.TrimEnd('.'))
    $matches = @($status.Peer.PSObject.Properties | ForEach-Object { $_.Value } | Where-Object {
      $_.HostName -ieq $PeerName -or $_.DNSName -match "(?i)^$escapedPeer(?:\.|$)"
    })
    if ($matches.Count -ne 1 -or $null -eq $matches[0].Online) { return 'UNKNOWN' }
    if ($matches[0].Online) { return 'OFF' }
    return 'ON'
  } catch {
    return 'UNKNOWN'
  }
}

function Set-ShortcutIcon([string]$NextAction, [string]$ShortcutPath) {
  if (-not (Test-Path -LiteralPath $ShortcutPath)) { return }
  $iconPath = switch ($NextAction) {
    'ON' { $powerOnIcon }
    'OFF' { $powerOffIcon }
    default { $powerUnknownIcon }
  }
  if (-not (Test-Path -LiteralPath $iconPath)) { return }

  $shell = New-Object -ComObject WScript.Shell
  $link = $shell.CreateShortcut($ShortcutPath)
  $iconLocation = "$iconPath,0"
  if ($link.IconLocation -ne $iconLocation) {
    $link.IconLocation = $iconLocation
    $link.Save()
  }
}

function Update-ShortcutIcon {
  try {
    if (-not (Test-Path -LiteralPath $configPath)) { return }
    $config = Import-PowerShellDataFile -LiteralPath $configPath
    if (-not $config.ContainsKey('TailscalePeer') -or -not $config.ContainsKey('DesktopShortcutName')) { return }
    if ([string]::IsNullOrWhiteSpace([string]$config.TailscalePeer) -or [string]::IsNullOrWhiteSpace([string]$config.DesktopShortcutName)) { return }

    $shortcutPath = Join-Path ([Environment]::GetFolderPath('Desktop')) ([string]$config.DesktopShortcutName)
    $nextAction = Get-NextAction ([string]$config.TailscalePeer)
    Set-ShortcutIcon $nextAction $shortcutPath
  } catch {
    # Keep the monitor quiet; the toggle itself shows a user-facing error if status is unavailable.
  }
}

$mutex = $null
try {
  $mutex = [System.Threading.Mutex]::new($false, 'Local\PCPowerSwitchIconRefresh')
  if (-not $mutex.WaitOne(0)) { exit 0 }
} catch {
  exit 0
}

try {
  while ($true) {
    Update-ShortcutIcon
    Start-Sleep -Seconds 20
  }
} finally {
  try { $mutex.ReleaseMutex() } catch { }
  if ($null -ne $mutex) { $mutex.Dispose() }
}
