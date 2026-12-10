# Windows remote toggle setup

The optional Windows shortcut combines a Tailscale peer check with Windows OpenSSH:

- Peer online: show the OFF icon, ask for confirmation, then run `shutdown.exe /s /t 0` through SSH.
- Peer offline: show the ON icon, send one Adafruit IO command, and wait silently for Tailscale to report the peer online. After confirmation, change to the OFF icon and show success. If the five-minute wait expires, show a timeout message and do not resend the pulse.
- If Tailscale is not in `Running` state or the peer cannot be identified exactly, show a `?` icon and send no power command. Do not treat a Tailscale error as proof that the PC is off.
- The shortcut icon is synchronized every 20 seconds while the user is signed in, and after sign-in. This checks Tailscale reachability; it is not a motherboard power sensor. If Tailscale is unavailable, the icon changes to `?`.

## Configure the shortcut

1. Run `windows/install.ps1`. It installs the helper, the ON/OFF switch icons, and a hidden icon monitor in the current user's Startup folder. Re-running it refreshes the scripts and shortcut without overwriting existing configuration or credentials.
2. Edit `%LOCALAPPDATA%\PCPowerSwitch\pc_power_toggle.config.psd1`. Set `TailscalePeer`, `SshHost`, `SshUsername`, `SshPrivateKeyPath`, `AdafruitIoUsername`, `CommandFeed`, and `DesktopShortcutName` for your setup.
3. Put the real Adafruit IO key in `%LOCALAPPDATA%\PCPowerSwitch\mqtt_secrets.h`. The installer only creates an example file; it does not invent or retrieve credentials.
4. Keep the configuration file, real secrets header, and SSH private key local. Never commit them.

The SSH public key must be installed in the target Windows account's authorized_keys, and the target must have Windows OpenSSH Server enabled. Use the Tailscale DNS name for both peer and SSH host when available.

## Test safely

The icon monitor is started at sign-in and while the installer is running. It can be stopped by deleting `PCPowerSwitch Icon Sync.lnk` from the user's Startup folder and ending the hidden `refresh_toggle_icon.ps1` PowerShell process (or by signing out). The monitor does not send power commands.

Before testing shutdown, confirm the target is online and SSH identifies it as the expected Windows PC. Before testing startup, confirm the target is actually off. The start request is a physical power-button pulse and can turn an already-running PC off. If an Adafruit IO request times out, check the PC before trying again.

## Troubleshooting

- If clicking the shortcut reports incomplete setup, check that `%LOCALAPPDATA%\PCPowerSwitch\pc_power_toggle.config.psd1` and `%LOCALAPPDATA%\PCPowerSwitch\mqtt_secrets.h` exist and contain real local settings. The installer creates example files, but does not supply private credentials. If either file is missing, the helper stops before sending a power request.
- If Tailscale reports `NoState`, is still starting, or cannot identify exactly one peer, the helper shows `?` and sends no power command. Reconnect Tailscale on the controller PC first. Do not treat an unavailable Tailscale status as proof that JAZZ is off.
- The icon monitor updates every 20 seconds. It checks both `tailscale status --json` and a live `tailscale ping --until-direct=false`; a responding JAZZ maps to the OFF button (shutdown is next). If Tailscale says online but JAZZ does not answer, it maps to `?` rather than risking the wrong power action. A listed machine in the admin console is not proof that it is currently connected; the console also has a `lastseen:connected` filter.
- To force a one-time refresh, run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\PCPowerSwitch\refresh_toggle_icon.ps1" -Once`. The monitor records only state/reason codes in `%LOCALAPPDATA%\PCPowerSwitch\icon_refresh.log`; it does not log credentials.
- The installer adds a UTF-8 BOM to existing BOM-less UTF-8 configuration files. This keeps Japanese shortcut names readable to Windows PowerShell 5.1, which otherwise reads BOM-less UTF-8 using the system ANSI code page.
