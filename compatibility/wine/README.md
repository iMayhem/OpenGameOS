# Wine Compatibility Layer — OpenGame OS

> Run Windows games natively on Linux with near-native performance using Wine, DXVK, VKD3D-Proton, and kernel-level synchronisation primitives.

---

## Table of Contents

1. [Overview](#overview)
2. [How Wine Works](#how-wine-works)
3. [DXVK — DirectX 9/10/11 to Vulkan](#dxvk)
4. [VKD3D-Proton — DirectX 12 to Vulkan](#vkd3d-proton)
5. [esync — Eventfd Synchronisation](#esync)
6. [fsync — Futex Synchronisation](#fsync)
7. [Wine Prefixes](#wine-prefixes)
8. [Using ogos-wine.sh](#using-ogos-winesh)
9. [Performance Tuning](#performance-tuning)
10. [Compatibility Notes](#compatibility-notes)
11. [Troubleshooting](#troubleshooting)

---

## Overview

OpenGame OS ships a pre-configured Wine stack that combines several complementary technologies to run Windows games on Linux with minimal overhead:

| Layer | Technology | Purpose |
|---|---|---|
| Win32 API | Wine | Translates Windows system calls to Linux |
| DirectX 9/10/11 | DXVK | Translates Direct3D to Vulkan |
| DirectX 12 | VKD3D-Proton | Translates Direct3D 12 to Vulkan |
| Synchronisation | esync / fsync | Replaces slow wineserver IPC |
| CPU governor | GameMode | Boosts performance profile during gameplay |
| Overlay | MangoHud | Real-time FPS / GPU / CPU metrics |

---

## How Wine Works

Wine (**W**ine **I**s **N**ot an **E**mulator) is a compatibility layer that implements the Windows API on top of Linux (and other POSIX-compliant systems). Unlike a virtual machine, Wine does **not** emulate CPU instructions — Windows binaries run directly on your hardware at native speed.

### The Translation Pipeline

```
Windows game (.exe)
        │
        ▼
   Wine (Win32 API layer)
   ┌────────────────────────────────────────────┐
   │  kernel32.dll  user32.dll  advapi32.dll … │  ← Windows DLLs re-implemented in Wine
   │  ntdll.dll     msvcrt.dll  shell32.dll  … │
   └────────────────────────────────────────────┘
        │
        ▼
   Linux kernel syscalls
   (fork, mmap, futex, epoll, socket, …)
        │
        ▼
   Your hardware
```

### What Wine Implements

- **Win32 API** — file I/O, registry, process/thread management, memory management
- **COM/DCOM** — Component Object Model infrastructure
- **DirectInput / XInput** — gamepad and keyboard/mouse input
- **DirectSound / XAudio2** — audio playback (routed to ALSA/PipeWire)
- **Winsock** — networking (translated to POSIX sockets)
- **MSVC runtime** — `msvcrt.dll`, `ucrtbase.dll`, etc.

### What Wine Does NOT Do

- Emulate a different CPU architecture (x86 games on ARM require additional layers like FEX or box64)
- Guarantee compatibility with every Windows application — anti-cheat systems (EAC, BattlEye) that run kernel-level Windows drivers will not function under Wine

---

## DXVK

**DXVK** (DirectX to Vulkan) is a Vulkan-based translation layer for Direct3D 9, 10, and 11. It replaces Wine's built-in `d3d9.dll`, `d3d10core.dll`, `d3d11.dll`, and `dxgi.dll` with highly optimised Vulkan implementations.

### Why DXVK Exists

Wine's original Direct3D implementation translates D3D calls to OpenGL via WineD3D. OpenGL is a legacy API with significant CPU overhead (synchronous driver model, global state machine) and poor multi-threading characteristics. Vulkan is a modern, low-overhead API designed for exactly the kind of parallel, high-throughput workload that games demand.

### The Translation Path

```
Game code                  Without DXVK               With DXVK
─────────────              ────────────────────        ─────────────────────
Direct3D 11 calls    →     WineD3D (OpenGL backend) →  DXVK (Vulkan backend)
                           OpenGL driver            →  Vulkan driver
                           GPU hardware             →  GPU hardware
```

Benchmark results from the community consistently show **20–60% higher frame rates** with DXVK vs. WineD3D, particularly for GPU-bound workloads in modern games.

### DXVK DLL Coverage

| DLL | API Covered |
|---|---|
| `d3d9.dll` | Direct3D 9.0 / 9.0c (shader model 1–3) |
| `d3d10core.dll` | Direct3D 10 / 10.1 |
| `d3d11.dll` | Direct3D 11 / 11.1 / 11.3 (shader model 5) |
| `dxgi.dll` | DXGI swap chain, adapters, display management |

### DXVK State Cache

The first time a game renders a new shader pipeline, DXVK must compile it on-the-fly, which can cause a momentary **stutter**. DXVK writes all compiled pipelines to a `.dxvk-cache` file alongside the game executable. On subsequent runs, pipelines are loaded from cache, eliminating first-run stutter entirely.

OpenGame OS stores state caches in `$XDG_CACHE_HOME/ogos/dxvk-state/` so they persist across prefix rebuilds.

### DXVK Async Pipeline Compilation

With `dxvk.enableAsync = True`, shader compilation is dispatched to background threads and a placeholder draw call is used in the meantime. This eliminates stutter at the cost of occasional flickering during first-time compilation. For most games this is the best trade-off; disable it only if it causes graphical corruption.

### Relevant Environment Variables

| Variable | Effect |
|---|---|
| `DXVK_HUD=fps` | Show FPS counter |
| `DXVK_HUD=full` | Show FPS, GPU, RAM, API version, draw calls |
| `DXVK_ASYNC=1` | Enable async pipeline compilation |
| `DXVK_STATE_CACHE=1` | Enable on-disk pipeline state cache |
| `DXVK_STATE_CACHE_PATH=/path` | Directory for state cache files |
| `DXVK_LOG_LEVEL=warn` | Log verbosity: `none`, `error`, `warn`, `info`, `debug` |
| `DXVK_LOG_PATH=/path` | Directory for DXVK log files |

---

## VKD3D-Proton

**VKD3D-Proton** is a fork of the original `vkd3d` (Wine's Direct3D 12 implementation) maintained by Valve's Proton team. It is a ground-up rewrite focused entirely on game performance rather than specification correctness.

### Why VKD3D-Proton Over Stock VKD3D

The upstream `vkd3d` prioritises API correctness and runs as part of the Wine project. VKD3D-Proton makes aggressive performance-oriented decisions:

- **Descriptor indexing** — uses Vulkan's `VK_EXT_descriptor_indexing` to implement D3D12 bindless resource heaps with near-zero CPU overhead
- **Tier 2 sparse resources** — enables tiled resource streaming (required by many modern games)
- **DXR / raytracing** — implements DirectX Raytracing via `VK_KHR_ray_tracing_pipeline` and `VK_KHR_ray_query`
- **Mesh shaders** — translates D3D12 Amplification + Mesh shaders to `VK_EXT_mesh_shader`
- **Work graphs** — experimental support for D3D12 Work Graphs (shader-initiated GPU work)
- **Pipeline library serialisation** — Vulkan pipeline libraries enable near-instant pipeline compilation on repeat runs

### The Translation Path

```
Game code (D3D12)
     │
     ▼
 VKD3D-Proton d3d12.dll
     │
     ▼  maps to:
 Vulkan 1.3 + extensions
 (VK_KHR_ray_tracing_pipeline, VK_EXT_descriptor_indexing,
  VK_KHR_pipeline_library, VK_EXT_mesh_shader, …)
     │
     ▼
 GPU hardware (RDNA2+, Turing+, Intel Arc)
```

### GPU Requirements for VKD3D-Proton

| Feature | Minimum GPU |
|---|---|
| Basic D3D12 | Any Vulkan 1.1 GPU |
| DXR raytracing | AMD RDNA2 (RX 6000+), NVIDIA RTX (2000+), Intel Arc |
| Mesh shaders | AMD RDNA2+, NVIDIA Turing+, Intel Arc |
| Variable rate shading | Turing+, RDNA2+, Gen12 Intel |

### Relevant Environment Variables

| Variable | Effect |
|---|---|
| `VKD3D_CONFIG=dxr` | Enable DirectX Raytracing |
| `VKD3D_CONFIG=dxr11` | Enable DXR 1.1 (inline raytracing) |
| `VKD3D_CONFIG=nodxr` | Force-disable DXR even if GPU supports it |
| `VKD3D_CONFIG=force_static_cbv` | Workaround for CBV bugs in some games |
| `VKD3D_SHADER_CACHE_PATH=/path` | Directory for compiled pipeline cache |
| `VKD3D_VULKAN_DEVICE=1` | Use the second Vulkan device (e.g., discrete GPU) |
| `VKD3D_DEBUG=err` | Log level: `none`, `err`, `warn`, `info`, `trace` |

---

## esync

**esync** (eventfd-based synchronisation) is a Wine patchset (now mainlined in Wine Staging and Proton) that dramatically reduces CPU overhead from Windows synchronisation primitives.

### The Problem It Solves

Windows games make heavy use of synchronisation objects — **mutexes**, **semaphores**, and **events** — to coordinate threads and communicate with the GPU driver. In standard Wine, every `WaitForSingleObject()` / `ReleaseMutex()` / `SetEvent()` call crosses the process boundary to the `wineserver` process via Unix domain sockets. This round-trip costs ~10–50 µs per call.

A single frame in a modern game may involve **thousands** of such calls. At 60 FPS you have ~16ms per frame; synchronisation IPC alone can consume several milliseconds of that budget.

### How esync Works

esync replaces `wineserver`-mediated synchronisation with Linux `eventfd` file descriptors. Each Windows sync object maps directly to an `eventfd`. Signalling and waiting happens via `eventfd_write()`/`read()` — pure kernel operations with no process boundary crossing, costing ~1 µs.

```
Without esync:                      With esync:
  WaitForSingleObject()               WaitForSingleObject()
       │                                    │
       ▼                                    ▼
  Unix socket send  ──────┐           epoll_wait(eventfd) 
       │                  │               │
  wineserver process       │          kernel eventfd   ← no IPC
       │                  │               │
  Unix socket recv  ◄─────┘               ▼
       │                              thread wakes
       ▼
  thread wakes
```

### File Descriptor Limit

esync creates one eventfd per Windows sync object. Games can create tens of thousands of sync objects. The default Linux FD limit is 1024 (or 4096 on some distros) — **far too low**. esync requires the limit to be raised to at least **524,288**.

Set this in `/etc/security/limits.conf`:

```
*    hard    nofile    524288
*    soft    nofile    524288
```

Or for the current session only:
```sh
ulimit -n 524288
```

`ogos-wine.sh` checks this automatically and warns if the limit is insufficient.

Enable with: `WINEESYNC=1`

---

## fsync

**fsync** (futex-based synchronisation) is the evolution of esync, introduced in Wine 7.1+. Where esync uses one `eventfd` per object (a file descriptor), fsync uses **shared memory + futexes**, avoiding even the kernel `eventfd` syscall overhead.

### The Advantage Over esync

Linux **futexes** (`futex(2)`) are the lowest-level synchronisation primitive available in user space. A fast-path futex operation (when the lock is uncontended) **never enters the kernel at all** — it's a single atomic instruction on a shared memory location. Only when contention occurs does the kernel get involved to put the waiter to sleep.

```
fsync fast path (uncontended):
  WaitForSingleObject()
       │
       ▼
  atomic CAS on shared memory  ← no syscall, no kernel
       │
       ▼
  returns immediately (< 10 ns)
```

### Kernel Requirement

fsync requires the `futex_waitv` syscall (number 449), introduced in **Linux 5.16** (January 2022). On older kernels, `ogos-wine.sh` automatically falls back to esync.

Check your kernel version:
```sh
uname -r
```

Enable with: `WINEFSYNC=1` (and `WINEESYNC=0` — they are mutually exclusive; fsync takes priority)

### esync vs. fsync Summary

| | esync | fsync |
|---|---|---|
| Mechanism | `eventfd` per object | Shared memory + `futex_waitv` |
| Fast path | ~1 µs (kernel eventfd) | < 10 ns (atomic CAS, no syscall) |
| Kernel requirement | None | Linux ≥ 5.16 |
| FD limit required | Yes (524288) | No |
| CPU reduction | ~30–50% vs. wineserver | ~10–20% better than esync |
| Wine version | Wine Staging 4.x+ | Wine 7.1+ |

---

## Wine Prefixes

A **Wine prefix** is a self-contained directory that acts as a fake Windows installation. It contains a virtual `C:\` drive, a Windows registry, and DLLs. Each game can have its own isolated prefix to prevent conflicts.

Default OpenGame OS prefix path: `~/.wine-ogos`  
Per-game prefix example: `~/games/mygame/.wine-prefix`

### Prefix Contents

```
~/.wine-ogos/
├── drive_c/                  ← virtual C: drive
│   ├── Program Files/
│   ├── Program Files (x86)/
│   ├── users/
│   │   └── <username>/
│   │       ├── Desktop/
│   │       ├── Documents/
│   │       └── AppData/
│   └── windows/
│       ├── system32/         ← 64-bit Windows DLLs (and DXVK x64)
│       └── syswow64/         ← 32-bit Windows DLLs (and DXVK x32)
├── system.reg                ← HKEY_LOCAL_MACHINE
├── user.reg                  ← HKEY_CURRENT_USER
└── userdef.reg               ← HKEY_USERS\.Default
```

### Creating a Per-Game Prefix

```sh
# Create a fresh prefix for a specific game
ogos-wine.sh --prefix ~/games/game-prefix --reset

# Launch the game using that prefix
ogos-wine.sh --prefix ~/games/game-prefix --game "/path/to/game.exe"
```

---

## Using ogos-wine.sh

`ogos-wine.sh` is the all-in-one Wine setup and launch script for OpenGame OS. It handles:

1. Checking system dependencies and capabilities
2. Creating/updating the Wine prefix
3. Installing or upgrading DXVK and VKD3D-Proton
4. Configuring all performance-related environment variables
5. Optionally launching the game with GameMode + MangoHud wrappers

### Quick Start

```sh
# Make the script executable
chmod +x /opt/ogos/compatibility/wine/ogos-wine.sh

# Show system capability report
ogos-wine.sh --info

# Set up the default prefix (no game launched)
ogos-wine.sh

# Launch a game
ogos-wine.sh --game "/path/to/game.exe"

# Launch with a per-game prefix, no VKD3D (DX11 game)
ogos-wine.sh --prefix ~/games/witcher3 --no-vkd3d --game "witcher3.exe"

# Force-reset a corrupt prefix and rebuild it
ogos-wine.sh --prefix ~/games/mygame --reset
```

### Environment Variable Overrides

Any of the configured environment variables can be overridden before calling the script:

```sh
# Override DXVK/VKD3D versions before running:
OGOS_DXVK_VERSION=2.4 OGOS_VKD3D_VERSION=2.13 ogos-wine.sh

# Show DXVK FPS/GPU HUD:
DXVK_HUD=fps,gpu ogos-wine.sh --game "game.exe"

# Use second Vulkan device (e.g., discrete GPU on Optimus/PRIME):
VKD3D_VULKAN_DEVICE=1 DRI_PRIME=1 ogos-wine.sh --game "game.exe"

# Disable debug noise completely:
WINEDEBUG=-all ogos-wine.sh --game "game.exe"
```

---

## Performance Tuning

### CPU Affinity and Priority

For games that run poorly due to system load, pin the Wine process to physical cores and raise its priority:

```sh
# Run on cores 0–5 (physical cores on a 6c/12t CPU) at high nice level
taskset -c 0-5 nice -n -10 ogos-wine.sh --game "game.exe"
```

### Huge Pages (for memory-heavy games)

```sh
# Enable transparent huge pages (reduces TLB pressure)
echo madvise | sudo tee /sys/kernel/mm/transparent_hugepage/enabled

# Or with explicit huge pages:
echo 512 | sudo tee /proc/sys/vm/nr_hugepages
```

### Shader Pre-compilation

After running a game for the first time (to populate DXVK's state cache), subsequent runs will compile from cache at startup. The cache file is stored next to the game executable as `<game>.dxvk-cache`.

### GPU-Specific Tuning

**AMD (RADV/Mesa):**
```sh
export RADV_PERFTEST=aco,ngg,sam    # ACO compiler, NGG, Smart Access Memory
export AMD_VULKAN_ICD=RADV           # Force open-source RADV over AMDVLK
```

**NVIDIA (proprietary):**
```sh
export __GL_THREADED_OPTIMIZATIONS=1
export __GL_SHADER_DISK_CACHE=1
export PROTON_ENABLE_NVAPI=1         # Enable NVIDIA NVAPI (DLSS support)
```

**Intel (ANV):**
```sh
export ANV_ENABLE_PIPELINE_CACHE=1
```

---

## Compatibility Notes

| Situation | Recommendation |
|---|---|
| Game uses DirectX 9 | DXVK `d3d9.dll` — excellent compatibility |
| Game uses DirectX 10/11 | DXVK `d3d11.dll` — excellent compatibility |
| Game uses DirectX 12 | VKD3D-Proton `d3d12.dll` — good, improving |
| Game uses OpenGL | WineD3D or native GL — usually works |
| Game uses Vulkan | Native Vulkan passthrough via `winevulkan.dll` |
| Game has EAC anti-cheat | Not compatible (kernel driver required) |
| Game has BattlEye | Not compatible without native Linux support |
| Game has Denuvo DRM | Usually works; may require specific Wine version |
| 32-bit game on 64-bit prefix | Set `WINEARCH=win32` or use `wine` vs `wine64` |
| Game requires .NET | Install via `winetricks dotnet48` |
| Game requires DirectX redistributable | `winetricks d3dx9 d3dx11` |

---

## Troubleshooting

### Game crashes immediately
```sh
# Enable verbose logging
WINEDEBUG=+d3d,+dxgi,+vkd3d wine game.exe 2>&1 | tee /tmp/wine-crash.log
```

### Black screen but audio plays
This usually means DXVK is not installed or its DLLs are not being picked up:
```sh
# Verify DXVK overrides are registered
WINEPREFIX=~/.wine-ogos wine reg query "HKCU\Software\Wine\DllOverrides"

# Reinstall DXVK
ogos-wine.sh --reset
```

### esync errors: "too many open files"
```sh
ulimit -n 524288
# Make permanent: add to /etc/security/limits.conf
```

### fsync not working
```sh
uname -r   # Must be ≥ 5.16
# If older kernel: use esync instead (WINEESYNC=1, WINEFSYNC=0)
```

### Game runs slowly despite DXVK
```sh
# Check if DXVK is active (should print DXVK version on stderr at startup)
DXVK_LOG_LEVEL=info wine game.exe 2>&1 | grep "DXVK"

# Check for CPU bottleneck: wineserver might still be saturated
# Install GameMode and run through gamemoderun
```

### Checking Wine log for specific errors
```sh
WINEDEBUG=fixme-all,err+all wine game.exe 2>&1 | grep -i "err:"
```
