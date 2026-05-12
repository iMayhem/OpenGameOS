# Android Game Compatibility — OpenGame OS (Waydroid)

> Run Android games natively on OpenGame OS using Waydroid — a full Android container that runs AOSP inside an LXC container directly on the Linux host kernel, with GPU passthrough and near-native CPU performance.

---

## Table of Contents

1. [Overview](#overview)
2. [How Waydroid Works](#how-waydroid-works)
3. [The LXC Container Architecture](#the-lxc-container-architecture)
4. [Binder — Android's IPC Mechanism](#binder)
5. [GPU Passthrough](#gpu-passthrough)
6. [ARM Translation](#arm-translation)
7. [Performance Expectations](#performance-expectations)
8. [Display Integration](#display-integration)
9. [Installing Android Games](#installing-android-games)
10. [Networking & ADB](#networking--adb)
11. [Limitations](#limitations)
12. [Troubleshooting](#troubleshooting)

---

## Overview

OpenGame OS integrates **Waydroid** as its Android game compatibility layer. Waydroid provides a complete Android runtime — not an emulator — by running a full AOSP (Android Open Source Project) system image inside a Linux container directly on the host kernel.

| Property | Detail |
|---|---|
| Android version | AOSP 11 (Android 11) |
| CPU overhead | Near-zero (no instruction emulation) |
| GPU | Passthrough via EGL/ANGLE (Mesa/proprietary) |
| Display | Native Wayland window or full-screen |
| Architecture | x86_64 apps run natively; ARM apps require translation |
| Installation size | ~1.5 GB (system + vendor images) |

---

## How Waydroid Works

Waydroid is fundamentally different from emulators like Android-x86 in a virtual machine. The key insight is:

> **There is no hypervisor and no virtual CPU.** Android processes run directly on the host Linux kernel.

The host kernel and the Android runtime share the same kernel — they are the same Linux kernel. Waydroid mounts an Android system image and starts Android's `init` process within a container namespace, giving Android the illusion of owning the machine.

### Architecture Overview

```
┌─────────────────────────────────────────────────────────┐
│                     Host Userspace                      │
│  ┌────────────────────────────────────────────────────┐ │
│  │             Waydroid Session Manager               │ │
│  │  (Python process, manages container lifecycle)     │ │
│  └────────────────────────────────────────────────────┘ │
│                          │                              │
│              Wayland socket / XDG_RUNTIME_DIR           │
│                          │                              │
│  ┌───────────────────────▼──────────────────────────┐   │
│  │           LXC Container (Android)                │   │
│  │  ┌────────────────────────────────────────────┐  │   │
│  │  │  Android init → Zygote → System Server     │  │   │
│  │  │  SurfaceFlinger → Waydroid render bridge   │  │   │
│  │  │  Android apps (APKs / games)               │  │   │
│  │  └────────────────────────────────────────────┘  │   │
│  │             Android userspace                    │   │
│  └──────────────────────────────────────────────────┘   │
│                                                         │
│  ┌──────────────────────────────────────────────────┐   │
│  │            Shared Linux Kernel                   │   │
│  │  • Scheduler • Memory manager • Device drivers  │   │
│  │  • binder_linux module (Android IPC)             │   │
│  │  • DRM/KMS (GPU driver shared)                   │   │
│  └──────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────┘
```

### What Is Shared, What Is Isolated

| Resource | Shared with host | Isolated |
|---|---|---|
| Linux kernel | Yes | — |
| CPU scheduler | Yes (cgroups) | — |
| Memory | Yes (cgroups limit) | — |
| GPU / DRM | Yes (passthrough) | — |
| Network | Yes (NAT bridge) | Separate namespace |
| Filesystem | Partial (bind mounts) | Separate rootfs |
| PID namespace | — | Yes |
| Mount namespace | — | Yes |
| /dev | Partial (DRI, binder) | Mostly isolated |

---

## The LXC Container Architecture

Waydroid uses **LXC** (Linux Containers) to create the Android environment. LXC is a lightweight OS-level virtualisation technology that uses Linux kernel features to isolate a process tree:

### Namespaces

| Namespace | Purpose for Waydroid |
|---|---|
| **pid** | Android's `init` appears as PID 1 within the container |
| **mount** | Android sees its own rootfs (the AOSP system image) |
| **net** | Android gets its own network stack with a `waydroid0` bridge |
| **uts** | Android has its own hostname (`localhost`) |
| **ipc** | System V IPC isolation |

### Control Groups (cgroups v2)

Waydroid places the Android container in its own cgroup hierarchy. This:
- Limits CPU time so a runaway Android game can't starve host processes
- Limits memory allocation
- Provides fair scheduling between Android and host applications

### The Android System Image

Waydroid downloads two images:

| Image | Contents | Typical Size |
|---|---|---|
| `system.img` | Android system partition (AOSP framework, libraries, apps) | ~900 MB |
| `vendor.img` | Hardware abstraction layer, GPU driver glue, Vulkan ICDs | ~350 MB |

Both images are mounted read-only as `squashfs` filesystems into the container's mount namespace. A writable `userdata.img` (stored in `/var/lib/waydroid/data/`) holds user-installed apps, settings, and game saves.

---

## Binder

**Binder** is Android's primary IPC (Inter-Process Communication) mechanism. Almost all Android system calls between components (app → system server, app → surface flinger, etc.) go through Binder.

Binder is implemented as a **Linux kernel module**: `binder_linux`. This is the key reason why Waydroid is able to run Android without emulation — the same Binder module that runs on a real Android phone runs directly in the host Linux kernel.

### How Binder Works

```
Android App Process
    │
    │  ioctl(fd, BINDER_WRITE_READ, ...)
    ▼
/dev/binder  (character device, provided by binder_linux.ko)
    │
    │  kernel copies data, wakes up receiver thread
    ▼
Android System Server Process
    │
    └──► handles request, replies via same path
```

The binder driver:
1. Maintains a shared memory region between sender and receiver
2. Copies data **once** (zero-copy where possible via scatter-gather)
3. Uses the kernel's **futex** mechanism to wake waiting threads
4. Provides transaction identity (UID, PID) for security checks

### Binder Device Nodes

| Device | Purpose |
|---|---|
| `/dev/binder` | Regular app-to-system IPC |
| `/dev/hwbinder` | Hardware abstraction layer (HAL) IPC |
| `/dev/vndbinder` | Vendor service IPC |

All three are created by `binder_linux` with:
```sh
modprobe binder_linux devices="binder,hwbinder,vndbinder"
```

---

## GPU Passthrough

Waydroid achieves near-native GPU performance by sharing the host GPU directly with the Android container — no emulated GPU, no software renderer.

### The Passthrough Pipeline

```
Android Game (OpenGL ES / Vulkan)
          │
          ▼
  Android GLES/Vulkan driver (in vendor.img)
          │
          │  These are thin wrappers — they translate to host calls
          ▼
  Waydroid ANGLE / Mesa bridge
          │
          │  Talks to the host DRM subsystem
          ▼
  Host GPU driver (Mesa RADV/RADEON, amdgpu, nvidia, i915)
          │
          ▼
  Physical GPU hardware
```

### Technical Details

Waydroid passes `/dev/dri/renderD128` (and other DRI nodes) into the container via bind mount. The Android GPU driver stack then calls Mesa's **ANGLE** (Another GL Enhancement) translation layer, which translates OpenGL ES calls to the host's OpenGL or Vulkan driver.

For games using **Vulkan** directly, Waydroid can pass the Vulkan ICD directly through from the container to the host driver.

### GPU Support Matrix

| GPU | Driver | GPU passthrough | Notes |
|---|---|---|---|
| AMD Radeon (RDNA1/2/3) | Mesa RADV | Excellent | Recommended |
| AMD Radeon (GCN) | Mesa RADV | Good | GCN4+ recommended |
| Intel (Gen 9–12) | Mesa ANV | Good | Iris driver |
| NVIDIA (GTX/RTX) | Nouveau (Mesa) | Limited | Nouveau lacks full compute |
| NVIDIA (GTX/RTX) | Proprietary (535+) | Good | Use EGL streams path |
| ARM Mali | Panfrost | Experimental | Linux ARM devices |

---

## ARM Translation

The Android app ecosystem is dominated by **ARM** (armeabi-v7a, arm64-v8a) binaries. Most mobile games are compiled only for ARM. OpenGame OS runs on x86_64, creating an architecture mismatch.

### Solutions

#### 1. libndk (open-source, recommended)
`libndk_translation` is Google's NDK binary translator, open-sourced as part of the Android x86 project. It performs **static and dynamic recompilation** of ARM instructions to x86_64 at load time and runtime.

- Works for most games
- Performance overhead: ~5–20% depending on ARM usage patterns
- Installed via `waydroid-setup.sh --arm-translation`

#### 2. libhoudini (proprietary, Intel)
Intel's **Houdini** is a more accurate ARM→x86 translator originally developed for ChromeOS. It handles edge cases in ARM floating-point and NEON SIMD better than libndk but is not open-source.

- Not included by default (legal reasons)
- Can be installed separately via `waydroid_script`

#### 3. Native x86 APKs
Some games publish x86_64 APKs on app stores. These run with **zero overhead**. Always prefer these when available.

### Architecture Support Without Translation

| APK ABI | Without translation | With libndk |
|---|---|---|
| `x86_64` | Native — zero overhead | N/A |
| `x86` | Native (via 32-bit compat) | N/A |
| `arm64-v8a` | Does not run | Runs (5–20% overhead) |
| `armeabi-v7a` | Does not run | Runs (10–25% overhead) |

---

## Performance Expectations

Because there is **no CPU emulation**, Android games on Waydroid can achieve performance that is indistinguishable from running on a real Android device — sometimes even faster, because desktop CPUs are significantly more powerful than mobile SoCs.

### CPU Performance

| Scenario | Performance vs. real Android |
|---|---|
| Native x86_64 APK | Equal or faster (desktop CPU advantage) |
| ARM APK + libndk | 80–95% of native (translation overhead) |
| CPU-bound games | Often 2–5× faster than flagship mobile |

### GPU Performance

| Scenario | Performance vs. real Android |
|---|---|
| Desktop dGPU (RX 6600+, RTX 3060+) | 3–10× faster than mobile GPUs |
| Desktop iGPU (Ryzen 780M, Intel Xe) | Roughly equivalent to flagship mobile GPU |
| Software rendering (no GPU passthrough) | Unusable for 3D games |

### Memory

Waydroid's container shares the host's RAM. A typical gaming session uses:
- **Android overhead**: ~800 MB – 1.2 GB
- **Light mobile game**: 200–500 MB additional
- **Heavy 3D game**: 500 MB – 2 GB additional

Recommended minimum: **8 GB RAM** for gaming. 16 GB for heavy 3D titles.

### Battery / Power

On laptops, Waydroid uses the host's power management. Heavy Android games will consume similar power to their native Linux equivalent — generally more efficient than running the same game on a mobile device due to better thermal management in desktop chips.

---

## Display Integration

Waydroid supports two display modes:

### Full-Screen Mode (Android Launcher)
Shows a full Android tablet interface. Familiar to Android users.
```sh
waydroid show-full-ui
```

### Multi-Window Mode (recommended for gaming)
Each Android app appears as an independent window on the Wayland compositor. You can run games windowed or tile them like any other Linux application.
```sh
# Enable once (persists across reboots)
waydroid prop set persist.waydroid.multi_windows 1

# Then launch any app as a window:
waydroid app launch com.example.mygame
```

### Resolution and Scaling

In multi-window mode, the window can be freely resized. Waydroid passes the DPI to Android so the UI scales appropriately. For games locked at specific aspect ratios, you may need to set:
```sh
waydroid prop set persist.waydroid.width 1920
waydroid prop set persist.waydroid.height 1080
```

---

## Installing Android Games

### Method 1: Direct APK install (simplest)
```sh
# Download an APK (e.g., from APKPure, APKMirror)
waydroid app install game.apk

# Or via ADB:
adb connect 192.168.250.1:5555
adb install game.apk
```

### Method 2: F-Droid (open-source apps)
F-Droid is an open-source Android app store with thousands of games:
```sh
curl -Lo /tmp/fdroid.apk https://f-droid.org/F-Droid.apk
waydroid app install /tmp/fdroid.apk
# Then open F-Droid inside the Waydroid UI and browse/install games
```

### Method 3: Aurora Store (Google Play front-end, no account required)
Aurora Store is an open-source Play Store client that lets you download free apps:
```sh
curl -Lo /tmp/aurora.apk \
  https://auroraoss.com/AuroraStore/Stable/AuroraStore.apk
waydroid app install /tmp/aurora.apk
```

### Method 4: GApps image (Google Play)
Re-initialise Waydroid with the GApps image to get Google Play Services and the Play Store:
```sh
waydroid-setup.sh --reset --gapps
```
> **Note**: Using Google Play requires signing into a Google account within Android. OpenGame OS uses vanilla AOSP by default to respect user privacy.

### Managing Installed Apps
```sh
# List all installed packages
waydroid app list

# Launch by package name
waydroid app launch com.supercell.clashofclans

# Remove an app
adb connect 192.168.250.1:5555
adb uninstall com.example.app
```

---

## Networking & ADB

### Android Network Topology

```
Host machine
    │
    │  waydroid0 bridge (192.168.250.1/24)
    │
    ├──► Android container (192.168.250.2)
    │        │
    │        └──► Games access internet via NAT through host
    │
    └──► ADB port 5555 on 192.168.250.1
```

### ADB (Android Debug Bridge)

ADB gives you a shell and full device access from the host:
```sh
# Connect ADB to the Waydroid instance
adb connect 192.168.250.1:5555

# Open Android shell
adb shell

# Install an APK
adb install /path/to/game.apk

# Push files into Android
adb push localfile.txt /sdcard/

# Pull files from Android (game saves, screenshots)
adb pull /sdcard/DCIM/ ~/android-screenshots/

# Logcat (Android log — useful for debugging crashes)
adb logcat
```

### Port Forwarding (for multiplayer games with local servers)

```sh
# Forward host port 8080 to Android port 8080
adb forward tcp:8080 tcp:8080
```

---

## Limitations

| Limitation | Explanation |
|---|---|
| **No Google Play out of the box** | OpenGame OS uses vanilla AOSP. Use Aurora Store, F-Droid, or APK sideloading, or re-init with `--gapps`. |
| **ARM-only apps without translation** | Apps built only for ARM will not run unless libndk or libhoudini is installed. |
| **No telephony / SMS** | No modem simulation. Games requiring SMS verification (some 2FA) may fail. |
| **No camera passthrough** | Host camera devices are not passed into the container by default. |
| **Sensor emulation** | Accelerometer / gyroscope are emulated. Physics-based games may behave differently. |
| **Multi-touch limitations** | On desktop, touch is emulated via mouse. True multi-touch requires a touchscreen. |
| **DRM-protected content** | Widevine L1/L3 is not present in AOSP images. DRM-protected video streams will fail. |
| **Kernel 5.16+ for best results** | Older kernels may lack `binder_linux` as a loadable module. |
| **Wayland required** | Waydroid requires a Wayland compositor. X11-only sessions need XWayland. |
| **Root detection** | Games with root detection (e.g., some Pokémon GO variants) may detect the container environment. |

---

## Troubleshooting

### Waydroid won't start — binder not found
```sh
# Check if binder module is loaded
lsmod | grep binder

# Load it manually
sudo modprobe binder_linux devices="binder,hwbinder,vndbinder"

# Verify device nodes
ls -la /dev/binder /dev/hwbinder /dev/vndbinder
```

### Black screen / no display
```sh
# Ensure WAYLAND_DISPLAY is set
echo $WAYLAND_DISPLAY    # should show e.g. "wayland-1"

# Try running with explicit display
WAYLAND_DISPLAY=wayland-1 waydroid show-full-ui

# If using X11 session:
DISPLAY=:0 waydroid show-full-ui
```

### App crashes immediately (ARM translation issue)
```sh
# Check if it's an ARM-only app
# Connect ADB and check logcat:
adb connect 192.168.250.1:5555
adb logcat | grep -E "SIGILL|UnsatisfiedLinkError|dlopen"

# Install ARM translation:
waydroid-setup.sh --arm-translation
```

### Poor GPU performance (software rendering)
```sh
# Check if GPU passthrough is active
adb connect 192.168.250.1:5555
adb shell getprop ro.hardware.egl    # should NOT say "swiftshader"

# Verify DRI device exists
ls /dev/dri/

# Restart the container service
sudo systemctl restart waydroid-container.service
```

### Network not working inside Android
```sh
# Check IP forwarding
cat /proc/sys/net/ipv4/ip_forward   # should be 1

# Check waydroid0 interface
ip addr show waydroid0

# Restart the container
waydroid session stop
sudo systemctl restart waydroid-container.service
waydroid show-full-ui
```

### Check full Waydroid status
```sh
waydroid-setup.sh --status
waydroid status
sudo systemctl status waydroid-container.service
```
