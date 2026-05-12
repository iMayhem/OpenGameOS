# OpenGame OS — Game Compatibility Guide

> OpenGame OS supports five categories of games through distinct compatibility layers. This guide explains each layer, what technologies power it, and what performance to expect.

---

## Table of Contents

1. [Quick Reference — Game Compatibility Table](#quick-reference)
2. [Native Linux Games](#native-linux-games)
3. [Windows Games via Steam / Proton](#windows-games-via-steam--proton)
4. [Windows Games (Non-Steam) via Wine](#windows-games-non-steam-via-wine)
5. [Android Games via Waydroid](#android-games-via-waydroid)
6. [Emulated Games via RetroArch](#emulated-games-via-retroarch)
7. [Technology Stack Overview](#technology-stack-overview)
8. [Choosing the Right Approach](#choosing-the-right-approach)
9. [GPU Requirements by Layer](#gpu-requirements-by-layer)
10. [Layer Directory Structure](#layer-directory-structure)

---

## Quick Reference

### Game Compatibility Table

| Game Type | Compatibility Layer | Performance | Setup Complexity | See |
|---|---|---|---|---|
| **Native Linux** | Direct execution | Native (100%) | None | [→](#native-linux-games) |
| **Windows / Steam** | Steam + Proton-GE | 90–100% of Windows | Low (Steam handles it) | [→](#windows-games-via-steam--proton) |
| **Windows / Non-Steam (DX11)** | Wine + DXVK | 80–95% of native | Medium | [→](#windows-games-non-steam-via-wine) |
| **Windows / Non-Steam (DX12)** | Wine + VKD3D-Proton | 75–95% of native | Medium | [→](#windows-games-non-steam-via-wine) |
| **Android (x86_64 APK)** | Waydroid (AOSP container) | 100–120% of mobile | Medium | [→](#android-games-via-waydroid) |
| **Android (ARM APK)** | Waydroid + libndk | 80–95% of mobile | Medium | [→](#android-games-via-waydroid) |
| **Emulated / Retro (pre-PS2)** | RetroArch (libretro cores) | Exceeds original | Low | [→](#emulated-games-via-retroarch) |
| **Emulated / Retro (PS2/GC era)** | RetroArch / Standalone | Near-native original | Low–Medium | [→](#emulated-games-via-retroarch) |
| **Emulated / Modern (Switch, PS3)** | Standalone emulators | 60–100% of original | Medium–High | [→](#emulated-games-via-retroarch) |

### At a Glance: What to Use

```
Is the game a native Linux binary?
    YES → Run directly. Use runtime-check.sh if it crashes.
    NO  ↓

Is it on Steam?
    YES → Enable Steam Play / Proton-GE. Usually zero configuration.
    NO  ↓

Is it a Windows game (.exe)?
    YES → Use ogos-wine.sh (sets up DXVK + VKD3D-Proton automatically)
    NO  ↓

Is it an Android APK?
    YES → Use Waydroid (waydroid-setup.sh)
    NO  ↓

Is it a retro / console game?
    YES → Use RetroArch with the appropriate libretro core
```

---

## Native Linux Games

### How It Works

Native Linux games are ELF binaries compiled for Linux (x86_64 or i386). They run directly on the host kernel with no translation layer. There is **zero compatibility overhead** — a native Linux game is functionally identical to running on any other Linux system.

### Common Sources

| Source | Example | Notes |
|---|---|---|
| **Steam** (native) | Counter-Strike 2, Dota 2 | Preferred over Proton when available |
| **itch.io** | Indie games | Download and run directly |
| **GOG** | Linux builds | DRM-free, just extract and run |
| **Humble Bundle** | Linux builds | Usually a `.sh` installer |
| **Flatpak** | Many games on Flathub | Self-contained, dependency-isolated |
| **Snap** | Some games | Less common for gaming |
| **Compiled from source** | Open-source games | Build with distro toolchain |

### Setup on OpenGame OS

Native games generally work out of the box. The `runtime-check.sh` tool handles cases where a game is missing system libraries:

```sh
# Check if a game has all its libraries
/opt/ogos/compatibility/native/runtime-check.sh /path/to/game.x86_64

# Check all binaries in a game directory, auto-install missing libs
/opt/ogos/compatibility/native/runtime-check.sh --all --fix /opt/games/mygame/

# Verbose check: show every library (present and missing)
/opt/ogos/compatibility/native/runtime-check.sh --verbose /path/to/game
```

### Performance Optimisations for Native Games

```sh
# Run with GameMode (boosts CPU governor, disables power saving)
gamemoderun /opt/games/mygame/game.x86_64

# Run with MangoHud overlay
mangohud /opt/games/mygame/game.x86_64

# Both together
gamemoderun mangohud /opt/games/mygame/game.x86_64
```

### Steam Linux Runtime

Steam wraps all Linux games (and Proton games) in the **Steam Linux Runtime** — a container with a known set of libraries based on Ubuntu 12.04 ("Scout") or Debian 11 ("Sniper"). This means:
- Games don't rely on the host's library versions
- A game built in 2012 still works on a modern host
- Host library updates don't break games

When `--steam` is passed to `runtime-check.sh`, it additionally checks for the Steam Linux Runtime containers.

---

## Windows Games via Steam / Proton

### How It Works

Steam **Proton** is Valve's customised Wine distribution for running Windows games through Steam. When you enable "Steam Play" for a game (or it's enabled by default), Steam:

1. Downloads the Proton version configured for that game
2. Creates a Wine prefix in `~/.local/share/Steam/steamapps/compatdata/<AppID>/`
3. Wraps the game's launch command with Proton's Wine binary and all DXVK/VKD3D-Proton/esync/fsync environment variables
4. The game runs inside the Steam Linux Runtime container for isolation

```
Steam Game Launch
      │
      ▼
Steam Linux Runtime container (bwrap sandbox)
      │
      ├── Proton (Wine + DXVK + VKD3D-Proton + patches)
      │       │
      │       ▼
      │   Windows game .exe
      │       │  DirectX calls
      │       ▼
      │   DXVK / VKD3D-Proton → Vulkan
      │       │
      │       ▼
      │   Host GPU driver (Mesa / NVIDIA)
      │
      └── Steam Linux Runtime libraries (isolated from host)
```

### Proton vs. Proton-GE

| | Valve Proton | Proton-GE (GloriousEggroll) |
|---|---|---|
| Source | Valve (closed + open) | Community fork, open-source |
| Update cadence | ~2–4 weeks | 1–2 weeks (faster) |
| Media codecs (Bink video) | Limited | Full GStreamer codecs |
| Upstream Wine patches | Stable set | Bleeding edge (more fixes) |
| DXVK | Valve's build | GE custom build + async patches |
| Game-specific fixes | Protondb-reported | Faster fixes via community |
| Recommended for | Most games | Games with video issues, newer titles |

**OpenGame OS uses Proton-GE by default for maximum compatibility.** The `ogos-proton-setup.sh` script manages downloading, installing, and updating Proton-GE.

### Setup

```sh
# Install the latest Proton-GE build
/opt/ogos/compatibility/proton/ogos-proton-setup.sh install

# List what's installed
/opt/ogos/compatibility/proton/ogos-proton-setup.sh list-installed

# Auto-update to latest
/opt/ogos/compatibility/proton/ogos-proton-setup.sh update

# Install a specific version (e.g., for a game requiring older Proton)
/opt/ogos/compatibility/proton/ogos-proton-setup.sh install GE-Proton9-15
```

After installation:
1. Open Steam → Settings → Steam Play → **Enable Steam Play for all other titles**
2. Select `GE-ProtonX-Y` from the dropdown
3. Restart Steam

### Anti-Cheat Compatibility

| Anti-Cheat System | Proton Status |
|---|---|
| Easy Anti-Cheat (EAC) | **Supported** if the game uses the EAC runtime with Linux support enabled by the developer (e.g., Apex Legends, Fortnite was supported) |
| BattlEye | **Supported** on a per-game basis (developer must enable Linux support) |
| Valve Anti-Cheat (VAC) | Fully supported |
| FACEIT AC | Not compatible (kernel driver required) |
| Riot Vanguard | Not compatible (kernel driver required) |
| nProtect GameGuard | Not compatible |

Check [ProtonDB](https://www.protondb.com/) for per-game anti-cheat status.

---

## Windows Games (Non-Steam) via Wine

### How It Works

For Windows games purchased outside Steam (GOG, Epic Games, itch.io, retail disc, etc.), OpenGame OS provides `ogos-wine.sh` — a setup script that creates an optimised Wine prefix with DXVK and VKD3D-Proton installed.

```
ogos-wine.sh
      │
      ├── Creates Wine prefix (~/.wine-ogos)
      │       ├── Installs DXVK DLLs (d3d9, d3d10core, d3d11, dxgi)
      │       ├── Installs VKD3D-Proton DLLs (d3d12, d3d12core)
      │       └── Sets Windows version to Windows 10
      │
      ├── Configures environment
      │       ├── WINEFSYNC=1 (or WINEESYNC=1 fallback)
      │       ├── DXVK_ASYNC=1
      │       └── RADV_PERFTEST=aco,ngg,sam (AMD) / __GL_THREADED=1 (NVIDIA)
      │
      └── Launches game with optional MangoHud + GameMode
```

### DirectX Translation Chain

| Game uses | Translated to | Translation layer |
|---|---|---|
| DirectX 9 | Vulkan | DXVK (`d3d9.dll`) |
| DirectX 10 | Vulkan | DXVK (`d3d10core.dll`) |
| DirectX 11 | Vulkan | DXVK (`d3d11.dll`) |
| DirectX 12 | Vulkan | VKD3D-Proton (`d3d12.dll`) |
| OpenGL | OpenGL (native passthrough) | `winevulkan` or WineD3D |
| Vulkan | Vulkan (native passthrough) | `winevulkan.dll` |

### Setup

```sh
# One-time setup: create prefix with DXVK + VKD3D-Proton
/opt/ogos/compatibility/wine/ogos-wine.sh

# Launch a game
/opt/ogos/compatibility/wine/ogos-wine.sh --game "/opt/games/mygame/game.exe"

# Game-specific prefix (recommended for isolation)
/opt/ogos/compatibility/wine/ogos-wine.sh \
    --prefix ~/games/witcher3-prefix \
    --game "/opt/games/witcher3/witcher3.exe"

# DX11-only game (skip VKD3D-Proton for a cleaner prefix)
/opt/ogos/compatibility/wine/ogos-wine.sh \
    --no-vkd3d \
    --game "/opt/games/dx11game/game.exe"

# Check what Wine/DXVK/fsync capabilities are available
/opt/ogos/compatibility/wine/ogos-wine.sh --info
```

### Known Limitations

| Issue | Cause | Workaround |
|---|---|---|
| Kernel-level anti-cheat | Requires Windows kernel driver | No workaround |
| SecuROM / StarForce DRM | Old DRM systems, kernel driver | Use DRM-free version |
| Games requiring .NET Framework | Missing by default | `winetricks dotnet48` |
| 16-bit games | Not supported in 64-bit prefix | Use `WINEARCH=win32` prefix |
| Windows Store / Xbox Game Pass | UWP container | No support |

---

## Android Games via Waydroid

### How It Works

Waydroid runs a full **AOSP (Android 11)** system image inside an LXC container on the Linux host kernel. Unlike emulators, there is no CPU emulation — Android processes run natively on the host CPU. Only the namespace, filesystem, and binder IPC are virtualised.

```
Host Linux kernel
    │
    ├── Host processes (compositor, Steam, etc.)
    │
    └── LXC Container
            │
            ├── Android init → Zygote → System Server
            ├── SurfaceFlinger → Waydroid render bridge
            │       │
            │       └── EGL/ANGLE → Host DRM/GPU driver → Screen
            │
            ├── Android apps / games (APKs)
            │       │
            │       ├── x86_64 APK: runs natively (zero overhead)
            │       └── ARM APK: runs via libndk translation (5–20% overhead)
            │
            └── /dev/binder (host kernel module, shared with container)
```

### Key Technologies

| Technology | Role |
|---|---|
| **LXC** | OS-level container that isolates Android's filesystem, PIDs, and network |
| **binder_linux** | Kernel module providing Android's IPC mechanism (`/dev/binder`) |
| **EGL/ANGLE** | Translates Android's OpenGL ES calls to the host's OpenGL/Vulkan driver |
| **libndk** | Translates ARM binary instructions to x86_64 at runtime |
| **waydroid0 bridge** | Linux network bridge providing Android a NAT'd internet connection |

### Setup

```sh
# Basic setup (vanilla AOSP, no Google Play)
/opt/ogos/compatibility/android/waydroid-setup.sh

# With Google Play (requires Google account setup after boot)
/opt/ogos/compatibility/android/waydroid-setup.sh --gapps

# With ARM translation (for ARM-only games)
/opt/ogos/compatibility/android/waydroid-setup.sh --arm-translation

# Check status
/opt/ogos/compatibility/android/waydroid-setup.sh --status
```

### Installing Games

```sh
# Install via APK file (sideloading)
waydroid app install /path/to/game.apk

# Install via ADB
adb connect 192.168.250.1:5555
adb install /path/to/game.apk

# Launch a game
waydroid app launch com.example.game

# Full Android UI
waydroid show-full-ui
```

---

## Emulated Games via RetroArch

### How It Works

RetroArch is a **frontend for the libretro API**. Each supported gaming system has a corresponding "core" — a shared library (`.so`) that implements the system's emulation. RetroArch handles display, audio, input, shaders, save states, and network play uniformly across all cores.

```
RetroArch (frontend)
    │
    ├── Loads libretro core (.so)
    │       │
    │       └── Core emulates: NES, SNES, PS1, PS2, N64, GBA, etc.
    │
    ├── Video → Vulkan driver → GPU → Screen
    │       └── Optional: CRT shader / upscaling shader / HDR
    │
    ├── Audio → PipeWire → speakers
    │       └── Dynamic rate control, sinc resampler
    │
    ├── Input → gamepad autoconfig → mapped to emulated controller
    │
    └── Save states, rewind buffer, netplay
```

### Supported Systems (Summary)

| Era | Systems |
|---|---|
| 8-bit | NES, Master System, Game Boy, Atari 2600/7800, Commodore 64, ZX Spectrum |
| 16-bit | SNES, Mega Drive, TurboGrafx-16, Neo Geo, Game Boy Color, Atari ST |
| 32-bit | PlayStation 1, Sega Saturn, Sega 32X, Nintendo 64, Game Boy Advance |
| 128-bit | PlayStation 2, GameCube/Wii, Dreamcast, PSP |
| Modern (standalone) | PlayStation 3 (RPCS3), Wii U (Cemu), Nintendo Switch (Yuzu/Ryujinx) |
| Arcade | MAME (all eras), CPS-1/2/3, Neo Geo MVS/AES, FinalBurn Neo |
| Handhelds | All of the above + DS, 3DS, PSP, Vita (standalone) |

### Setup

```sh
# Launch RetroArch with OpenGame OS config
retroarch --config /opt/ogos/compatibility/emulation/retroarch-config.cfg

# Launch a specific game directly
retroarch \
    --libretro /opt/ogos/emulation/cores/snes9x_libretro.so \
    "/opt/ogos/games/SNES/Super Mario World.sfc"
```

### Key Features in OpenGame OS Config

| Feature | Setting | Benefit |
|---|---|---|
| Vulkan driver | `video_driver = "vulkan"` | Lowest overhead, Slang shader support |
| PipeWire audio | `audio_driver = "pipewire"` | Low latency, modern Linux audio |
| Run-ahead | `run_ahead_frames = "1"` | Reduces input latency by 1 frame |
| Rewind | `rewind_buffer_size = "128"` | 128 MB of rewind history |
| Auto-save | `savestate_auto_save = "true"` | Never lose progress |
| Frame delay | `video_frame_delay = "2"` | Smooth frame pacing |

---

## Technology Stack Overview

```
OpenGame OS — Compatibility Layers

┌─────────────────────────────────────────────────────────────────────┐
│                          User Interface                             │
│              (OpenGame OS Game Library / Launcher)                  │
└─────┬──────────┬──────────┬──────────┬──────────┬──────────────────┘
      │          │          │          │          │
      ▼          ▼          ▼          ▼          ▼
┌─────────┐ ┌────────┐ ┌────────┐ ┌────────┐ ┌────────────┐
│ Native  │ │ Steam  │ │  Wine  │ │Waydroid│ │  RetroArch │
│ Linux   │ │ Proton │ │ (non-  │ │(Android│ │ (libretro) │
│ Games   │ │  -GE   │ │ Steam) │ │  LXC)  │ │            │
└────┬────┘ └────┬───┘ └────┬───┘ └────┬───┘ └──────┬─────┘
     │           │          │          │             │
     │      ┌────┴────┐  ┌──┴──────┐   │        ┌───┴────┐
     │      │  DXVK   │  │  DXVK   │   │        │libretro│
     │      │VKD3D-P  │  │VKD3D-P  │   │        │ cores  │
     │      │esync/   │  │esync/   │   │        └───┬────┘
     │      │fsync    │  │fsync    │   │            │
     └──────┴────┬────┴──┴────┬────┘   │            │
                 │             │        │            │
                 ▼             ▼        ▼            ▼
          ┌──────────────────────────────────────────────┐
          │              Vulkan / OpenGL                 │
          │    (Mesa RADV/ANV/Iris, NVIDIA, AMDVLK)      │
          └──────────────────────────────────────────────┘
                              │
                              ▼
          ┌──────────────────────────────────────────────┐
          │              Linux Kernel                    │
          │  DRM/KMS · binder_linux · cgroups · futex   │
          └──────────────────────────────────────────────┘
                              │
                              ▼
          ┌──────────────────────────────────────────────┐
          │              GPU Hardware                    │
          └──────────────────────────────────────────────┘
```

---

## Choosing the Right Approach

### Decision Tree

```
START: I want to play <game>
          │
          ├─ Does a native Linux version exist? (check Steam, GOG, itch.io)
          │       YES → Use native. Check with runtime-check.sh if it fails.
          │
          ├─ Is the game on Steam?
          │       YES → Enable Proton-GE via ogos-proton-setup.sh
          │             Check ProtonDB for compatibility rating.
          │
          ├─ Is the game a Windows .exe (GOG, retail, etc.)?
          │       YES → Use ogos-wine.sh
          │             DX9/10/11 games: DXVK handles it
          │             DX12 games: VKD3D-Proton handles it
          │
          ├─ Is the game an Android APK?
          │       YES → Use Waydroid (waydroid-setup.sh)
          │             ARM-only APK? Add --arm-translation
          │
          └─ Is the game a console/retro game?
                  YES → Use RetroArch with the appropriate core
                        Check the emulation/README.md for core choices
```

### Performance Priority Order

For maximum performance from best to worst:
1. **Native Linux** — zero overhead
2. **Steam Proton-GE** — ~2–5% overhead from Wine + DXVK
3. **Wine + DXVK (non-Steam)** — ~3–8% overhead (slightly more setup)
4. **Waydroid + x86 APK** — near-zero overhead + CPU/GPU advantage over mobile
5. **Waydroid + ARM APK + libndk** — ~5–20% translation overhead
6. **RetroArch (8–16 bit cores)** — exceeds original hardware performance
7. **RetroArch (PS1/N64 era)** — runs at 100–400% original speed
8. **Standalone emulators (PS2/GC era)** — 90–120% of original game speed

---

## GPU Requirements by Layer

| Layer | Minimum GPU | Recommended GPU | Notes |
|---|---|---|---|
| Native Linux (OpenGL) | OpenGL 3.3 | OpenGL 4.5 | Most indie games |
| Native Linux (Vulkan) | Vulkan 1.0 | Vulkan 1.3 | AAA games |
| Steam Proton + DXVK | Vulkan 1.0 (DX11) | Vulkan 1.1+ | DXVK requires Vulkan |
| Steam Proton + VKD3D | Vulkan 1.1 | Vulkan 1.3, descriptor indexing | DX12 games |
| Wine + DXVK | Vulkan 1.0 | Vulkan 1.1+ | Same as Proton |
| Waydroid | OpenGL ES 3.0 | OpenGL ES 3.1 + Vulkan 1.0 | ANGLE translation |
| RetroArch (2D cores) | OpenGL 2.0 | Vulkan 1.0 | NES, SNES, GB, etc. |
| RetroArch (3D cores) | OpenGL 3.3 | Vulkan 1.1+ | PS1 HW, N64, PS2 |

---

## Layer Directory Structure

```
/opt/ogos/compatibility/
├── README.md                      ← You are here
│
├── wine/
│   ├── ogos-wine.sh               ← Wine prefix setup + game launcher
│   └── README.md                  ← Wine / DXVK / VKD3D-Proton docs
│
├── proton/
│   └── ogos-proton-setup.sh       ← Proton-GE download/install/manage
│
├── android/
│   ├── waydroid-setup.sh          ← Waydroid install + configuration
│   └── README.md                  ← Waydroid / LXC / binder docs
│
├── emulation/
│   ├── retroarch-config.cfg       ← RetroArch config (Vulkan/PipeWire)
│   └── README.md                  ← Emulation frontend + systems docs
│
└── native/
    └── runtime-check.sh           ← Dependency checker + auto-fix
```

### Quick Command Reference

```sh
# --- Native ---
runtime-check.sh --fix /path/to/game.x86_64

# --- Steam / Proton-GE ---
ogos-proton-setup.sh install
ogos-proton-setup.sh update

# --- Wine / Non-Steam ---
ogos-wine.sh --info
ogos-wine.sh --game /path/to/game.exe
ogos-wine.sh --prefix ~/games/mygame --reset

# --- Android / Waydroid ---
waydroid-setup.sh
waydroid-setup.sh --gapps --arm-translation
waydroid-setup.sh --status
waydroid app install game.apk
waydroid show-full-ui

# --- Emulation / RetroArch ---
retroarch --config /opt/ogos/compatibility/emulation/retroarch-config.cfg
retroarch -L /opt/ogos/emulation/cores/snes9x_libretro.so "game.sfc"
```
