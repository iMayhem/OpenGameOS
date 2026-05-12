# OpenGame OS

![OpenGame OS Logo](docs/logo.png)

> **Game. Freely.** — A minimal, open-source Linux gaming OS built for performance, compatibility, and transparency.

**🎮 Ready to Game** • **🔧 Easy to Build** • **🚀 Fast Boot** • **🎯 Controller-First**

---

## 🚀 Quick Start

```bash
# 1. Setup development environment
sudo ./setup-dev-env.sh

# 2. Build the ISO
sudo make iso

# 3. Test in QEMU
make qemu-test

# 4. Test the launcher
./test-launcher.sh
```

**📖 Full guide:** [QUICKSTART.md](QUICKSTART.md) | **🗺️ Roadmap:** [IMPROVEMENT_ROADMAP.md](IMPROVEMENT_ROADMAP.md)

---

## What is OpenGame OS?

OpenGame OS is a Debian-based Linux distribution engineered from the ground up for one purpose: **running games as well as possible**, on as much hardware as possible, while remaining 100% free and open source.

Unlike general-purpose distributions that treat gaming as an afterthought, or closed-source gaming OSes that you cannot audit or modify, OpenGame OS makes gaming a first-class citizen without hiding what it does under the hood.

It boots into a **gamescope-based Big Picture session**, gives you instant access to Steam, Lutris, and Heroic Games Launcher, and stays out of your way.

---

## Why Does OpenGame OS Exist?

| Problem | OpenGame OS Solution |
|---|---|
| SteamOS is semi-closed and Deck-specific | Fully open, runs on any x86_64 or ARM hardware |
| Windows gaming taxes you with telemetry | Zero telemetry. We ship no phoning-home code. |
| Ubuntu/Fedora have too much desktop cruft | Minimal rootfs (~1.8 GB). Only gaming essentials. |
| ARM gaming is fragmented | First-class RPi 4, Pinebook Pro, ODROID-N2+ support |
| DXVK/Proton setup is complex | Pre-configured Wine/DXVK/VKD3D out of the box |

---

## Features

### Gaming Stack
- **Steam** with Big Picture UI by default (via gamescope session)
- **Lutris** — unified launcher for GOG, Epic, Battle.net, itch.io
- **Heroic Games Launcher** — native GOG and Epic client
- **Wine + DXVK + VKD3D** pre-installed for Windows game compatibility
- **Proton** via Steam (auto-downloads matching runtime)
- **MangoHud** — real-time FPS, frametime, GPU/CPU usage overlay
- **GameMode** — automatic CPU/GPU governor and scheduler tuning

### Graphics
- **Mesa 23.x** — open source OpenGL 4.6 / Vulkan 1.3 for AMD and Intel
- **AMDGPU** — full open kernel driver for RX 400 through RX 7000 series
- **Intel i915 / Xe** — Arc A-series, UHD, Iris Xe
- **NVIDIA** — proprietary driver (RTX 40/30/20, GTX 16/10 series) available via apt
- **VA-API** and **VDPAU** for hardware video decode (H.264, H.265, AV1)

### Audio
- **PipeWire** — low-latency audio with full PulseAudio and JACK compatibility
- **WirePlumber** session manager
- Bluetooth audio via `libspa-0.2-bluetooth`

### Display
- **Wayland** native with **XWayland** for X11 app compatibility
- **gamescope** compositor — VRR/FreeSync support, FSR upscaling, HDR
- Fallback: bare **Weston** compositor for debugging

### Compatibility
- Multiarch (i386) enabled for 32-bit Windows games through Wine
- **ntfs-3g** for Windows game library drives
- **exFAT** support for large external drives
- **udisks2** for automatic drive mounting

### ARM Support
- Raspberry Pi 4 (BCM2711, 4/8 GB RAM)
- Raspberry Pi 3B/3B+
- Pinebook Pro (RK3399)
- ROCK64 / ROCKPro64 (RK3328/RK3399)
- ODROID-N2+ (S922X)
- Generic AArch64 UEFI devices
- Experimental: OnePlus 6/6T, Pixel 3a via postmarketOS

