# OpenGame OS — Supported Hardware

This document is the canonical reference for hardware supported by OpenGame OS.

**Legend**:
- ✅ Fully supported — works out of the box, tested by maintainers
- 🟡 Partial — works but with known limitations (see notes)
- 🔧 Manual setup required — needs extra steps after installation
- 🧪 Experimental — community-tested, may have stability issues
- ❌ Not supported

---

## Table of Contents

1. [GPUs — AMD](#gpus--amd)
2. [GPUs — NVIDIA](#gpus--nvidia)
3. [GPUs — Intel](#gpus--intel)
4. [GPUs — ARM / Integrated](#gpus--arm--integrated)
5. [CPUs — x86_64](#cpus--x86_64)
6. [CPUs — ARM](#cpus--arm)
7. [Single Board Computers (SBCs)](#single-board-computers-sbcs)
8. [Phones & Tablets](#phones--tablets)
9. [Network Cards](#network-cards)
10. [Input Devices — Controllers](#input-devices--controllers)
11. [Audio Hardware](#audio-hardware)
12. [Known Hardware Issues](#known-hardware-issues)

---

## GPUs — AMD

AMD has the best open-source GPU driver story on Linux. The `amdgpu` kernel driver and `RADV` Vulkan driver in Mesa are first-class citizens.

### AMD RDNA 3 (RX 7000 Series)

| GPU | Vulkan | OpenGL | VA-API | Gaming | Notes |
|-----|--------|--------|--------|--------|-------|
| RX 7900 XTX | ✅ 1.3 | ✅ 4.6 | ✅ H.265/AV1 | ✅ | Flagship; RADV ray tracing |
| RX 7900 XT | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| RX 7900 GRE | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| RX 7800 XT | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| RX 7700 XT | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| RX 7600 | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| Radeon 780M (iGPU) | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | RDNA3 iGPU in Ryzen 7040 series |

### AMD RDNA 2 (RX 6000 Series)

| GPU | Vulkan | OpenGL | VA-API | Gaming | Notes |
|-----|--------|--------|--------|--------|-------|
| RX 6900 XT | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| RX 6800 XT | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | Recommended: best price/perf on Linux |
| RX 6800 | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| RX 6700 XT | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| RX 6600 XT | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| RX 6600 | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | |
| RX 6500 XT | 🟡 1.2 | ✅ 4.6 | ✅ | 🟡 | Limited PCIe bandwidth (4x) |
| Radeon 680M (iGPU) | ✅ 1.3 | ✅ 4.6 | ✅ | ✅ | RDNA2 in Ryzen 6000 series |

### AMD RDNA 1 (RX 5000 Series)

| GPU | Status | Notes |
|-----|--------|-------|
| RX 5700 XT | ✅ | Great all-around card on Linux |
| RX 5700 | ✅ | |
| RX 5600 XT | ✅ | |
| RX 5500 XT | ✅ | |

### AMD GCN 4 / Polaris (RX 400/500 Series)

| GPU | Status | Notes |
|-----|--------|-------|
| RX 590 | ✅ | |
| RX 580 | ✅ | Classic budget Linux gaming card |
| RX 570 | ✅ | |
| RX 560 | ✅ | |
| RX 480 | ✅ | |
| RX 470 | ✅ | |

### AMD GCN 3 / Fiji, Tonga (R9 380, R9 390, Fury)

| GPU | Status | Notes |
|-----|--------|-------|
| R9 Fury X / Nano | ✅ | HBM1, good Vulkan via RADV |
| R9 390X / 390 | ✅ | |
| R9 380 / 380X | ✅ | |

### AMD Vega

| GPU | Status | Notes |
|-----|--------|-------|
| Radeon VII (Vega 20) | ✅ | HBM2, excellent open-source support |
| RX Vega 64 | ✅ | |
| RX Vega 56 | ✅ | |
| Vega 8/11 (Ryzen iGPU) | ✅ | Common in budget APUs |

---

## GPUs — NVIDIA

NVIDIA support requires the **proprietary driver**, which must be installed separately.
The open-source `nouveau` driver works for display output but is not suitable for gaming.

### Install NVIDIA driver
```sh
sudo apt-get update
sudo apt-get install nvidia-driver firmware-misc-nonfree
sudo reboot
```

### NVIDIA RTX 40 Series (Ada Lovelace)

| GPU | Driver Version | Vulkan | DLSS 3 | Notes |
|-----|---------------|--------|--------|-------|
| RTX 4090 | nvidia ≥ 525 | ✅ 1.3 | ✅ | |
| RTX 4080 Super / 4080 | nvidia ≥ 525 | ✅ 1.3 | ✅ | |
| RTX 4070 Ti Super / 4070 Ti | nvidia ≥ 525 | ✅ 1.3 | ✅ | |
| RTX 4070 Super / 4070 | nvidia ≥ 525 | ✅ 1.3 | ✅ | |
| RTX 4060 Ti / 4060 | nvidia ≥ 525 | ✅ 1.3 | ✅ | |

### NVIDIA RTX 30 Series (Ampere)

| GPU | Driver Version | Vulkan | DLSS | Notes |
|-----|---------------|--------|------|-------|
| RTX 3090 Ti / 3090 | nvidia ≥ 470 | ✅ 1.3 | ✅ DLSS 2 | |
| RTX 3080 Ti / 3080 | nvidia ≥ 470 | ✅ 1.3 | ✅ | |
| RTX 3070 Ti / 3070 | nvidia ≥ 470 | ✅ 1.3 | ✅ | |
| RTX 3060 Ti / 3060 | nvidia ≥ 470 | ✅ 1.3 | ✅ | |
| RTX 3050 | nvidia ≥ 470 | ✅ 1.3 | ✅ | |

### NVIDIA RTX 20 Series (Turing)

| GPU | Status | Notes |
|-----|--------|-------|
| RTX 2080 Ti / Super / 2080 | ✅ | nvidia ≥ 418 |
| RTX 2070 Super / 2070 | ✅ | |
| RTX 2060 Super / 2060 | ✅ | |

### NVIDIA GTX 16 Series (Turing, no RT cores)

| GPU | Status | Notes |
|-----|--------|-------|
| GTX 1660 Ti Super / 1660 Super | ✅ | Great budget card |
| GTX 1650 Super / 1650 | ✅ | |

### NVIDIA GTX 10 Series (Pascal)

| GPU | Status | Notes |
|-----|--------|-------|
| GTX 1080 Ti / 1080 | ✅ | Aging but works well |
| GTX 1070 Ti / 1070 | ✅ | |
| GTX 1060 6GB / 3GB | ✅ | Very common, well-supported |
| GTX 1050 Ti / 1050 | ✅ | |

### NVIDIA GTX 900 Series (Maxwell) and older

| GPU | Status | Notes |
|-----|--------|-------|
| GTX 970 / 980 / 980 Ti | 🟡 | nvidia-legacy-470xx branch |
| GTX 950 / 960 | 🟡 | legacy driver |
| GTX 750 Ti and older | 🔧 | May require nvidia-legacy-390xx |

---

## GPUs — Intel

Intel integrated and discrete graphics use the open-source `i915` / `xe` kernel driver and `ANV` Vulkan driver in Mesa.

### Intel Arc (Xe-HPG)

| GPU | Vulkan | OpenGL | Notes |
|-----|--------|--------|-------|
| Arc A770 16GB / 8GB | ✅ 1.3 | ✅ 4.6 | Best Intel discrete option; improving rapidly |
| Arc A750 | ✅ 1.3 | ✅ 4.6 | Good price/perf |
| Arc A580 | ✅ 1.3 | ✅ 4.6 | |
| Arc A380 | ✅ 1.3 | ✅ 4.6 | Entry-level |
| Arc A310 | 🟡 | ✅ | Limited by TDP |

### Intel Iris Xe / UHD (integrated, Gen12+)

| GPU | Status | Notes |
|-----|--------|-------|
| Iris Xe (Tiger Lake, 11th gen) | ✅ | 96 EU, decent for indie games |
| Iris Xe (Alder Lake, 12th gen) | ✅ | |
| Iris Xe (Raptor Lake, 13th gen) | ✅ | |
| Iris Xe (Meteor Lake, Core Ultra) | ✅ | Xe-LP / Xe-LPG |
| UHD 770 / 750 / 630 | ✅ | Older but stable |
| UHD 620 / 617 | ✅ | |

### Intel HD Graphics (Gen 9, Skylake–Kaby Lake)

| GPU | Status | Notes |
|-----|--------|-------|
| HD 530 / 630 | 🟡 | Vulkan 1.0 only via ANV, no Vulkan 1.3 |
| HD 620 / 520 | 🟡 | |

---

## GPUs — ARM / Integrated

| GPU | Board | Driver | OpenGL | Vulkan | Notes |
|-----|-------|--------|--------|--------|-------|
| VideoCore VII | Raspberry Pi 5 | v3d (Mesa) | ES 3.1 | 🧪 1.0 | Very new; improving |
| VideoCore VI | Raspberry Pi 4 | v3d (Mesa) | ES 3.1 | ❌ | No Vulkan in mainline |
| VideoCore IV | RPi 2/3 | vc4 (Mesa) | ES 2.0 | ❌ | Very limited |
| Mali-T860 (Bifrost) | Pinebook Pro (RK3399) | Panfrost | ES 3.0 | ❌ | Partial via Panfrost |
| Mali-G52 | ODROID-N2+ | Panfrost | ES 3.1 | 🧪 | Panfrost improving |
| Mali-G710 | Dimensity 9000 | Panfrost | ES 3.1 | 🧪 | Experimental |

---

## CPUs — x86_64

### AMD

| Series | Socket | Status | Notes |
|--------|--------|--------|-------|
| Ryzen 7000 (Zen 4, AM5) | AM5 | ✅ | DDR5, PCIe 5.0 |
| Ryzen 5000 (Zen 3, AM4) | AM4 | ✅ | Including 5800X3D (best gaming CPU) |
| Ryzen 3000 (Zen 2, AM4) | AM4 | ✅ | |
| Ryzen 2000 (Zen+, AM4) | AM4 | ✅ | |
| Ryzen 1000 (Zen, AM4) | AM4 | ✅ | No AVX-512 |
| Athlon 3000G / 200GE | AM4 | ✅ | With Vega iGPU |
| EPYC / Threadripper | TR4/SP3 | ✅ | Works; extreme core counts |

### Intel

| Series | Socket | Status | Notes |
|--------|--------|--------|-------|
| Core Ultra (Meteor Lake, Gen 1) | LGA1851 | ✅ | New iGPU architecture |
| 13th/14th gen (Raptor Lake) | LGA1700 | ✅ | P+E cores, hyperthreading |
| 12th gen (Alder Lake) | LGA1700 | ✅ | First hybrid Intel CPU |
| 11th gen (Rocket Lake) | LGA1200 | ✅ | |
| 10th gen (Comet Lake) | LGA1200 | ✅ | |
| 9th gen (Coffee Lake-R) | LGA1151 | ✅ | |
| 8th gen (Coffee Lake) | LGA1151 | ✅ | |
| 6th/7th gen (Skylake/Kaby Lake) | LGA1151 | ✅ | No AVX-512 |
| Core i3/i5/i7 (4th gen, Haswell) | LGA1150 | 🟡 | Works, no PCIe 4.0 |
| Core 2 Duo/Quad | LGA775 | 🟡 | No SSE4.2; some games won't launch |

### Minimum CPU requirements
- SSE4.2 support (most games since ~2012 require it)
- AVX2 recommended for modern AAA games
- AVX-512 not required but benefits some rendering workloads

---

## CPUs — ARM

| SoC | Board | Arch | Status | Notes |
|-----|-------|------|--------|-------|
| BCM2711 (4× Cortex-A72) | RPi 4 | aarch64 | ✅ | Best supported ARM board |
| BCM2837 (4× Cortex-A53) | RPi 3B/3B+ | aarch64 | ✅ | Limited RAM (1 GB) |
| RK3399 (2× A72 + 4× A53) | Pinebook Pro, ROCKPro64 | aarch64 | ✅ | Capable mid-range SoC |
| RK3328 (4× Cortex-A53) | ROCK64 | aarch64 | ✅ | Budget board, limited |
| S922X (4× A73 + 2× A53) | ODROID-N2+ | aarch64 | ✅ | Fast, good thermals |
| RK3588 (4× A76 + 4× A55) | Radxa Rock 5B | aarch64 | 🧪 | Very powerful, experimental |
| RK3588S (4× A76 + 4× A55) | Orange Pi 5 | aarch64 | 🧪 | |
| Snapdragon 845 | OnePlus 6, Pixel 3 | aarch64 | 🧪 | Via postmarketOS |
| Snapdragon 855 | OnePlus 7 Pro | aarch64 | 🧪 | Via postmarketOS |
| Exynos 990 / 9820 | Samsung Galaxy S20/S10 | aarch64 | 🧪 | Experimental |
| Apple M1 | MacBook Air/Pro 2020 | aarch64 | 🧪 | Via Asahi Linux kernel |
| Apple M2 | MacBook Air/Pro 2022 | aarch64 | 🧪 | Via Asahi Linux kernel |

---

## Single Board Computers (SBCs)

### Raspberry Pi

| Board | RAM | Status | Notes |
|-------|-----|--------|-------|
| Raspberry Pi 5 | 4/8 GB | 🧪 | New; VideoCore VII Vulkan in progress |
| Raspberry Pi 4 Model B | 1/2/4/8 GB | ✅ | 8 GB recommended |
| Raspberry Pi 4 Compute Module (CM4) | up to 8 GB | ✅ | Same SoC as RPi 4 |
| Raspberry Pi 3 Model B+ | 1 GB | 🟡 | Functional but slow |
| Raspberry Pi Zero 2 W | 512 MB | 🟡 | Very limited; no desktop |

**RPi 4 setup notes**:
- Use a Class 10 / A1-rated microSD or USB 3.0 SSD for best performance
- Enable USB boot in EEPROM for SSD boot: `sudo rpi-eeprom-config --edit`
- GPU memory split: set `gpu_mem=256` in `config.txt` for gaming

### Rockchip Boards

| Board | SoC | RAM | Status | Notes |
|-------|-----|-----|--------|-------|
| Pinebook Pro | RK3399 | 4 GB | ✅ | ARM laptop; good keyboard |
| ROCKPro64 | RK3399 | 4 GB | ✅ | Desktop-class board |
| ROCK64 | RK3328 | 1/2/4 GB | ✅ | Budget option |
| Radxa Rock Pi 4 | RK3399 | 2/4 GB | ✅ | Same SoC as Pinebook |
| Radxa Rock 5B | RK3588 | 4/8/16 GB | 🧪 | Very fast; mainline kernel WIP |
| Orange Pi 5 | RK3588S | 4/8/16 GB | 🧪 | |

**U-Boot offset for Rockchip**:
```sh
dd if=u-boot-rockchip.bin of=/dev/mmcblk0 seek=64 bs=512 conv=notrunc
```

### Amlogic Boards

| Board | SoC | RAM | Status | Notes |
|-------|-----|-----|--------|-------|
| ODROID-N2+ | S922X | 2/4 GB | ✅ | Recommended; good mainline support |
| ODROID-N2 | S922X | 2/4 GB | ✅ | |
| ODROID-C4 | S905X3 | 4 GB | 🟡 | Fewer upstream driver patches |
| Banana Pi M5 | S905X3 | 4 GB | 🟡 | |

**U-Boot offset for Amlogic**:
```sh
dd if=u-boot.bin of=/dev/mmcblk0 seek=1 bs=512 conv=notrunc
```

---

## Phones & Tablets

Phone support is provided through collaboration with [postmarketOS](https://postmarketos.org/).
These images boot a mainline (or close-to-mainline) Linux kernel.

> **Important**: Phone gaming is limited. Most 3D games require Vulkan, and ARM Vulkan
> drivers (Panfrost, Turnip for Adreno) are still maturing.

### Qualcomm Snapdragon (Adreno GPU)

| Device | SoC | Adreno | Vulkan | Status | Notes |
|--------|-----|--------|--------|--------|-------|
| OnePlus 6 / 6T | SD845 | 630 | 🧪 Turnip | 🧪 | postmarketOS; Turnip Vulkan |
| Google Pixel 3a | SD670 | 615 | 🧪 Turnip | 🧪 | |
| Google Pixel 4 | SD855 | 640 | 🧪 Turnip | 🧪 | |
| Xiaomi Mi 9 | SD855 | 640 | 🧪 Turnip | 🧪 | |
| Google Pixel 3 | SD845 | 630 | 🧪 Turnip | 🧪 | |

> **Turnip** is the open-source Adreno Vulkan driver in Mesa. It is functional
> but missing some extensions needed by modern games.

### MediaTek / Samsung Exynos

| Device | SoC | GPU | Status | Notes |
|--------|-----|-----|--------|-------|
| Samsung Galaxy S20 | Exynos 990 | Mali-G77 | 🧪 | Panfrost driver |
| Samsung Galaxy Tab S6 | SD855 | Adreno 640 | 🧪 | |
| Xiaomi Pad 5 | SD860 | Adreno 640 | 🧪 | |

### Prerequisites for phone installation

1. Unlocked bootloader
2. fastboot / Heimdall access
3. postmarketOS installed as base (provides mainline kernel)
4. See [postmarketOS device wiki](https://wiki.postmarketos.org/wiki/Devices) for device status

---

## Network Cards

### Wi-Fi

| Chipset | Cards | Driver | Status | Notes |
|---------|-------|--------|--------|-------|
| Intel AX210 | Intel Wi-Fi 6E AX210 | iwlwifi | ✅ | Best Linux Wi-Fi card |
| Intel AX200 | Intel Wi-Fi 6 AX200 | iwlwifi | ✅ | Excellent |
| Intel AC 9260 / 8265 / 8260 | Various | iwlwifi | ✅ | |
| Realtek RTL8822CE | Many laptops | rtw88 | ✅ | firmware-realtek required |
| Realtek RTL8821CE | Budget laptops | rtw88 | ✅ | |
| Realtek RTL8188EE | Older budget | rtl8188ee | 🟡 | Slow, but works |
| Atheros QCA9377 | Laptops | ath10k | ✅ | firmware-atheros required |
| Broadcom BCM4360 | MacBook Air 2013-2015 | wl (proprietary) | 🔧 | `apt-get install broadcom-sta-dkms` |
| Mediatek MT7921 | Some laptops | mt7921 | ✅ | Good open source driver |

### Ethernet

| Chipset | Speed | Driver | Status |
|---------|-------|--------|--------|
| Intel I225-V | 2.5 GbE | igc | ✅ |
| Intel I219-V | 1 GbE | e1000e | ✅ |
| Realtek RTL8125 | 2.5 GbE | r8169 | ✅ |
| Realtek RTL8111 / 8168 | 1 GbE | r8169 | ✅ |
| Aquantia AQC107 | 10 GbE | atlantic | ✅ |

---

## Input Devices — Controllers

Controllers are supported via the Linux `evdev` and `hid` subsystems. No drivers needed.

| Controller | Connection | Rumble | Gyro | Status | Notes |
|-----------|-----------|--------|------|--------|-------|
| Xbox Series X/S | USB + BT | ✅ | ❌ | ✅ | xpadneo for BT rumble |
| Xbox One S | USB + BT | ✅ | ❌ | ✅ | |
| Xbox 360 | USB | ✅ | ❌ | ✅ | Native kernel driver |
| PS5 DualSense | USB + BT | ✅ | ✅ | ✅ | dualsensectl for extras |
| PS4 DualShock 4 | USB + BT | ✅ | ✅ | ✅ | |
| PS3 DualShock 3 | USB + BT | ✅ | ✅ | 🔧 | BT pairing needs sixpair |
| Nintendo Switch Pro | USB + BT | ✅ | ✅ | ✅ | |
| Nintendo Joy-Con | BT | ✅ | ✅ | ✅ | joycond daemon for combined |
| 8BitDo SN30 Pro+ | USB + BT | ✅ | ❌ | ✅ | Use X-input mode |
| 8BitDo Ultimate | USB + BT + 2.4G | ✅ | ❌ | ✅ | |
| Steam Controller | USB + BT + dongle | ✅ | ✅ | ✅ | sc-controller for config |
| Logitech F310/F710 | USB | ✅ | ❌ | ✅ | |
| Razer Wolverine | USB | ✅ | ❌ | ✅ | |

**Tip**: Install `xpadneo` for better Xbox controller Bluetooth support:
```sh
sudo apt-get install dkms
git clone https://github.com/atar-axis/xpadneo.git
cd xpadneo && sudo ./install.sh
```

---

## Audio Hardware

### Onboard (Motherboard) Audio

| Codec | Chipset | Status | Notes |
|-------|---------|--------|-------|
| Realtek ALC1220 | High-end motherboards | ✅ | |
| Realtek ALC892 / 897 | Mid-range | ✅ | |
| Realtek ALC887 | Budget | ✅ | |
| AMD HD Audio | Ryzen (HDMI/DP output) | ✅ | |
| Intel HDA | All Intel platforms | ✅ | |

### USB Audio / DACs

Most USB audio class (UAC1/UAC2) devices work without drivers via the Linux `snd-usb-audio` module.

| Device | Status | Notes |
|--------|--------|-------|
| FiiO K3 / K5 Pro | ✅ | UAC2 |
| Behringer UMC22 / UMC202HD | ✅ | UAC2 |
| Focusrite Scarlett 2i2 (3rd gen+) | ✅ | UAC2; some models need scarlett-gen2 driver |
| SteelSeries Arctis 7 (USB dongle) | ✅ | |
| HyperX Cloud II (USB) | ✅ | |
| Generic USB headsets | ✅ | |

### Bluetooth Audio

Supported codecs (via `libspa-0.2-bluetooth` + WirePlumber):

| Codec | Quality | Notes |
|-------|---------|-------|
| SBC | Standard | Universal, always works |
| SBC-XQ | High quality | Works with compatible headsets |
| AAC | Apple standard | Works with AirPods etc. |
| aptX | Good | Qualcomm headsets |
| aptX HD | High quality | |
| LDAC | Sony Hi-Res | Sony WH-1000XM3/4/5, etc. |
| aptX Adaptive | Adaptive | Qualcomm headsets |

---

## Known Hardware Issues

### AMD

| Issue | Affected Hardware | Workaround |
|-------|------------------|-----------|
| System freeze on suspend/resume | RX 6000 series (some) | `echo 1 > /sys/module/amdgpu/parameters/gpu_recovery` |
| HDMI audio disappears after sleep | Vega GPUs | `sudo systemctl restart pipewire` |
| PCIe Gen 4 instability | RX 6500 XT (4x bandwidth) | Set PCIe Gen 3 in BIOS |

### NVIDIA

| Issue | Affected Hardware | Workaround |
|-------|------------------|-----------|
| Black screen after install | All NVIDIA | Add `nomodeset` to GRUB kernel params, install nvidia-driver |
| Wayland cursor invisible | Pre-driver 545 | Upgrade to nvidia ≥ 545 |
| G-Sync/FreeSync on Wayland | All | Requires nvidia ≥ 525 + `ForceCompositionPipeline` |

### Intel Arc

| Issue | Affected Hardware | Workaround |
|-------|------------------|-----------|
| Performance regression on older kernels | Arc A-series | Use kernel 6.2+ |
| Shader compilation stutters | Arc A770/A750 | Enable `DRI_PRIME=1`, Mesa ANV has work ongoing |

### ARM / RPi

| Issue | Affected Hardware | Workaround |
|-------|------------------|-----------|
| SD card corruption | All RPi | Use high-endurance SD card or USB SSD |
| Overheating throttling | RPi 4 (passively cooled) | Add heatsink + fan; set `arm_freq=1500` max |
| 4K HDMI not working | RPi 4 | Set `hdmi_enable_4kp60=1` in config.txt |

---

## Reporting New Hardware

If you have hardware not listed here, please test it and report results in
[GitHub Discussions](https://github.com/opengame-os/opengame-os/discussions) under
"Hardware Compatibility". See [CONTRIBUTING.md](CONTRIBUTING.md) for the report template.
