# Emulation Support — OpenGame OS

> RetroArch is the unified emulation frontend for OpenGame OS, providing access to over 100 emulated gaming systems through a consistent interface, single configuration, and shared shader/save infrastructure.

---

## Table of Contents

1. [Overview](#overview)
2. [RetroArch Architecture](#retroarch-architecture)
3. [Supported Systems](#supported-systems)
4. [Core Recommendations](#core-recommendations)
5. [Performance Configuration](#performance-configuration)
6. [Shader Presets](#shader-presets)
7. [Run-Ahead Latency Reduction](#run-ahead-latency-reduction)
8. [Save States & Rewind](#save-states--rewind)
9. [Netplay](#netplay)
10. [Adding Games](#adding-games)
11. [BIOS Files](#bios-files)
12. [Per-Core Tuning Guide](#per-core-tuning-guide)
13. [Standalone Emulators](#standalone-emulators)

---

## Overview

OpenGame OS uses **RetroArch** as the primary emulation frontend. RetroArch is a frontend for the **libretro API** — a standard interface that allows a single application to run hundreds of emulator "cores" (plugins), each emulating a different gaming system.

**Why RetroArch instead of standalone emulators?**

| Feature | RetroArch | Standalone emulators |
|---|---|---|
| Unified controller mapping | Yes | Per-emulator |
| Unified save state system | Yes | Per-emulator |
| Shader pipeline (CRT/upscaling) | Yes, Vulkan/Slang | Varies |
| Run-ahead latency reduction | Yes (all cores) | Rare |
| Rewind functionality | Yes | Rare |
| Netplay | Yes (most cores) | Varies |
| Achievement support (RetroAchievements) | Yes | Rare |
| Single configuration file | Yes | Per-emulator |

OpenGame OS ships the `retroarch-config.cfg` pre-tuned for best performance with the Vulkan driver, PipeWire audio, and sensible defaults for run-ahead and rewind.

---

## RetroArch Architecture

### The libretro API

RetroArch is a **frontend** for the libretro API. Each emulator is a **core** — a shared library (`.so` on Linux) that implements the libretro interface:

```
RetroArch (frontend)
    │
    │  loads and calls:
    ▼
libretro core (.so)
    │  e.g. nestopia_libretro.so, pcsx2_libretro.so, mupen64plus_next_libretro.so
    │
    │  implements:
    ├──► retro_run()           — executes one frame of emulation
    ├──► retro_get_system_av_info() — reports resolution/framerate/audio rate
    ├──► retro_serialize()     — save state
    ├──► retro_unserialize()   — load state
    └──► retro_cheat_set()     — apply cheat codes
```

RetroArch handles **everything outside the emulation itself**: video output, audio output, input, shaders, save management, UI, netplay, and achievements. The core only needs to implement the emulation.

### Component Map

```
RetroArch
├── Video backend (Vulkan / OpenGL / glcore)
│   ├── Frame presentation
│   ├── Shader pipeline (slang / glsl / cg)
│   └── Recording / streaming
├── Audio backend (PipeWire / ALSA / PulseAudio)
│   ├── Resampler (sinc / nearest)
│   └── Dynamic rate control
├── Input subsystem
│   ├── Autoconfig profiles (per-controller)
│   ├── Overlay (on-screen gamepad)
│   └── Netplay input sync
├── Libretro core (the actual emulator)
├── Save state system
│   └── Rewind buffer
├── Achievement server (RetroAchievements)
└── Ozone/RGUI/GLUI menu
```

---

## Supported Systems

### Nintendo

| System | Recommended Core | Notes |
|---|---|---|
| NES / Famicom | `Nestopia UE` | Most accurate. Use `Mesen` for cycle-accurate |
| SNES / Super Famicom | `bsnes-mercury Accuracy` | Highest accuracy. `Snes9x` for speed |
| Nintendo 64 | `Mupen64Plus-Next` | Vulkan renderer (paraLLEl RDP) |
| GameBoy / GameBoy Color | `Gambatte` | Accurate. Color correction built-in |
| GameBoy Advance | `mGBA` | Best accuracy. Link cable emulation |
| Nintendo DS | `melonDS` | DSi compatible. OpenGL renderer |
| Nintendo 3DS | `Citra` | OpenGL. Requires decrypted ROMs |
| GameCube / Wii | Standalone Dolphin | RetroArch core available but limited |
| Wii U | Standalone Cemu | Not in RetroArch; very fast on Linux |
| Switch | Standalone Yuzu / Ryujinx | Not in RetroArch |
| Game & Watch | `GW` | Simple/accurate |
| Virtual Boy | `Beetle Virtual Boy` | Stereo 3D output |
| NES Disk System | `Nestopia UE` | Requires disk system BIOS |
| Super Game Boy | `bsnes-mercury` | Renders GB games inside SNES SGB border |

### Sony

| System | Recommended Core | Notes |
|---|---|---|
| PlayStation 1 | `Beetle PSX HW` | Vulkan/OpenGL enhanced renderer, PGXP |
| PlayStation 1 (accuracy) | `Beetle PSX` | Software renderer, highest accuracy |
| PlayStation 2 | `PCSX2` | Vulkan renderer, excellent compatibility |
| PlayStation Portable (PSP) | `PPSSPP` | Vulkan. Almost full compatibility |
| PlayStation Vita | Standalone Vita3K | Not in RetroArch |

### Sega

| System | Recommended Core | Notes |
|---|---|---|
| Master System / Game Gear | `Genesis Plus GX` | Accurate |
| Mega Drive / Genesis | `Genesis Plus GX` | Most compatible |
| Mega Drive (accuracy) | `BlastEm` | Cycle-accurate |
| 32X | `PicoDrive` | Only core with 32X support |
| Sega CD | `Genesis Plus GX` | Requires BIOS |
| Sega Saturn | `Beetle Saturn` | Requires Saturn BIOS files |
| Dreamcast | `Flycast` | Vulkan renderer. VMU emulation |
| Sega Game Gear | `Genesis Plus GX` | Full GG library support |

### Microsoft

| System | Recommended Core | Notes |
|---|---|---|
| Xbox | Standalone xemu | Not in RetroArch. Very fast |
| Xbox 360 | Standalone Xenia | Not in RetroArch (experimental) |

### Atari

| System | Recommended Core | Notes |
|---|---|---|
| Atari 2600 | `Stella 2014` | High accuracy |
| Atari 5200 | `Atari800` | Also covers 400/800/XL |
| Atari 7800 | `ProSystem` | |
| Atari Lynx | `Beetle Lynx` | |
| Atari Jaguar | `Virtual Jaguar` | |
| Atari ST | `Hatari` | Full Atari ST/STE/TT emulation |

### Arcade

| System | Recommended Core | Notes |
|---|---|---|
| MAME (all eras) | `MAME 2003-Plus` | Wide compatibility, lower requirements |
| MAME (modern) | `MAME (current)` | Most accurate, high requirements |
| CPS-1 / CPS-2 / CPS-3 | `MAME 2003-Plus` | Capcom arcade classics |
| Neo Geo / AES / MVS | `FinalBurn Neo` | Highly optimised |
| Naomi / Atomiswave | `Flycast` | Dreamcast arcade hardware |

### Home Computers

| System | Recommended Core | Notes |
|---|---|---|
| DOS | `DOSBox-Pure` | Auto-config, save states |
| Commodore 64 | `VICE x64sc` | Accurate C64 emulation |
| Commodore Amiga | `PUAE 2021` | Full AGA chipset |
| ZX Spectrum | `Fuse` | |
| MSX / MSX2 | `blueMSX` | |
| Amstrad CPC | `Caprice32` | |
| TRS-80 | `MAME` | |
| Apple II | `Mednafen Apple II` | |
| BBC Micro | `MAME` | |

### Handhelds & Portables

| System | Recommended Core | Notes |
|---|---|---|
| GameBoy / GBC | `Gambatte` | |
| GameBoy Advance | `mGBA` | |
| Sega Game Gear | `Genesis Plus GX` | |
| Atari Lynx | `Beetle Lynx` | |
| TurboGrafx-16 / PC Engine | `Beetle PCE Fast` | |
| Neo Geo Pocket / Color | `Beetle NeoPop` | |
| WonderSwan / Color | `Beetle WonderSwan` | |

---

## Core Recommendations

### Best Accuracy vs. Performance Trade-offs

For **low-end hardware** (integrated GPU, older CPU), prefer speed-focused cores:

| System | Speed-first | Accuracy-first |
|---|---|---|
| SNES | `Snes9x` | `bsnes-mercury Accuracy` |
| PS1 | `PCSX ReARMed` | `Beetle PSX` |
| N64 | `Mupen64Plus-Next` (low settings) | `Mupen64Plus-Next` (paraLLEl RDP) |
| GBA | `mGBA` | `mGBA` (no compromise needed) |

For **high-end hardware** (discrete GPU, modern CPU), use:

| System | Recommended | Enhancement |
|---|---|---|
| PS1 | `Beetle PSX HW` | PGXP geometry correction, 8× internal resolution |
| PS2 | `PCSX2` | 4K internal resolution, widescreen hacks |
| N64 | `Mupen64Plus-Next` | paraLLEl RDP Vulkan, 4K |
| GBA | `mGBA` | 4× integer scale + GBA colour correction shader |
| Dreamcast | `Flycast` | Vulkan, widescreen, high resolution |

---

## Performance Configuration

The OpenGame OS RetroArch config is pre-optimised with:

### Vulkan Video Driver
- Lowest CPU overhead for frame submission
- Supports Slang shaders (CRT, upscaling, HDR)
- Hardware overlay for OSD

### PipeWire Audio
- 16ms latency (configurable down to 8ms)
- Dynamic rate control (prevents audio crackle with vsync)
- Sinc resampler at highest quality

### Frame Pacing
```cfg
video_frame_delay = "2"          # 2ms frame delay for smoother pacing
video_frame_delay_auto = "true"  # Automatically adjust based on performance
video_max_swapchain_images = "3" # Triple-buffering for smooth pacing
```

### Thread Settings
```cfg
video_threaded = "true"          # Presentation on dedicated thread
```

---

## Shader Presets

RetroArch on OpenGame OS uses **Slang shaders** (Vulkan-native, highest quality). The shader library is installed to `/opt/ogos/emulation/shaders/`.

### Recommended Presets by System

| System | Shader | Effect |
|---|---|---|
| NES | `CRT/crt-royale.slangp` | Accurate phosphor CRT simulation |
| SNES | `CRT/crt-royale.slangp` | TV scanline look |
| Mega Drive | `CRT/crt-lottes.slangp` | Lighter CRT, fast |
| PS1 | `CRT/crt-lottes.slangp` | PS1 era CRT TV look |
| GBA | `Handheld/lcd3x.slangp` | GBA LCD grid effect |
| GBC | `Handheld/gambatte-lcd.slangp` | Original GBC screen |
| N64 | `Upscaling/xBR-mlv4-multipass.slangp` | Edge-smoothing upscaler |
| PS2 | `Upscaling/FSR.slangp` | AMD FidelityFX Super Resolution |
| Arcade | `CRT/crt-royale-ntsc-svideo.slangp` | S-Video CRT look |
| Modern (4K) | `Sharpen/cas.slangp` | Contrast-Adaptive Sharpening |

### Per-Core Shader Assignment

To save a shader preset for a specific core:
1. Open RetroArch → Quick Menu → Shaders → Load Shader Preset
2. Select your preset
3. Quick Menu → Shaders → Save → Save Core Preset

The preset is saved to `~/.config/retroarch/config/<CoreName>/<CoreName>.slangp` and auto-loaded for that core.

---

## Run-Ahead Latency Reduction

**Run-ahead** is RetroArch's signature feature for competitive/precision gaming. It eliminates input latency by speculatively running the emulator ahead by N frames and presenting a "past" frame, so your input is reflected immediately.

### How It Works

Without run-ahead:
```
Frame 60: You press Jump button
Frame 61: Core processes input (1 frame of latency)
Frame 62: Jump animation begins (2 frames of latency from button press)
Frame 63: You see the jump (3 frames of latency total)
```

With run-ahead (2 frames):
```
Frame 60: You press Jump button
          RetroArch speculatively runs ahead 2 frames with your input
          Then presents what frame 60 would look like if input was 2 frames earlier
Result:   You see the jump on the same frame you pressed the button
```

### Recommended Run-Ahead Settings

| System | Run-ahead frames | Notes |
|---|---|---|
| NES | 2–4 | Very fast core, high headroom |
| SNES | 2–3 | Good headroom |
| Mega Drive | 2–4 | Fast core |
| GameBoy / GBA | 2–4 | Very fast |
| PS1 | 1–2 | Heavier core, 1 is safe |
| PSP | 0 | Core too heavy |
| PS2 | 0 | Core too heavy — would require 2× render budget |
| N64 | 0 | Non-deterministic state issues |

> **Rule of thumb**: Run-ahead of N frames requires the core to run at N+1× real-time speed. If your CPU can run the game at 3× speed, you can safely use 2 frames of run-ahead.

---

## Save States & Rewind

### Save States

Save states capture the **complete emulator state** (CPU registers, memory, GPU state, audio buffers) at any instant. RetroArch supports:

- **Manual save/load** (hotkey)
- **Auto-save on exit** (`savestate_auto_save = "true"`)
- **Auto-load on startup** (`savestate_auto_load = "true"`)
- **50 save slots per game** (`savestate_max_keep = "50"`)
- **Compressed states** (`.state.zst`)

States are stored in `~/.local/share/ogos/emulation/states/<core>/<game>/`.

### Rewind

The **rewind** feature maintains a rolling buffer of save states and allows you to rewind gameplay in real-time (like rewinding a video). This is invaluable for difficult sections in platformers, puzzle games, and fighting games.

Configuration in `retroarch-config.cfg`:
```cfg
rewind_enable = "true"
rewind_buffer_size = "128"   # 128 MB of rewind history
rewind_granularity = "2"     # Save state every 2 frames
```

With 128 MB and `granularity = 2` on a SNES game (each state ~500KB), you get roughly **128 seconds of rewind history**.

> **Note**: Rewind is not compatible with all cores. N64, PS2, and some arcade cores do not support deterministic state serialisation required for rewind.

---

## Netplay

RetroArch includes built-in **Netplay** — synchronised multiplayer over the internet or LAN. Both players run the emulator locally; only input data is transmitted (not video/audio streams), so any connection speed is sufficient.

### Starting Netplay

**Host a game:**
```
Quick Menu → Netplay → Host Netplay Game
Lobby appears on RetroArch public netplay list
Share the room ID with your friend
```

**Join a game:**
```
Main Menu → Netplay → Refresh Netplay Host List
Find the room and connect
Both players must have the same ROM (verified by CRC32)
```

### Delay Frames

Netplay uses **delay-based synchronisation**: each player runs N frames ahead and synchronises inputs. The delay should be set to approximately half your ping in frames:

| Ping (ms) | Recommended delay_frames |
|---|---|
| < 50ms | 1–2 |
| 50–100ms | 2–3 |
| 100–200ms | 4–6 |
| > 200ms | Rollback netplay preferred |

### Rollback Netplay

RetroArch supports **rollback netplay** for compatible cores (it was added in RetroArch 1.9.x). Rollback speculatively predicts inputs, renders immediately, then "corrects" if the prediction was wrong. This allows smooth play even with high ping (100–200ms).

Enable in Quick Menu → Netplay → Allow Spectators → Rollback.

---

## Adding Games

### Scanning a ROM Directory

RetroArch will automatically match ROMs against its database and create playlists with box art:

1. **Main Menu → Import Content → Scan Directory**
2. Navigate to your ROM folder (e.g., `/opt/ogos/games/SNES/`)
3. RetroArch scans, matches CRCs against the database, and creates a playlist
4. The playlist appears in the main menu with thumbnails (after thumbnail download)

### Downloading Thumbnails

**Main Menu → Online Updater → Thumbnails Updater** downloads box art, title screens, and snapshots for each playlist. Thumbnails are stored in `/opt/ogos/emulation/thumbnails/`.

### Manual ROM Launch

Without scanning:
- **Main Menu → Load Content** → navigate to ROM file
- Or: `retroarch -L /opt/ogos/emulation/cores/snes9x_libretro.so "game.sfc"`

### Command-Line Launch

```sh
# Launch a specific game with a specific core
retroarch \
    --libretro /opt/ogos/emulation/cores/nestopia_libretro.so \
    --config /opt/ogos/compatibility/emulation/retroarch-config.cfg \
    "/opt/ogos/games/NES/Mega Man 2 (USA).nes"

# Launch a PS1 game (CUE/BIN format)
retroarch \
    --libretro /opt/ogos/emulation/cores/mednafen_psx_hw_libretro.so \
    "Metal Gear Solid.cue"
```

---

## BIOS Files

Some systems require official firmware/BIOS dumps to operate. Place them in `/opt/ogos/emulation/system/`.

| System | File(s) | MD5 Hash |
|---|---|---|
| PlayStation 1 | `scph5500.bin` (JP), `scph5501.bin` (US), `scph5502.bin` (EU) | [see libretro docs] |
| PlayStation 2 | `SCPH-70012.bin` | Varies by region |
| Sega Saturn | `sega_101.bin` (JP), `mpr-17933.bin` (US/EU) | [see libretro docs] |
| Sega CD | `bios_CD_E.bin`, `bios_CD_J.bin`, `bios_CD_U.bin` | |
| Neo Geo | `neogeo.zip` (inside MAME ROM set) | |
| Atari Lynx | `lynxboot.img` | |
| PC Engine CD | `syscard3.pce` | |
| Nintendo DS | `bios7.bin`, `bios9.bin`, `firmware.bin` | |
| Game Boy Advance | `gba_bios.bin` (optional; most cores have HLE) | |
| Dreamcast | `dc_boot.bin`, `dc_flash.bin` | |

> **Legal note**: BIOS files are copyrighted by their manufacturers. You must obtain them from hardware you legally own.

---

## Per-Core Tuning Guide

### NES — Nestopia UE
```cfg
# Per-core config: ~/.config/retroarch/config/Nestopia/Nestopia.cfg
video_shader_enable = "true"
video_shader = "/opt/ogos/emulation/shaders/CRT/crt-royale.slangp"
aspect_ratio_index = "8"    # 8 = 4:3
video_smooth = "false"
run_ahead_frames = "2"
```

### SNES — bsnes-mercury
```cfg
# Per-core config: ~/.config/retroarch/config/bsnes-mercury Accuracy/
video_shader_enable = "true"
video_shader = "/opt/ogos/emulation/shaders/CRT/crt-royale.slangp"
aspect_ratio_index = "8"    # 4:3
run_ahead_frames = "2"
```

### PlayStation 1 — Beetle PSX HW
```cfg
# Per-core config: ~/.config/retroarch/config/Beetle PSX HW/
video_shader_enable = "true"
video_shader = "/opt/ogos/emulation/shaders/CRT/crt-lottes.slangp"
# Core options (in retroarch-core-options.cfg):
# beetle_psx_hw_renderer = "vulkan"
# beetle_psx_hw_internal_resolution = "8x"    # 8× upscale
# beetle_psx_hw_pgxp_mode = "memory only"     # Geometry correction
# beetle_psx_hw_widescreen_hack = "disabled"
```

### N64 — Mupen64Plus-Next
```cfg
# Per-core config: ~/.config/retroarch/config/Mupen64Plus-Next/
# Core options:
# mupen64plus-next-rdp-plugin = "parallel"     # paraLLEl RDP (Vulkan)
# mupen64plus-next-rsp-plugin = "parallel"     # paraLLEl RSP
# mupen64plus-next-upscaling = "2x"            # 2× internal resolution
# mupen64plus-next-angrylion-multisampling = "4"
```

### GameBoy Advance — mGBA
```cfg
# Per-core config: ~/.config/retroarch/config/mGBA/
video_shader_enable = "true"
video_shader = "/opt/ogos/emulation/shaders/Handheld/lcd3x.slangp"
video_scale_integer = "true"    # Integer scale for sharp pixels
aspect_ratio_index = "8"
run_ahead_frames = "3"
# Core options:
# mgba_color_correction = "GBA"
# mgba_frameskip = "disabled"
```

---

## Standalone Emulators

Some systems have standalone emulators that outperform RetroArch cores for that specific platform. OpenGame OS includes launchers for:

| Emulator | System | Why standalone |
|---|---|---|
| **Dolphin** | GameCube / Wii | Vulkan backend, faster than libretro core |
| **PCSX2** (standalone) | PlayStation 2 | More options, wider game support |
| **RPCS3** | PlayStation 3 | No RetroArch core; Vulkan renderer |
| **Cemu** | Wii U | Vulkan, Shader cache, fastest Wii U emulator |
| **Yuzu / Ryujinx** | Nintendo Switch | No RetroArch core |
| **Xemu** | Original Xbox | No RetroArch core |
| **PPSSPP** (standalone) | PSP | More rendering options than libretro core |
| **Vita3K** | PlayStation Vita | No RetroArch core (experimental) |

All standalone emulators on OpenGame OS are launched through the unified game library launcher, which applies the correct environment variables (GameMode, MangoHud, GPU selection) automatically.