---

## Supported Hardware

### GPUs

| Vendor | Series | Driver | Vulkan | Notes |
|--------|--------|--------|--------|-------|
| AMD | RX 5000–7000 (RDNA/RDNA2/RDNA3) | amdgpu | RADV (Mesa) | Best open-source experience |
| AMD | RX 400–590 (Polaris) | amdgpu | RADV (Mesa) | Fully supported |
| AMD | Vega 56/64, VII | amdgpu | RADV (Mesa) | Fully supported |
| Intel | Arc A-series (Alchemist) | i915 | ANV (Mesa) | Driver improving rapidly |
| Intel | UHD 600–770, Iris Xe | i915 | ANV (Mesa) | Integrated, good perf |
| NVIDIA | RTX 40/30/20, GTX 16/10 | nvidia (proprietary) | NVK (experimental) or nvidia | Install post-boot |
| NVIDIA | GTX 900 series and older | nvidia-legacy / nouveau | nouveau (limited) | Reduced Vulkan support |

### CPUs

| Arch | Series | Notes |
|------|--------|-------|
| x86_64 | Intel Core 6th gen+ | Full support, microcode updates |
| x86_64 | AMD Ryzen all series | Full support, SMT, Precision Boost |
| x86_64 | Intel Core 2 / Pentium | Works, no AVX2 |
| aarch64 | Cortex-A55/A57/A72/A76 | RPi 4, Pinebook, ODROID |
| aarch64 | Apple M1/M2 | Experimental via Asahi Linux kernel |

### RAM
- Minimum: 4 GB (live ISO), 2 GB (installed, no Steam)
- Recommended: 8 GB for gaming
- Optimal: 16 GB+ for modern AAA titles and background tasks

### Storage
- Minimum: 20 GB for installation
- Recommended: 60 GB+ (Steam library grows fast)
- Supported: SATA SSD, NVMe, eMMC, SD card (ARM)

---

## Installation

### Method 1: Live ISO (x86_64)

