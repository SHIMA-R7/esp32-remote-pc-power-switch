param(
  [switch]$Once
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Web.Extensions
$script:jsonSerializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$configPath = Join-Path $PSScriptRoot 'pc_power_toggle.config.psd1'
$tailscaleExe = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
$powerOnIcon = Join-Path $PSScriptRoot 'power_on.ico'
$powerOffIcon = Join-Path $PSScriptRoot 'power_off.ico'
$powerUnknownIcon = Join-Path $PSScriptRoot 'power_unknown.ico'
$logPath = Join-Path $PSScriptRoot 'icon_refresh.log'
$script:statusReason = 'not-checked'
$script:lastLogEntry = ''

if (-not ('PCPowerSwitchShellNotify' -as [type])) {
  Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class PCPowerSwitchShellNotify {
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
  public static extern void SHChangeNotify(uint eventId, uint flags, string itemPath, IntPtr item2);
}
"@
}

$script:loadedConfig = $null
$script:configLoadReason = 'configuration-missing'
if (Test-Path -LiteralPath $configPath) {
  try {
    $configText = [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8)
    function Get-ConfigString([string]$Text, [string]$Name) {
      $pattern = '(?m)^\s*' + [regex]::Escape($Name) + '\s*=\s*[''"](?<value>[^''"]*)[''"]'
      $match = [regex]::Match($Text, $pattern)
      if (-not $match.Success) { throw "configuration-value-missing:$Name" }
      return $match.Groups['value'].Value
    }
    $script:loadedConfig = @{
      TailscalePeer = Get-ConfigString $configText 'TailscalePeer'
      DesktopShortcutName = Get-ConfigString $configText 'DesktopShortcutName'
    }
    $script:configLoadReason = ''
  } catch {
    $script:configLoadReason = '{0}: {1}' -f $_.Exception.GetType().Name, ($_.Exception.Message -replace '[\r\n]+', ' ')
  }
}

function Write-MonitorLog([string]$Message) {
  try {
    if ((Test-Path -LiteralPath $logPath) -and (Get-Item -LiteralPath $logPath).Length -gt 32768) {
      Set-Content -LiteralPath $logPath -Value '' -Encoding utf8
    }
    Add-Content -LiteralPath $logPath -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message" -Encoding utf8
  } catch { }
}

function Test-PeerReachable([string]$PeerName) {
  $pingLines = @(& $tailscaleExe ping --c 1 --timeout=2s --until-direct=false $PeerName 2>$null)
  return ($LASTEXITCODE -eq 0 -and (($pingLines -join [Environment]::NewLine) -match '(?im)^pong from\s'))
}

function Get-NextAction([string]$PeerName) {
  try {
    if (-not (Test-Path -LiteralPath $tailscaleExe)) {
      $script:statusReason = 'tailscale-cli-missing'
      return 'UNKNOWN'
    }

    $statusLines = @(& $tailscaleExe status --json 2>$null)
    if ($LASTEXITCODE -ne 0 -or $statusLines.Count -eq 0) {
      $script:statusReason = 'tailscale-status-unavailable'
      return 'UNKNOWN'
    }

    $status = $script:jsonSerializer.DeserializeObject(($statusLines -join [Environment]::NewLine))
    if ($status['BackendState'] -ne 'Running' -or $null -eq $status['Peer']) {
      $script:statusReason = 'tailscale-backend-not-running'
      return 'UNKNOWN'
    }

    $escapedPeer = [regex]::Escape($PeerName.TrimEnd('.'))
    $peerMatches = @($status['Peer'].Values | Where-Object {
      $_['HostName'] -ieq $PeerName -or $_['DNSName'] -match "(?i)^$escapedPeer(?:\.|$)"
    })
    if ($peerMatches.Count -ne 1) {
      $script:statusReason = 'peer-not-unique-or-status-missing'
      return 'UNKNOWN'
    }

    if (Test-PeerReachable $PeerName) {
      $script:statusReason = 'peer-reachable'
      return 'OFF'
    }

    if ($null -eq $peerMatches[0]['Online']) {
      $script:statusReason = 'peer-status-missing-and-unreachable'
      return 'UNKNOWN'
    }
    if ([bool]$peerMatches[0]['Online']) {
      $script:statusReason = 'peer-online-but-unreachable'
      return 'UNKNOWN'
    }

    $script:statusReason = 'peer-offline'
    return 'ON'
  } catch {
    $script:statusReason = 'tailscale-status-error'
    return 'UNKNOWN'
  }
}

function Set-ShortcutIcon([string]$NextAction, [string]$ShortcutPath) {
  if (-not (Test-Path -LiteralPath $ShortcutPath)) { throw 'shortcut-not-found' }
  $iconPath = switch ($NextAction) {
    'ON' { $powerOnIcon }
    'OFF' { $powerOffIcon }
    default { $powerUnknownIcon }
  }
  if (-not (Test-Path -LiteralPath $iconPath)) { throw 'icon-file-not-found' }

  $shell = New-Object -ComObject WScript.Shell
  $link = $shell.CreateShortcut($ShortcutPath)
  $iconLocation = "$iconPath,0"
  if ($link.IconLocation -ne $iconLocation) {
    $link.IconLocation = $iconLocation
    $link.Save()
    $verify = $shell.CreateShortcut($ShortcutPath)
    if ($verify.IconLocation -ne $iconLocation) { throw 'shortcut-icon-save-not-confirmed' }
    [PCPowerSwitchShellNotify]::SHChangeNotify(0x00002000, 0x0005, $ShortcutPath, [IntPtr]::Zero)
  }
}

function Update-ShortcutIcon {
  $desktop = [Environment]::GetFolderPath('Desktop')
  $shortcutPath = Join-Path $desktop 'PC電源切替（JAZZ）.lnk'
  try {
    if (-not (Test-Path -LiteralPath $configPath)) {
      $script:statusReason = 'configuration-missing'
      Set-ShortcutIcon 'UNKNOWN' $shortcutPath
      return 'UNKNOWN'
    }

    if ($null -eq $script:loadedConfig) {
      $script:statusReason = 'configuration-load-failed: {0}' -f $script:configLoadReason
      Set-ShortcutIcon 'UNKNOWN' $shortcutPath
      return 'UNKNOWN'
    }

    $config = $script:loadedConfig
    if (-not $config.ContainsKey('TailscalePeer') -or -not $config.ContainsKey('DesktopShortcutName') -or
        [string]::IsNullOrWhiteSpace([string]$config.TailscalePeer) -or
        [string]::IsNullOrWhiteSpace([string]$config.DesktopShortcutName)) {
      $script:statusReason = 'configuration-incomplete'
      Set-ShortcutIcon 'UNKNOWN' $shortcutPath
      return 'UNKNOWN'
    }

    $shortcutPath = Join-Path $desktop ([string]$config.DesktopShortcutName)
    $nextAction = Get-NextAction ([string]$config.TailscalePeer)
    Set-ShortcutIcon $nextAction $shortcutPath
    return $nextAction
  } catch {
    $script:statusReason = '{0}: {1}' -f $_.Exception.GetType().Name, ($_.Exception.Message -replace '[\r\n]+', ' ')
    return 'ERROR'
  }
}

if ($Once) {
  $action = Update-ShortcutIcon
  $entry = "action=$action reason=$script:statusReason"
  Write-MonitorLog $entry
  Write-Output $entry
  exit 0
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
    $action = Update-ShortcutIcon
    $entry = "action=$action reason=$script:statusReason"
    if ($entry -ne $script:lastLogEntry) {
      Write-MonitorLog $entry
      $script:lastLogEntry = $entry
    }
    Start-Sleep -Seconds 20
  }
} finally {
  try { $mutex.ReleaseMutex() } catch { }
  if ($null -ne $mutex) { $mutex.Dispose() }
}
