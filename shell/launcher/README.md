# OpenGame OS — Game Launcher

The **Game Launcher** is the primary user interface of OpenGame OS.
It replaces the traditional desktop environment — the system boots directly
into this fullscreen shell, which manages your game library, launches games,
and exposes system settings.

Built with **Python 3.11+** and **Pygame / pygame-ce** for maximum hardware
compatibility and zero dependency on a desktop compositor.

---

## Table of Contents

1. [How It Works](#how-it-works)
2. [File Structure](#file-structure)
3. [Installation & Boot Setup](#installation--boot-setup)
4. [Adding Games](#adding-games)
5. [Controller Navigation Guide](#controller-navigation-guide)
6. [Keyboard Shortcuts](#keyboard-shortcuts)
7. [In-Game Overlay](#in-game-overlay)
8. [Settings Reference](#settings-reference)
9. [Game Compatibility Layers](#game-compatibility-layers)
10. [System Monitor Details](#system-monitor-details)
11. [Extending the Launcher](#extending-the-launcher)

---

## How It Works

```
Boot (systemd / SysV init)
        │
        ▼
  startx / Weston (minimal Wayland or X11 compositor)
        │
        ▼
  python3 main.py          ← this launcher
        │
        ├─ GameLibrary.scan()          → reads Steam, Heroic, custom JSONs
        ├─ SystemMonitor.start()       → background thread, polls /proc + /sys
        ├─ GameRunner (idle)           → waits for launch requests
        │
        ▼
  Pygame main loop @ 60 FPS
        │
        ├─ HomeScreen      → game grid, category tabs, search
        ├─ SettingsScreen  → all system settings
        └─ Overlay         → Guide+Start HUD (FPS, temps, quick settings)
```

When a game is launched:

```
GameRunner.launch(entry)
        │
        ├─ PowerManager.boost()     → sets CPU governor to 'performance'
        │                              sets AMDGPU DPM to 'high'
        │                              enables Nvidia persistence mode
        ├─ Build launch command     → native / proton / wine / waydroid
        ├─ subprocess.Popen(...)    → game runs as child process
        │
        [game plays...]
        │
        ├─ PowerManager.restore()   → restores CPU + GPU state
        └─ GameLibrary.update_played() → records play time
```

---

## File Structure

```
shell/launcher/
├── main.py                    ← Entry point — run this
├── requirements.txt           ← Python dependencies
├── README.md                  ← This file
│
├── ui/
│   ├── home_screen.py         ← Game grid with categories and search
│   ├── game_card.py           ← Single game card widget
│   ├── settings_screen.py     ← System settings UI
│   └── overlay.py             ← In-game HUD overlay
│
├── core/
│   ├── game_library.py        ← Game scanning (Steam, Heroic, custom)
│   ├── game_runner.py         ← Process launch + power management
│   └── system_monitor.py      ← /proc + /sys hardware stats
│
└── assets/                    ← Static files (see assets/README.md)
    ├── fonts/
    │   ├── Inter-Regular.ttf
    │   └── Inter-Bold.ttf
    ├── background.png
    ├── logo.png
    └── default_cover.png
```

---

## Installation & Boot Setup

### 1. Install dependencies

```sh
cd shell/launcher
pip install -r requirements.txt
```

### 2. Test in windowed mode

```sh
python3 main.py
```

Press `F11` to toggle fullscreen. Press `Escape` to quit.

### 3. Set up for boot (systemd + X11)

Create `/etc/systemd/system/opengameos-launcher.service`:

```ini
[Unit]
Description=OpenGame OS Launcher
After=graphical.target

[Service]
User=gamer
Environment=DISPLAY=:0
ExecStartPre=/usr/bin/startx /usr/bin/openbox --config /etc/opengameos/openbox.xml
ExecStart=/usr/bin/python3 /opt/opengameos/shell/launcher/main.py
Restart=on-failure
RestartSec=3

[Install]
WantedBy=graphical.target
```

Enable it:

```sh
systemctl enable opengameos-launcher
systemctl start opengameos-launcher
```

### 4. Set up for boot (Wayland / Cage kiosk)

```ini
ExecStart=/usr/bin/cage -- python3 /opt/opengameos/shell/launcher/main.py
```

[Cage](https://github.com/nicowillis/cage) is a minimal Wayland kiosk compositor.

---

## Adding Games

### Steam games (automatic)

Install Steam and log in. The launcher scans these paths automatically:

- `~/.steam/steam/steamapps/appmanifest_*.acf`
- `~/.local/share/Steam/steamapps/` (Flatpak Steam)
- Additional library folders are read from `libraryfolders.vdf`

### Heroic Games Launcher (Epic / GOG) — automatic

Install [Heroic](https://heroicgameslauncher.com/) and download games.
The launcher reads:

- `~/.config/heroic/store/legendary/installed.json` (Epic)
- `~/.config/heroic/GamesConfig/*.json` (GOG)

### Custom games (JSON)

Create one JSON file per game (or an array of games in one file) in
`~/.opengameos/games/`:

```json
{
  "id": "factorio",
  "name": "Factorio",
  "launch_cmd": ["/home/gamer/games/factorio/bin/x64/factorio"],
  "compat": "native",
  "cover_path": "/home/gamer/pictures/factorio_cover.jpg",
  "description": "Build and manage factories.",
  "tags": ["strategy", "automation"]
}
```

**Fields:**

| Field | Type | Required | Description |
|---|---|---|---|
| `id` | string | No | Unique identifier (auto-generated from name if omitted) |
| `name` | string | **Yes** | Display name |
| `launch_cmd` | list of strings | **Yes** | Command + arguments (argv) |
| `compat` | string | No | `native` \| `proton` \| `wine` \| `android` \| `streaming` |
| `cover_path` | string | No | Absolute path to cover image |
| `installed` | bool | No | `true` (default) |
| `streaming` | bool | No | `false` (default) — shows in Streaming tab |
| `favourite` | bool | No | `false` (default) |
| `description` | string | No | Short description |
| `tags` | list | No | Freeform tags |

The launcher rescans `~/.opengameos/games/` every time it starts.
You can trigger a re-scan at runtime (future feature).

### Streaming games

Add a game with `"compat": "streaming"` and set `launch_cmd` to your
streaming client command:

```json
{
  "name": "My PC via Moonlight",
  "launch_cmd": ["moonlight", "stream", "192.168.1.50", "Desktop"],
  "compat": "streaming",
  "streaming": true
}
```

---

## Controller Navigation Guide

The launcher is designed for **first-player controller** navigation.
Any XInput-compatible gamepad works (Xbox, PS4/PS5 via SDL mapping, 8BitDo, etc.).

### Home Screen

| Button | Action |
|---|---|
| **Left stick / D-pad** | Move between game cards |
| **A (Cross)** | Launch selected game |
| **B (Circle)** | Open Settings screen |
| **LB (L1)** | Previous category tab |
| **RB (R1)** | Next category tab |
| **Y (Triangle)** | Toggle Favourite on selected game |
| **Guide + Start** | Open / close in-game Overlay |

### Settings Screen

| Button | Action |
|---|---|
| **Left stick ↑↓ / D-pad ↑↓** | Move between settings items |
| **A (Cross)** | Toggle or activate selected item |
| **LB / ←** | Decrease value / cycle left |
| **RB / →** | Increase value / cycle right |
| **B (Circle)** | Go back to Home screen |

### In-Game Overlay

| Button | Action |
|---|---|
| **Guide + Start** | Toggle overlay on/off |
| **LB** | Select previous quick-action |
| **RB** | Select next quick-action |
| **B (Circle)** | Close overlay |
| **A (Cross)** | Return to launcher (home screen) |

### Multiple controllers

The launcher supports hot-plugging. All connected controllers can navigate
the UI simultaneously. The overlay combo (Guide + Start) must come from the
**same** controller to prevent accidental triggers.

---

## Keyboard Shortcuts

For development, testing, or keyboard-only setups.

### Home Screen

| Key | Action |
|---|---|
| `Arrow keys` | Navigate game grid |
| `Enter` / `Space` | Launch selected game |
| `Tab` | Next category |
| `Shift+Tab` | Previous category |
| `S` | Open search bar |
| `Escape` | Quit launcher |
| `F1` | Toggle in-game overlay |
| `F11` | Toggle fullscreen |

### Search bar (active when `S` is pressed)

| Key | Action |
|---|---|
| Type | Filter games by name |
| `Enter` | Confirm search (close bar, keep filter) |
| `Backspace` | Delete last character |
| `Escape` | Cancel search (clear filter) |

### Settings Screen

| Key | Action |
|---|---|
| `↑` / `↓` | Move between items |
| `←` / `→` | Change value |
| `Enter` | Toggle or activate |
| `Escape` | Go back to Home |

---

## In-Game Overlay

Press **Guide + Start** (or **F1** from the launcher) to open the overlay.
The overlay slides in from the right side of the screen and shows:

| Section | Data shown |
|---|---|
| **FPS** | Current frame rate (colour-coded: green ≥55, orange ≥30, red <30) |
| **CPU** | Overall usage %, temperature °C, per-core mini bars |
| **RAM** | Used / Total in GB, usage bar |
| **GPU** | Usage %, temperature °C, VRAM used/total |
| **Network** | Download and upload KB/s or MB/s |
| **Quick Settings** | Volume and Brightness sliders (navigate with LB/RB) |

The overlay is non-blocking — it runs as an additional draw pass on the
existing frame. Stats are polled by a background thread every 1 second,
so opening the overlay has zero impact on game performance.

---

## Settings Reference

### Display
- **Resolution** — switches the X display mode via `xrandr`
- **Refresh Rate** — stored in config, applied via xrandr (60/120/144/165/240 Hz)
- **VSync** — toggle (requires game support)
- **HDR** — toggle (requires HDR-capable display and compositor)
- **Colour Depth** — 8-bit / 10-bit / 12-bit
- **Brightness** — 10–100%

### Audio
- **Output Device** — lists PulseAudio / PipeWire sinks (via `pactl`)
- **Master Volume** — 0–100%, applied with `pactl`
- **Surround Sound** — 5.1 / 7.1 toggle
- **Sample Rate** — 44100 / 48000 / 96000 Hz

### Network
- **Interface** — select active NIC
- **WiFi / Ethernet** — enable / disable
- **IPv6** — toggle
- **DNS** — DHCP / Cloudflare / Google / Quad9

### Controller
- **Rumble** — enable / disable haptic feedback
- **Rumble Intensity** — 0–100%
- **Swap A/B** — Nintendo layout support
- **Deadzone Preset** — Small (0.15) / Medium (0.25) / Large (0.35)
- **Pair Bluetooth** — triggers `bluetoothctl scan on`

### Cloud Streaming
- **Enable Streaming** — shows streaming games in the library
- **Client** — Moonlight / Chiaki / Steam Remote Play
- **Video Codec** — H.264 / HEVC / AV1
- **Bitrate** — 5–150 Mbps
- **Stream Resolution** — 720p / 1080p / 1440p / 4K
- **FPS Limit** — 30 / 60 / 90 / 120

All settings are saved to `~/.opengameos/settings.json`.

---

## Game Compatibility Layers

| Layer | When used | What happens |
|---|---|---|
| `native` | Linux-native binaries | `exec` directly |
| `proton` | Windows games via Steam | Launches with Proton (auto-detected version) |
| `wine` | Windows games (manual) | `wine64` or `wine` |
| `android` | Android games | `waydroid app launch <pkg>` or `anbox` |
| `streaming` | Cloud-streamed | Pass-through (Moonlight / Chiaki handles it) |

**Proton detection order:**
1. `Proton - Experimental` (latest Steam)
2. `Proton 8.0`
3. `Proton 7.0`
4. Steam Runtime (`ubuntu12_32/steam-runtime/run.sh`)
5. Falls back to `wine64`

**Environment variables** injected for all games:
- `DXVK_ASYNC=1` — async shader compilation (reduces stutter)
- `mesa_glthread=true` — Mesa multi-threaded GL
- `RADV_PERFTEST=aco` — AMD Vulkan ACO compiler
- `vblank_mode=0` — disables Mesa vsync (use in-game vsync instead)

---

## System Monitor Details

The `SystemMonitor` reads directly from Linux kernel interfaces:

| Stat | Source |
|---|---|
| CPU usage | `/proc/stat` (delta between polls) |
| Per-core usage | `/proc/stat` cpu0…cpuN |
| CPU temperature | `/sys/class/hwmon/hwmonN/temp1_input` (k10temp / coretemp) |
| CPU frequency | `/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq` |
| RAM | `/proc/meminfo` (MemTotal, MemFree, Buffers, Cached) |
| AMD GPU usage | `/sys/class/drm/card0/device/gpu_busy_percent` |
| AMD GPU temp | `/sys/class/drm/card0/device/hwmon/hwmonN/temp1_input` |
| AMD VRAM | `/sys/class/drm/card0/device/mem_info_vram_{used,total}` |
| Nvidia GPU | `nvidia-smi --query-gpu` (CSV format) |
| Intel GPU | `/sys/class/drm/card0/gt_cur_freq_mhz` |
| Network | `/proc/net/dev` (byte delta / second) |
| Disk I/O | `/proc/diskstats` (sector delta / second) |

All reads are non-blocking and happen in a dedicated daemon thread.
The main Pygame thread never touches `/proc` or `/sys` directly.

---

## Extending the Launcher

### Adding a new screen

1. Create `ui/my_screen.py` with a class that has:
   - `handle_keydown(event)`, `handle_button(event)`, `handle_button_up(event)`
   - `handle_axis(event)`, `handle_hat(event)`
   - `update(dt: float)`, `draw()`
2. Add a new constant to `AppState` (e.g. `SCREEN_MY_SCREEN = "my_screen"`)
3. Instantiate the screen in `main.py` and route events in the main loop.

### Adding a new game source

1. Add a `_scan_mysource()` method to `GameLibrary`
2. Call it from `scan()` and extend the merge logic
3. Return a list of `GameEntry` objects with correct `source=` tag

### Adding per-game launch options

Extend the `GameEntry` dataclass with extra fields, update `game_runner.py`'s
`COMPAT_BUILDERS` dict, and add a UI for editing them in the settings screen.

---

## Logs

The launcher writes logs to `~/.opengameos/launcher.log` (and stdout).
Log level is `DEBUG` by default. To reduce verbosity, change the level
in `main.py`:

```python
logging.basicConfig(level=logging.INFO, ...)
```

---

## License

OpenGame OS is open-source. See the root `LICENSE` file for details.
