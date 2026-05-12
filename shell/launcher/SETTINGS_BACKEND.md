# Settings Backend Service

## Problem

The launcher UI settings screen was saving settings to `~/.opengameos/settings.json` when the user pressed the B button to go back, but these settings were not being applied to the actual system backend. The settings only existed in the JSON file without any mechanism to apply them to hardware/software.

## Solution

A new backend service (`settings_backend.py`) has been created that:

1. **Monitors** the settings JSON file for changes
2. **Applies** settings to the actual system when they change
3. **Runs as a systemd service** in the background

## Architecture

```
┌─────────────────┐
│  Settings UI    │  (Frontend - Pygame)
│  settings_screen│
└────────┬────────┘
         │ Saves to
         ▼
┌─────────────────┐
│ settings.json   │  (Configuration File)
└────────┬────────┘
         │ Watched by
         ▼
┌─────────────────┐
│ settings_backend│  (Backend Service)
│     .py         │
└────────┬────────┘
         │ Applies to
         ▼
┌─────────────────┐
│ System Hardware │  (Display, Audio, Network, etc.)
│   & Software    │
└─────────────────┘
```

## What Gets Applied

The backend service applies the following settings:

### Display Settings
- Resolution and refresh rate (via xrandr)
- Brightness (via xrandr and /sys/class/backlight)
- VSync, HDR, color depth

### Audio Settings
- Output device/sink (via pactl)
- Master volume (via pactl)
- Sample rate (via PipeWire config)

### Network Settings
- WiFi enable/disable (via nmcli)
- Ethernet enable/disable
- DNS configuration (via NetworkManager)

### Controller Settings
- Rumble enable/intensity
- Button mapping (A/B swap)
- Deadzone configuration

### Streaming Settings
- Moonlight/streaming client configuration
- Codec, bitrate, resolution, FPS

### System Settings
- CPU governor (via /sys/devices/system/cpu)
- GPU power profile (via /sys/class/drm)

## Installation

1. **Copy the backend service:**
   ```bash
   sudo cp services/systemd/ogos-settings-backend.service /etc/systemd/user/
   ```

2. **Enable and start the service:**
   ```bash
   systemctl --user enable ogos-settings-backend.service
   systemctl --user start ogos-settings-backend.service
   ```

3. **Check service status:**
   ```bash
   systemctl --user status ogos-settings-backend.service
   ```

4. **View logs:**
   ```bash
   journalctl --user -u ogos-settings-backend.service -f
   # or
   tail -f ~/.opengameos/settings_backend.log
   ```

## How It Works

1. User changes a setting in the UI (e.g., volume, resolution)
2. User presses B to go back
3. Settings screen saves changes to `~/.opengameos/settings.json`
4. Backend service detects file modification (checks every second)
5. Backend loads new settings and applies them to the system
6. System hardware/software is updated with new settings

## Permissions

Some settings require elevated permissions:
- CPU governor changes
- GPU power profile changes
- Backlight brightness (on some systems)

The service will attempt to use `pkexec` for these operations. You may need to configure polkit rules for passwordless access.

## Troubleshooting

### Settings not applying?

1. Check if the backend service is running:
   ```bash
   systemctl --user status ogos-settings-backend.service
   ```

2. Check the logs:
   ```bash
   tail -f ~/.opengameos/settings_backend.log
   ```

3. Verify the settings file exists:
   ```bash
   cat ~/.opengameos/settings.json
   ```

### Permission errors?

Some settings require root/elevated permissions. Check the logs for "PermissionError" messages. You may need to:

1. Add your user to relevant groups (video, audio, etc.)
2. Configure polkit rules for passwordless pkexec
3. Run the service with appropriate capabilities

### Settings reverting?

Some settings may be overridden by other system services (e.g., power management). Check for conflicts with:
- TLP (power management)
- laptop-mode-tools
- GNOME/KDE power settings
- Other desktop environment settings

## Development

To test the backend without the systemd service:

```bash
cd /home/sujeet/SOFTWARES/OpenGame\ OS/shell/launcher
python3 core/settings_backend.py
```

The backend will run in the foreground and log to both console and `~/.opengameos/settings_backend.log`.

## Future Improvements

- [ ] Add D-Bus interface for immediate setting application
- [ ] Implement setting validation before applying
- [ ] Add rollback mechanism for failed settings
- [ ] Support for per-game settings profiles
- [ ] Integration with gamemode for automatic profile switching
- [ ] Web interface for remote configuration