1. **Download** the latest ISO from [Releases](https://github.com/opengame-os/opengame-os/releases).

2. **Verify** the checksum:
   ```sh
   sha256sum -c opengame-os-YYYYMMDD.sha256
   ```

3. **Write to USB** (replace `/dev/sdX` with your USB drive):
   ```sh
   sudo dd if=opengame-os-YYYYMMDD.iso of=/dev/sdX bs=4M status=progress && sync
   ```
   Or use [balenaEtcher](https://etcher.balena.io/) for a GUI.

4. **Boot** from the USB. Select "OpenGame OS (Live)" to try without installing.

5. **Install** by selecting "Install OpenGame OS to disk" from the GRUB menu,  
   or run the installer from the live desktop:
   ```sh
   sudo /usr/share/opengame-os/installer/install.sh
   ```

6. Follow the on-screen prompts:
   - Select your target disk
   - Choose partition layout (GPT/UEFI recommended)
   - Set username, password, hostname, timezone
   - Optionally install Steam, Lutris, NVIDIA driver

### Method 2: ARM Image (Raspberry Pi 4, Pinebook Pro, etc.)

1. **Download** the ARM image for your board:
   ```
   rpi4-opengame-os-YYYYMMDD.img.xz
   pinebook-opengame-os-YYYYMMDD.img.xz
   ```

2. **Decompress and write**:
   ```sh
   xz -d rpi4-opengame-os-YYYYMMDD.img.xz
   sudo dd if=rpi4-opengame-os-YYYYMMDD.img of=/dev/mmcblk0 bs=4M status=progress && sync
   ```

3. **Insert** the SD card / eMMC and power on.  
   Default login: `gamer` / `gamer`

### Method 3: Build from Source

See [CONTRIBUTING.md](CONTRIBUTING.md) for the full dev environment setup.

```sh
git clone https://github.com/opengame-os/opengame-os.git
cd opengame-os
sudo make iso           # Build the x86_64 ISO
sudo make arm-image TARGET=rpi4   # Build RPi 4 image
```

---

## First Boot

After installation:

1. The system boots into **greetd** → **tuigreet** → **gamescope session**.
2. Steam launches in Big Picture mode.
3. Log in with the username and password you set during installation.
4. If you installed with NVIDIA, run: `sudo opengame-driver install nvidia`

### Changing the session

To run a desktop environment instead of Big Picture mode:
```sh
# Install a DE
sudo apt-get install plasma-desktop
# Edit the greetd session
sudo nano /etc/greetd/config.toml
```

---

## Post-Install Tips

### Install NVIDIA driver
```sh
sudo apt-get update
sudo apt-get install nvidia-driver
sudo reboot
```

### Enable AMD GPU overclocking
```sh
sudo bash -c 'echo "amdgpu.ppfeaturemask=0xffffffff" >> /etc/default/grub'
sudo update-grub
sudo reboot
# Then use CoreCtrl or GreenWithEnvy
```

### Increase swappiness for gaming
```sh
echo "vm.swappiness=10" | sudo tee /etc/sysctl.d/99-gaming.conf
sudo sysctl --system
```

### Enable zram swap (useful for low-RAM systems)
```sh
sudo apt-get install zram-tools
echo "ALGO=zstd" | sudo tee -a /etc/default/zramswap
sudo systemctl restart zramswap
```

---

## Roadmap

- [ ] OTA update system (`opengame-updater`)
- [ ] First-boot graphical setup wizard
- [ ] Controller remapping GUI (`opengame-controller`)
- [ ] Game library scanner and metadata
- [ ] Flatpak integration
- [ ] Android app compatibility via Waydroid
- [ ] Custom gamescope session theme
- [ ] postmarketOS phone images (OnePlus 6, Pixel 3a)
- [ ] GPU driver auto-detection and installation
- [ ] Read-only / immutable root filesystem option (like SteamOS)

---

## Contributing

We welcome contributions of all kinds — code, documentation, testing, and hardware compatibility reports.

Please read [CONTRIBUTING.md](CONTRIBUTING.md) before submitting a pull request.

Areas that need help:
- NVIDIA driver integration testing
- ARM board ports (Radxa Rock 5B, Orange Pi 5, etc.)
- Game compatibility testing and reporting
- Documentation improvements
- UI/UX for the installer and session manager

---

## Community

- **GitHub Issues**: [Bug reports & feature requests](https://github.com/opengame-os/opengame-os/issues)
- **GitHub Discussions**: [Q&A, ideas, general chat](https://github.com/opengame-os/opengame-os/discussions)
- **Matrix**: `#opengame-os:matrix.org`
- **IRC**: `#opengame-os` on Libera.Chat

---

## License

OpenGame OS is free software, released under the [GNU General Public License v2](../LICENSE).

Individual components retain their own licenses:
- Linux kernel: GPLv2
- Mesa: MIT
- Wine: LGPL 2.1
- PipeWire: MIT
- DXVK: zlib
- Steam: Valve proprietary (closed source, not bundled in source tree)

---

## Acknowledgements

OpenGame OS builds on the shoulders of many excellent projects:

- [Debian](https://www.debian.org/) — the rock-solid base system
- [Valve / SteamOS](https://store.steampowered.com/steamos/) — for gamescope and much of the gaming stack
- [Mesa](https://www.mesa3d.org/) — open GPU drivers
- [Wine](https://www.winehq.org/) and [DXVK](https://github.com/doitsujin/dxvk) — Windows compatibility
- [postmarketOS](https://postmarketos.org/) — ARM phone inspiration
- [Armbian](https://www.armbian.com/) — ARM board expertise
- Every game developer who supports Linux natively 🎮
