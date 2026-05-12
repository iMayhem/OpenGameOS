# OpenGame OS — System Architecture

This document describes the full architecture of OpenGame OS: its layered design,
the components at each layer, the design decisions made, and the rationale behind
every major technology choice.

---

## Table of Contents

1. [System Layer Diagram](#system-layer-diagram)
2. [Layer 0: Hardware Abstraction](#layer-0-hardware-abstraction)
3. [Layer 1: Kernel & Firmware](#layer-1-kernel--firmware)
4. [Layer 2: System Services (userspace base)](#layer-2-system-services)
5. [Layer 3: Graphics Stack](#layer-3-graphics-stack)
6. [Layer 4: Audio Stack](#layer-4-audio-stack)
7. [Layer 5: Display Server (Wayland)](#layer-5-display-server)
8. [Layer 6: Gaming Middleware](#layer-6-gaming-middleware)
9. [Layer 7: Session & Launcher](#layer-7-session--launcher)
10. [Build System](#build-system)
11. [Installer Architecture](#installer-architecture)
12. [Design Decisions](#design-decisions)

---

## System Layer Diagram

```
┌─────────────────────────────────────────────────────────────────────────┐
│                          LAYER 7: SESSION                               │
│                                                                         │
│   ┌──────────────┐  ┌──────────────┐  ┌────────────┐  ┌─────────────┐ │
│   │    Steam     │  │    Lutris    │  │   Heroic   │  │  greetd /   │ │
│   │  Big Picture │  │   Launcher  │  │  Launcher  │  │  tuigreet   │ │
│   └──────────────┘  └──────────────┘  └────────────┘  └─────────────┘ │
├─────────────────────────────────────────────────────────────────────────┤
│                      LAYER 6: GAMING MIDDLEWARE                         │
│                                                                         │
│   ┌────────────┐  ┌────────────┐  ┌──────────┐  ┌───────────────────┐ │
│   │    Wine    │  │    DXVK    │  │  VKD3D   │  │     GameMode      │ │
│   │  (WoW64)  │  │  (D3D→VK) │  │ (D3D12)  │  │  (sched + perf)   │ │
│   └────────────┘  └────────────┘  └──────────┘  └───────────────────┘ │
│   ┌────────────┐  ┌────────────┐  ┌────────────────────────────────┐  │
│   │  MangoHud  │  │  FAudio    │  │   Proton (via Steam runtime)   │  │
│   │  (overlay) │  │ (XAudio2)  │  │   (bundled, auto-downloaded)   │  │
│   └────────────┘  └────────────┘  └────────────────────────────────┘  │
├─────────────────────────────────────────────────────────────────────────┤
│                     LAYER 5: DISPLAY SERVER                             │
│                                                                         │
│   ┌──────────────────────────┐  ┌────────────────────────────────────┐ │
│   │      gamescope           │  │           XWayland                 │ │
│   │ (Wayland compositor,     │  │ (X11 compatibility server running  │ │
│   │  VRR, FSR, HDR, nested) │  │  under Wayland for legacy apps)   │ │
│   └──────────────────────────┘  └────────────────────────────────────┘ │
│   ┌──────────────────────────────────────────────────────────────────┐ │
│   │          Wayland Protocol (wayland-server / libwayland)          │ │
│   └──────────────────────────────────────────────────────────────────┘ │
├─────────────────────────────────────────────────────────────────────────┤
│                        LAYER 4: AUDIO                                   │
│                                                                         │
│   ┌──────────┐  ┌────────────────┐  ┌──────────────┐  ┌────────────┐  │
│   │PipeWire  │  │  WirePlumber   │  │ pipewire-    │  │pipewire-   │  │
│   │  core    │  │(session mgr)   │  │ pulse (compat│  │ jack       │  │
│   └──────────┘  └────────────────┘  └──────────────┘  └────────────┘  │
│                           ↕ ALSA (kernel API)                           │
├─────────────────────────────────────────────────────────────────────────┤
│                       LAYER 3: GRAPHICS STACK                           │
│                                                                         │
│  ┌──────────────────────────────────────────────────────────────────┐  │
│  │                          Mesa 23.x                               │  │
│  │  ┌────────────┐  ┌────────────┐  ┌─────────────┐  ┌──────────┐ │  │
│  │  │ RadeonSI   │  │    RADV    │  │  Intel ANV  │  │   llvm   │ │  │
│  │  │(OpenGL,AMD)│  │(Vulkan,AMD)│  │ (Vulkan,Intel)│  │ (shader) │ │  │
│  │  └────────────┘  └────────────┘  └─────────────┘  └──────────┘ │  │
│  └──────────────────────────────────────────────────────────────────┘  │
│  ┌──────────────────────────────────────────────────────────────────┐  │
│  │                   libdrm / DRM subsystem                         │  │
│  │          (amdgpu, i915, nouveau, vc4, panfrost, mali)            │  │
│  └──────────────────────────────────────────────────────────────────┘  │
│  ┌────────────────┐  ┌─────────────────────────────────────────────┐  │
│  │  VA-API (video │  │  Vulkan ICD loader (libvulkan1)              │  │
│  │   acceleration)│  │  ← RADV, ANV, nvidia, lvp ICDs              │  │
│  └────────────────┘  └─────────────────────────────────────────────┘  │
├─────────────────────────────────────────────────────────────────────────┤
│                    LAYER 2: SYSTEM SERVICES                             │
│                                                                         │
│  ┌──────────┐ ┌────────────┐ ┌────────┐ ┌──────────┐ ┌────────────┐  │
│  │ systemd  │ │  NetworkMgr │ │  dbus  │ │  udev    │ │  AppArmor  │  │
│  │  (init)  │ │  + wpa_supp │ │ (IPC)  │ │ (hotplug)│ │  (MAC)     │  │
│  └──────────┘ └────────────┘ └────────┘ └──────────┘ └────────────┘  │
│  ┌──────────┐ ┌────────────┐ ┌────────────────────────────────────┐   │
│  │  BlueZ   │ │  udisks2   │ │  PipeWire session (user service)   │   │
│  │(Bluetooth)│ │  (disks)   │ └────────────────────────────────────┘   │
│  └──────────┘ └────────────┘                                           │
├─────────────────────────────────────────────────────────────────────────┤
│                    LAYER 1: KERNEL & FIRMWARE                           │
│                                                                         │
│  ┌──────────────────────────────────────────────────────────────────┐  │
│  │              Linux Kernel (6.x, Debian packaging)                │  │
│  │  ┌─────────────┐ ┌──────────┐ ┌──────────┐ ┌────────────────┐  │  │
│  │  │ DRM / KMS   │ │  ALSA    │ │  net     │ │  input subsys  │  │  │
│  │  │ (GPU, modesetting)│ │ (sound)  │ │ (e1000,ax88)│ │  (evdev, uinput)│  │  │
│  │  └─────────────┘ └──────────┘ └──────────┘ └────────────────┘  │  │
│  └──────────────────────────────────────────────────────────────────┘  │
│  ┌──────────┐  ┌──────────┐  ┌──────────────────────────────────────┐ │
│  │ GRUB 2   │  │ U-Boot   │  │  Firmware (AMDGPU, iwlwifi, rtl8xxx) │ │
│  │ (x86_64) │  │  (ARM)   │  │  Intel/AMD CPU microcode             │ │
│  └──────────┘  └──────────┘  └──────────────────────────────────────┘ │
├─────────────────────────────────────────────────────────────────────────┤
│                    LAYER 0: HARDWARE                                    │
│                                                                         │
│  ┌────────┐ ┌──────────┐ ┌──────────┐ ┌──────────┐ ┌──────────────┐  │
│  │  CPU   │ │   GPU    │ │  RAM     │ │  NVMe/   │ │  Input       │  │
│  │x86/ARM │ │AMD/NV/In │ │ DDR4/5   │ │  SATA    │ │  (USB HID,  │  │
│  └────────┘ └──────────┘ └──────────┘ └──────────┘ │  BT, GPIO)  │  │
│                                                       └──────────────┘  │
└─────────────────────────────────────────────────────────────────────────┘
```

---

## Layer 0: Hardware Abstraction

OpenGame OS targets:

- **x86_64** — the primary gaming architecture. Any modern x86_64 CPU with SSE4.2+ is supported. SSE4.2 is required by some game engines (Unity, Unreal Engine 5).
- **aarch64** — Raspberry Pi 4, Pinebook Pro, ODROID-N2+. Limited game selection but growing rapidly.

### Why not i686 (32-bit x86)?
32-bit x86 CPUs lack PAE RAM extension needed for modern games, and Debian is dropping i386 as a primary architecture. We keep i386 as a foreign architecture (for Wine compatibility with 32-bit Windows games) but do not produce 32-bit builds.

---

## Layer 1: Kernel & Firmware

### Kernel
We use the **stock Debian `linux-image-amd64`** package (currently 6.1.x LTS on bookworm). This gives us:
- Automatic security updates via Debian Security
- Well-tested DKMS module support
- Full hardware support (amdgpu, i915, nouveau, vc4, bcm2835)

For ARM, we use `linux-image-arm64` from Debian (Raspberry Pi, Pinebook) or board-specific kernels where mainline support is insufficient.

We **do not** patch the kernel ourselves. Patches introduce maintenance burden and delay security fixes. If a feature is needed, we prefer kernel command-line parameters and sysctl tuning.

**Key kernel parameters we set** (`/etc/default/grub`):
```
quiet splash          -- suppress boot messages for clean boot experience
apparmor=1            -- enable AppArmor MAC (see security section)
security=apparmor     -- make AppArmor the active LSM
loglevel=3            -- reduce kernel console verbosity
```

### Bootloader

| Platform | Bootloader | Why |
|----------|-----------|-----|
| x86_64 UEFI | GRUB 2 (x86_64-efi) | Standard, wide firmware compat |
| x86_64 BIOS | GRUB 2 (i386-pc) | Works on all legacy hardware |
| RPi 3/4 | RPi GPU firmware + kernel | RPi has its own boot chain; U-Boot optional |
| Rockchip | U-Boot (SPL + mainline) | Rockchip requires SPL at sector 64 |
| Amlogic | U-Boot (mainline) | Amlogic requires specific boot partition |

### Firmware
Closed-source firmware blobs are included (from `firmware-linux-nonfree`) because without them, many Wi-Fi cards (Intel iwlwifi, Realtek rtl8188), GPUs (AMDGPU GFX initialization), and Bluetooth adapters simply do not work.

We document exactly which firmware is non-free in the release notes so users know what they're running.

---

## Layer 2: System Services

### Init: systemd
We use **systemd** as the init system and service manager. Reasons:
- Best socket activation support → services start on demand, saving boot time
- `systemd-logind` handles seat management, power keys, lid switches
- `systemd-networkd` is sufficient for wired networking without a heavy stack
- Standard in Debian bookworm — no custom init to maintain
- `systemd-timesyncd` for accurate clock without full NTP daemon

Target boot time goal: **< 8 seconds** from GRUB to gamescope session on SSD.

### Networking: NetworkManager
- Handles Wi-Fi, Ethernet, VPN
- Has a CLI (`nmcli`) for scripting and a minimal system tray (`nm-applet`)
- `systemd-networkd` handles simple wired setups in the absence of NetworkManager

### IPC: D-Bus
Used by NetworkManager, BlueZ, PipeWire, and the session manager. D-Bus is unavoidable in a systemd-based system.

### Device Management: udev
Handles hotplug events for USB devices, controllers, storage. We ship custom udev rules for:
- Game controllers (Xbox, PlayStation, Nintendo, 8BitDo)
- GPU power management triggers
- USB storage automount via udisks2

### Security: AppArmor
We enable AppArmor in enforcing mode with profiles for:
- NetworkManager (network access scoping)
- PipeWire (audio, cannot access arbitrary files)
- Browsers (if installed)

We do **not** confine games themselves — too many paths, too much churn.

---

## Layer 3: Graphics Stack

### Mesa
The heart of our open-source GPU support. Mesa provides:

| Driver | GPU | API |
|--------|-----|-----|
| RadeonSI | AMD GCN/RDNA (OpenGL) | OpenGL 4.6 |
| RADV | AMD GCN/RDNA (Vulkan) | Vulkan 1.3 |
| ANV | Intel Gen8+ (Vulkan) | Vulkan 1.3 |
| i965/iris | Intel (OpenGL) | OpenGL 4.6 |
| Nouveau | NVIDIA (OpenGL, Vulkan) | Limited Vulkan |
| vc4/v3d | Raspberry Pi (VideoCore) | OpenGL ES 3.1 |
| Panfrost | ARM Mali (Midgard/Bifrost) | OpenGL ES 3.1+ |

### NVIDIA Proprietary Driver
NVIDIA's open-source kernel modules (`nvidia-open`) are available but the Vulkan/OpenGL userspace (`nvidia-vulkan-icd`) remains proprietary. We provide the proprietary driver as an optional apt package because it is the only way to achieve full performance on NVIDIA hardware.

The driver is not baked into the ISO rootfs to avoid licensing complexity in distributed binaries.

### libdrm and DRM/KMS
The kernel DRM (Direct Rendering Manager) subsystem handles:
- Mode setting (display resolution, refresh rate)
- Buffer allocation (GBM)
- Synchronization primitives (fences, syncobj)

`libdrm2` provides the userspace binding that Mesa, gamescope, and Wayland compositors use.

---

## Layer 4: Audio Stack

### Why PipeWire (not PulseAudio or JACK)?

| Feature | PulseAudio | JACK | PipeWire |
|---------|-----------|------|---------|
| Low latency | No | Yes | Yes |
| Bluetooth A2DP | Yes | No | Yes |
| PulseAudio apps | Yes | No | Yes (compat) |
| JACK apps | No | Yes | Yes (compat) |
| Video (webcam/screen share) | No | No | Yes |
| Systemd integration | Fair | Poor | Excellent |

PipeWire gives us one audio server that handles everything: Steam's audio, Wine's audio, Bluetooth headsets, and anything that uses ALSA/PA/JACK. This simplifies configuration enormously.

### WirePlumber
WirePlumber is the session and policy manager for PipeWire. It decides routing rules (which app gets which sink), handles Bluetooth codecs (SBC, AAC, aptX, LDAC via libspa-0.2-bluetooth), and applies game-specific routing policies.

---

## Layer 5: Display Server

### Why Wayland over X11?

1. **Security**: Wayland isolates clients from each other. One app cannot read another app's keystrokes or pixels. This is critical for anti-cheat compatibility and security.
2. **VRR/FreeSync**: Native variable refresh rate support in the protocol.
3. **HDR**: The `color-management-v1` Wayland protocol enables HDR, currently in gamescope.
4. **Gaming performance**: No compositing overhead when running full-screen games.
5. **The future**: X11 is in maintenance mode. NVIDIA supports GBM/Wayland as of 535+.

### gamescope
gamescope is Valve's micro-compositor designed specifically for gaming:
- Accepts a game as a subprocess, composites it at native resolution
- Can upscale using **FSR** (AMD FidelityFX Super Resolution) or bilinear
- Supports **VRR** (variable refresh rate / FreeSync / G-Sync)
- Supports **HDR** output on compatible monitors
- Can run nested inside another Wayland compositor for desktop usage
- Used in SteamOS 3.x on the Steam Deck

We run gamescope as the top-level compositor, with the Steam Big Picture session as its child. This means Steam and games run in an environment optimized for gaming rather than a general-purpose desktop compositor.

### XWayland
XWayland provides an X11 server running as a Wayland client. Wine, older SDL2 apps, and anything that calls `XOpenDisplay` will use XWayland transparently.

---

## Layer 6: Gaming Middleware

### Wine + DXVK + VKD3D
The Windows game compatibility stack:

```
Windows Game
      │
      ▼ Win32 API
   Wine (WoW64)
      │
      ├── D3D9 / D3D10 / D3D11  ──► DXVK  ──► Vulkan API
      │
      ├── D3D12                  ──► VKD3D-Proton ──► Vulkan API
      │
      ├── XAudio2                ──► FAudio ──► SDL_mixer / PipeWire
      │
      └── WinSock / DirectInput / XInput ──► kernel sockets / evdev
```

**Why DXVK over Wine's built-in D3D translators?**
DXVK is purpose-built for performance. It compiles DXBC/DXIL shaders to SPIR-V ahead of time (pipeline state caching), achieving near-native performance on AMD and Intel GPUs.

### GameMode
When a game starts, it sends a D-Bus signal to the `gamemoded` daemon, which:
1. Sets the CPU governor to `performance` (or `schedutil` with boost enabled)
2. Sets the GPU's power profile to high performance
3. Adjusts the process scheduler (`SCHED_BATCH` for background, normal for game)
4. Optionally sets `LD_PRELOAD` for additional optimizations

### MangoHud
A Vulkan and OpenGL overlay injected via `LD_PRELOAD` that displays:
- FPS, frame time graph
- GPU usage, GPU temperature, VRAM usage
- CPU usage per core, CPU temperature
- RAM usage

Configured via `~/.config/MangoHud/MangoHud.conf`.

---

## Layer 7: Session & Launcher

### greetd + tuigreet
We use `greetd` as the login manager because:
- It is a small, secure PAM-based greeter daemon
- Does not depend on X11 or a full desktop stack
- `tuigreet` provides a clean terminal UI with time display
- Easily scriptable for kiosk/single-user setups

### Steam Big Picture
Steam runs in Big Picture mode as the default game launcher because:
- Best controller navigation experience
- Automatic Proton layer for Windows games
- Native Linux titles run with minimal overhead
- Offline mode works for LAN/travel gaming

### Lutris
Lutris handles non-Steam games: GOG, itch.io, RetroArch, emulators. Its Python-based install scripts ("runners") automate Wine prefix configuration for specific games.

---

## Build System

```
OpenGame OS/
├── Makefile              ← Top-level: make iso, make arm-image, make rootfs
├── build/
│   ├── build-iso.sh      ← Full x86_64 ISO pipeline
│   ├── build-arm-image.sh ← ARM disk image pipeline
│   └── rootfs/
│       ├── build-rootfs.sh ← Debootstrap + package install + user setup
│       └── packages.txt    ← Canonical package list
└── installer/
    ├── install.sh         ← Interactive guided installer
    └── partitions/
        ├── gpt-layout.sh  ← GPT partitioning (UEFI, sgdisk)
        └── mbr-layout.sh  ← MBR partitioning (BIOS/ARM, sfdisk)
```

### Build Pipeline (ISO)

```
build-iso.sh
    │
    ├─ 1. debootstrap (Debian bookworm, amd64, minbase)
    │
    ├─ 2. chroot: install packages from packages.txt
    │
    ├─ 3. chroot: configure system (users, services, fstab, locale)
    │
    ├─ 4. chroot: enable systemd services
    │
    ├─ 5. strip rootfs (remove docs, locales, apt cache)
    │
    ├─ 6. mksquashfs (XZ compression) → live/filesystem.squashfs
    │
    ├─ 7. copy kernel + initramfs → boot/
    │
    ├─ 8. grub-mkstandalone → EFI/BOOT/BOOTX64.EFI
    │
    ├─ 9. build EFI FAT image (efiboot.img)
    │
    ├─ 10. grub-mkstandalone (i386-pc) → BIOS boot image
    │
    └─ 11. xorriso → hybrid ISO (BIOS + UEFI bootable)
```

---

## Installer Architecture

The installer (`install.sh`) is a pure Bash script with no external installer framework dependency. Design goals:
- Works in the minimal live environment (no Python, no GTK)
- Unattended mode for automated deployments
- Hard safety checks (boot medium detection, disk size validation)
- Full audit log to `/var/log/opengame-install.log`

```
install.sh
    │
    ├─ Detect UEFI vs BIOS
    ├─ Detect rootfs source (squashfs or tarball)
    │
    ├─ Interactive prompts:
    │   ├─ Disk selection (lsblk, safety check)
    │   ├─ Partition scheme (GPT/MBR)
    │   ├─ Swap size
    │   ├─ Username / password
    │   ├─ Hostname / timezone / locale
    │   └─ Optional: Steam, NVIDIA, Lutris
    │
    ├─ gpt-layout.sh or mbr-layout.sh
    │
    ├─ mkfs.vfat / mkfs.ext4 / mkswap
    │
    ├─ unsquashfs (or tar -xpf) → /mnt/opengame-install/
    │
    ├─ Write /etc/fstab with real UUIDs
    │
    ├─ chroot: hostname, timezone, locale, users
    │
    ├─ chroot: update-initramfs
    │
    ├─ grub-install → target disk
    │
    └─ grub-mkconfig → /boot/grub/grub.cfg
```

---

## Design Decisions

### Why Debian bookworm (not Arch, Fedora, or Alpine)?

| Criterion | Debian bookworm | Arch | Fedora | Alpine |
|-----------|----------------|------|--------|--------|
| Stability | Excellent | Fair (rolling) | Good | Good |
| Package breadth | Excellent | Excellent | Good | Limited |
| ARM support | Excellent | Good | Good | Good |
| Gaming packages | Good (non-free) | Excellent (AUR) | Good | Poor |
| Security updates | Excellent (LTS) | Rolling | 13-month cycle | Good |
| debootstrap tooling | Yes | pacstrap | No | apk |
| Multiarch (i386 for Wine) | Yes | Yes | No (dropped) | No |

Debian's strength is its exceptional ARM support, multiarch, and the fact that it underpins Ubuntu, which has the best Linux gaming ecosystem (PPA, apt repos, Steam support).

### Why squashfs for live and installer?
SquashFS with XZ compression gives ~40-50% smaller images than uncompressed, while being fast to read sequentially (which is all the live system does). `unsquashfs` is well-tested, available everywhere, and can be parallelized.

### Why GPT over MBR for x86_64?
- GPT supports disks > 2 TB
- GPT has a backup partition table at the end of disk
- Required for UEFI secure boot
- MBR is only used for legacy BIOS and ARM (where hardware mandates it)

### Why ext4 for root, not Btrfs or f2fs?
ext4 is the most battle-tested Linux filesystem. For a gaming OS:
- Copy-on-write (Btrfs) adds write overhead for game files (many small writes)
- f2fs is optimized for flash but has edge-case consistency issues
- ext4 with `noatime` performs excellently for game workloads
- ext4 can be grown online, shrunk offline — sufficient for our needs

Users who want Btrfs or f2fs can choose during installation (planned feature).

### Why not an immutable/read-only rootfs (like SteamOS 3.x)?
An immutable rootfs is on the roadmap, but requires a layer-based update system (OSTree or A/B partitions) that significantly increases complexity. For v0.1.0 we prioritize correctness and installability. Immutability will be implemented in v0.3.0.
