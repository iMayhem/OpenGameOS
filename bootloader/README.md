# OpenGame OS — Bootloader Strategy

This document describes the bootloader architecture for OpenGame OS across
its two supported target architectures: **x86_64** (desktops, gaming laptops)
and **ARM64** (handhelds, SBCs, phones, embedded gaming devices).

---

## Table of Contents

1. [Overview](#overview)
2. [x86_64: GRUB 2](#x86_64-grub-2)
   - [Why GRUB?](#why-grub)
   - [Boot Sequence](#x86_64-boot-sequence)
   - [EFI vs Legacy BIOS](#efi-vs-legacy-bios)
   - [Secure Boot](#secure-boot)
   - [Boot Modes](#boot-modes)
   - [Configuration Files](#grub-configuration-files)
   - [Installing GRUB](#installing-grub)
3. [ARM64: U-Boot](#arm64-u-boot)
   - [Why U-Boot?](#why-u-boot)
   - [Boot Sequence](#arm64-boot-sequence)
   - [Device Tree Blobs](#device-tree-blobs-dtbs)
   - [Platform-specific Notes](#platform-specific-notes)
   - [Environment Variables](#environment-variables)
   - [Installing U-Boot](#installing-u-boot)
4. [Partition Layout](#partition-layout)
5. [Kernel Parameters Reference](#kernel-parameters-reference)
6. [Updating the Bootloader](#updating-the-bootloader)
7. [Troubleshooting](#troubleshooting)

---

## Overview

OpenGame OS uses a **dual-bootloader strategy** because the x86_64 and ARM64
ecosystems have fundamentally different firmware models:

| Feature | x86_64 (GRUB 2) | ARM64 (U-Boot) |
|---|---|---|
| Firmware interface | UEFI (BIOS legacy supported) | ARM Trusted Firmware (ATF) / PSCI |
| Hardware description | ACPI tables (built-in) | Device Tree Blobs (per-board DTB) |
| Boot discovery | EFI boot manager / GPT | Hard-coded load addresses |
| Config format | GRUB scripting language | Shell-like env variable commands |
| Dynamic menu | Yes (runtime scripting) | Limited (env-based) |
| Secure Boot | Yes (UEFI Secure Boot) | Optional (HAB/OP-TEE) |
| Standard | UEFI + GRUB = broadly standard | Fragmented (no universal ARM boot std) |

Both bootloaders load the same OpenGame OS kernel and initramfs. The kernel
sees an identical runtime environment regardless of which bootloader brought it
up, thanks to:
- A shared `ogos.mode=` kernel command line parameter (gaming/desktop/recovery)
- Systemd targets that respond to `ogos.mode=` to set up the right profiles
- A shared initramfs that handles both EFI and DT-based hardware init

---

## x86_64: GRUB 2

### Why GRUB?

GRUB (GRand Unified Bootloader) version 2 is the de-facto standard Linux
bootloader on x86_64. Reasons for choosing it:

1. **Universal EFI support:** All modern x86 motherboards implement UEFI. GRUB
   installs as an EFI application into the EFI System Partition (ESP) and
   integrates with the UEFI boot manager (`efibootmgr`).

2. **Rich scripting language:** GRUB's built-in shell supports conditionals,
   variables, loops, file existence checks, and module loading. This enables
   the multi-mode boot menu (Gaming / Desktop / Recovery / Safe Graphics)
   implemented in `grub/ogos.cfg`.

3. **Multiple filesystem support:** GRUB can read ext4, btrfs, xfs, and fat32
   natively. It doesn't need a separate FAT boot partition for the kernel — it
   can read directly from the root filesystem (though a separate `/boot` is
   recommended for cleaner layout).

4. **Widely supported:** Package managers (apt, dnf, pacman) all know how to
   install and update GRUB. The `grub-install` and `grub-mkconfig` tools handle
   EFI registration and config generation.

5. **Mature Secure Boot support:** GRUB 2 can be signed with a certificate
   trusted by the UEFI Secure Boot keychain, enabling verified boot on locked
   platforms without disabling Secure Boot.

### x86_64 Boot Sequence

```
Power On
    |
    v
UEFI Firmware (POST, hardware init, ACPI tables)
    |
    v
EFI Boot Manager
    --> Reads /EFI/ogos/grubx64.efi from ESP (EFI System Partition)
    |
    v
GRUB 2 (grubx64.efi)
    --> Loads /boot/grub/grub.cfg  (or /EFI/ogos/grub.cfg)
    --> Displays boot menu
    --> User selects entry (or default after timeout)
    |
    v
GRUB loads kernel + initramfs
    --> linux  /boot/vmlinuz-ogos-x86_64 [cmdline]
    --> initrd /boot/initrd.img-ogos-x86_64
    |
    v
Linux kernel decompresses (bzImage self-extraction)
    |
    v
initramfs (dracut/mkinitramfs)
    --> Loads early drivers (NVMe, AHCI, LVM, LUKS)
    --> Mounts root filesystem
    --> Pivots to real root
    |
    v
systemd (PID 1)
    --> Reads ogos.mode= from /proc/cmdline
    --> Activates ogos-gaming.target / graphical.target / rescue.target
    |
    v
OpenGame OS Desktop (Gamescope / Wayland)
```

### EFI vs Legacy BIOS

OpenGame OS **primarily targets UEFI**. All systems manufactured after 2012
support UEFI. Legacy BIOS (CSM) support is provided for older hardware:

**UEFI (recommended):**
```
ESP partition (FAT32, 512MB minimum):
    /EFI/ogos/grubx64.efi      — GRUB EFI binary
    /EFI/ogos/grub.cfg         — Minimal stub config pointing to /boot
    /EFI/Boot/bootx64.efi      — Fallback EFI binary (for non-standard firmware)
```

**Legacy BIOS (MBR/GPT):**
```
grub-install --target=i386-pc /dev/sdX
```
GRUB's core image is embedded in the MBR and the 1MB BIOS boot gap at the
start of the disk. This path is tested but not the primary target.

### Secure Boot

OpenGame OS supports UEFI Secure Boot via the **shim** approach:

```
UEFI Secure Boot keychain
    --> Trusts Microsoft certificate (present on all shipping firmware)
    --> shim.efi is signed by Microsoft
        --> shim validates grubx64.efi against the MOK (Machine Owner Key)
            --> GRUB validates the kernel and initramfs via GRUB module sig
```

**To enroll the OpenGame OS signing key:**
```sh
# Generate MOK (Machine Owner Key)
openssl req -newkey rsa:4096 -nodes -keyout ogos-mok.key \
    -new -x509 -sha256 -days 3650 -out ogos-mok.crt \
    -subj "/CN=OpenGame OS Secure Boot Key/"

# Sign the kernel
sbsign --key ogos-mok.key --cert ogos-mok.crt \
    /boot/vmlinuz-ogos-x86_64 --output /boot/vmlinuz-ogos-x86_64.signed

# Enroll the key (requires reboot into firmware)
mokutil --import ogos-mok.crt
```

For most gaming use cases, Secure Boot can be left **enabled with the default
vendor keys** (shim works) or **disabled** if you prefer a simpler setup.
Disabling Secure Boot does NOT reduce gaming performance.

### Boot Modes

| Menu Entry | Purpose | Key Parameters |
|---|---|---|
| **Gaming Mode** | Default: max performance | `mitigations=off`, `cpufreq.default_governor=performance`, `nohz_full=1-7`, `processor.max_cstate=1` |
| **Desktop Mode** | Balanced: gaming + daily use | `mitigations=auto`, `cpufreq.default_governor=schedutil` |
| **Recovery Mode** | Rescue shell, filesystem repair | `systemd.unit=rescue.target`, `nomodeset`, `loglevel=7` |
| **Safe Graphics** | GPU driver bypass | `nomodeset`, `modprobe.blacklist=amdgpu,i915,nouveau` |
| **Memtest86+** | RAM diagnostics | (Separate binary, not Linux kernel) |
| **UEFI Firmware** | Jump to BIOS/UEFI setup | `fwsetup` (GRUB built-in) |

### GRUB Configuration Files

```
bootloader/grub/
    ogos.cfg                  — Main GRUB config (copy to /boot/grub/grub.cfg)
```

**To apply:**
```sh
# Install GRUB to EFI
grub-install --target=x86_64-efi \
             --efi-directory=/boot/efi \
             --bootloader-id=ogos \
             --recheck

# Copy config
cp bootloader/grub/ogos.cfg /boot/grub/grub.cfg

# Update UUIDs (IMPORTANT — replace placeholder with real UUID)
ROOT_UUID=$(blkid -s UUID -o value /dev/YOUR_ROOT_PARTITION)
sed -i "s/REPLACE_WITH_ROOT_PARTITION_UUID/${ROOT_UUID}/" /boot/grub/grub.cfg
```

### Installing GRUB

```sh
# Debian / Ubuntu
apt install grub-efi-amd64 grub-efi-amd64-signed shim-signed

# Fedora / RHEL
dnf install grub2-efi-x64 grub2-tools shim

# Arch Linux
pacman -S grub efibootmgr

# Install to EFI
grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=ogos
grub-mkconfig -o /boot/grub/grub.cfg
```

---

## ARM64: U-Boot

### Why U-Boot?

U-Boot (Das U-Boot, the Universal Bootloader) is the dominant bootloader in
the ARM embedded and SBC ecosystem. Unlike x86_64 where UEFI is universal,
ARM has **no universal firmware standard** — each SoC vendor (Qualcomm, ARM,
Rockchip, MediaTek, Broadcom) implements a different pre-boot environment.

U-Boot sits between the proprietary SoC ROM code and the Linux kernel:

```
SoC ROM code (vendor-proprietary, loaded from fuses/OTP)
    |
ARM Trusted Firmware (ATF) — BL1/BL2/BL31 (open source, runs in EL3)
    |
U-Boot (runs in EL2 or EL1, loaded by ATF)
    |
Linux kernel (runs in EL1)
```

**Reasons for choosing U-Boot for OpenGame OS ARM:**

1. **Universal ARM support:** U-Boot has upstream support for Qualcomm, Rockchip,
   Raspberry Pi, MediaTek, Allwinner, and dozens of other ARM SoC families.

2. **Device Tree support:** U-Boot can load, modify, and pass Device Tree Blobs
   to the kernel. It also supports DTB overlays for hardware customization.

3. **Environment-based configuration:** U-Boot's environment variable system
   (stored in eMMC, SD, or NAND flash) provides a clean mechanism for
   multi-mode boot (`bootmode=gaming/desktop/recovery`).

4. **Scriptable boot logic:** The `bootcmd` variable supports complex boot
   scripts with conditionals and error recovery, mimicking GRUB's flexibility
   within U-Boot's more constrained environment.

5. **Actively maintained:** U-Boot releases every ~3 months with new SoC
   support, making it a reasonable target for new hardware support.

### ARM64 Boot Sequence

```
Power On
    |
    v
SoC ROM code (BL0)
    --> Loads BL1/BL2 from fixed flash location (eMMC boot0, SPI flash, etc.)
    |
    v
ARM Trusted Firmware (ATF) — BL31
    --> Initializes secure world (TrustZone, PSCI, SCMI)
    --> Starts SCMI server (CPU/clock/power management interface)
    |
    v
U-Boot (BL33 — Normal World Bootloader)
    --> Executes preboot (USB scan, display init)
    --> Runs bootcmd
    --> Loads kernel (Image.gz) from eMMC/SD at kernel_addr_r
    --> Loads initrd from eMMC/SD at initrd_addr_r
    --> Loads DTB from eMMC/SD at fdt_addr_r
    --> Applies DTB overlays (if dtb_overlays is set)
    --> Sets bootargs (ogos_gaming_cmdline / etc.)
    --> Executes: booti kernel_addr_r initrd_addr_r:size fdt_addr_r
    |
    v
Linux kernel
    --> Reads DTB to discover hardware (clocks, regulators, GPIO, USB, display)
    --> Reads PSCI to manage CPU cores, power states
    |
    v
initramfs
    --> Loads GPU firmware (adreno/mali firmware from /lib/firmware/ogos)
    --> Mounts root (F2FS/ext4 from eMMC)
    |
    v
systemd → OpenGame OS
```

### Device Tree Blobs (DTBs)

Device Tree is the central mechanism by which Linux discovers ARM hardware.
The kernel **does not have compiled-in knowledge** of GPIO pin assignments,
clock frequencies, regulator voltages, or bus topologies — all of this comes
from the DTB passed by the bootloader.

OpenGame OS ships a curated set of DTBs for supported boards:

| Board | SoC | DTB file |
|---|---|---|
| Orange Pi 5 | RK3588S | `rockchip/rk3588s-orangepi-5.dtb` |
| Rock 5B | RK3588 | `rockchip/rk3588-rock-5b.dtb` |
| Raspberry Pi 5 | BCM2712 | `broadcom/bcm2712-rpi-5-b.dtb` |
| Raspberry Pi 4B | BCM2711 | `broadcom/bcm2711-rpi-4-b.dtb` |
| Khadas VIM4 | A311D2 | `amlogic/meson-a311d2-khadas-vim4.dtb` |
| Snapdragon Dev Kit | SM8550 | `qcom/sm8550-qrd.dtb` |

**DTB overlays** extend the base DTB without modifying it. Set
`dtb_overlays` in the U-Boot environment to activate optional features:

```sh
setenv dtb_overlays "ogos-usb-otg.dtbo ogos-hdmi-audio.dtbo"
saveenv
```

### Platform-specific Notes

#### Rockchip (RK3568, RK3588)
- U-Boot is flashed to a dedicated area on eMMC (sectors 64–8191 on eMMC)
- SoC boot order: SPI NOR → eMMC → SD → USB (configurable via BROM)
- U-Boot package: `rkbin` (Rockchip binary blob pack) + `u-boot-rockchip`
- Flash command:
  ```sh
  dd if=idbloader.img of=/dev/mmcblk0 seek=64 conv=notrunc
  dd if=u-boot.itb   of=/dev/mmcblk0 seek=16384 conv=notrunc
  ```

#### Qualcomm Snapdragon
- Qualcomm devices use **Hypervisor + UEFI** (QHEE) rather than plain U-Boot
  on shipping consumer devices. The U-Boot env in `ogos-arm.env` is for
  developer-unlocked devices and the Snapdragon Dev Kit
- For consumer phones: OpenGame OS uses the existing UEFI + GRUB2 for ARM64
  via Qualcomm's EDK2 port. The GRUB entry is identical to x86_64 minus the
  `bzImage`/`booti` difference.

#### Raspberry Pi 4B / 5
- RPi firmware is a separate entity (VideoCore firmware in `/boot/`)
- U-Boot is loaded as a kernel stub: `kernel=u-boot.bin` in `config.txt`
- Alternatively, RPi 5 supports full UEFI via the RPi UEFI firmware project,
  enabling standard GRUB + EFI boot (same as x86_64).

### Environment Variables

The U-Boot environment is documented in `uboot/ogos-arm.env`. Key variables:

| Variable | Description |
|---|---|
| `bootmode` | `gaming` / `desktop` / `recovery` — selects kernel cmdline |
| `bootdev` | Boot block device (`mmc 0`, `nvme 0`, etc.) |
| `dtb_file` | Board-specific DTB filename |
| `dtb_overlays` | Space-separated list of `.dtbo` overlay files |
| `root_partuuid` | GPT PARTUUID of the root partition |
| `kernel_addr_r` | RAM load address for kernel image |
| `bootcmd` | Complete boot command sequence |

**To change boot mode at runtime (U-Boot shell):**
```
setenv bootmode recovery
saveenv
run bootcmd
```

**To change boot mode from Linux (requires fw_env tools):**
```sh
fw_setenv bootmode gaming   # Next boot will be Gaming Mode
fw_setenv bootmode desktop  # Or Desktop Mode
```

### Installing U-Boot

Installation is highly board-specific. General procedure:

```sh
# 1. Build U-Boot for your target board
git clone https://source.denx.de/u-boot/u-boot.git
cd u-boot
make CROSS_COMPILE=aarch64-linux-gnu- <board>_defconfig
make CROSS_COMPILE=aarch64-linux-gnu- -j$(nproc)

# 2. Flash to storage (Rockchip example — adjust offsets for other platforms)
dd if=idbloader.img of=/dev/mmcblk0 seek=64 conv=notrunc,fsync
dd if=u-boot.itb   of=/dev/mmcblk0 seek=16384 conv=notrunc,fsync

# 3. Apply OpenGame OS U-Boot environment
apt install u-boot-tools   # for fw_setenv
fw_setenv -s bootloader/uboot/ogos-arm.env

# 4. Update DTB path to match your board
fw_setenv dtb_file rockchip/rk3588-rock-5b.dtb

# 5. Update root partition UUID
ROOT_UUID=$(blkid -s PARTUUID -o value /dev/mmcblk0p2)
fw_setenv root_partuuid ${ROOT_UUID}
```

---

## Partition Layout

Both x86_64 and ARM64 use a **GPT partition table**. Recommended layout:

### x86_64 (UEFI)

| # | Size | Type | Contents |
|---|---|---|---|
| 1 | 512 MB | EFI System (FAT32) | GRUB EFI binary, kernel (optional) |
| 2 | 1–2 GB | Linux | `/boot` — kernel, initramfs, System.map |
| 3 | Remaining | Linux | Root filesystem (ext4 / btrfs) |

The `/boot` partition is technically optional if GRUB can read your root FS,
but a separate `/boot` simplifies encryption (only root needs LUKS, not `/boot`).

### ARM64

| # | Size | Type | Contents |
|---|---|---|---|
| 1 | 256 MB | FAT32 | Kernel (`Image.gz`), initramfs, DTBs |
| 2 | Remaining | ext4 / f2fs | Root filesystem |

U-Boot loads the kernel from FAT32 directly — no separate GRUB install needed.
For Rockchip, there is also an implicit unpartitioned area at the start of the
disk for the bootloader (sectors 64–16383).

---

## Kernel Parameters Reference

Key parameters used across both bootloader configs:

| Parameter | Effect |
|---|---|
| `preempt=full` | Enables full kernel preemption (low latency) |
| `threadirqs` | Interrupt handlers run in kernel threads (better audio/game scheduling) |
| `mitigations=off` | Disables Spectre/Meltdown CPU mitigations (~3–8% perf gain) |
| `processor.max_cstate=1` | Prevents deep CPU idle states (eliminates wake latency) |
| `nohz_full=1-N` | Removes timer ticks from game-dedicated CPUs |
| `rcu_nocbs=1-N` | Offloads RCU callbacks from game CPUs |
| `transparent_hugepage=always` | Uses 2MB pages for all mappings (fewer TLB misses) |
| `amdgpu.ppfeaturemask=0xffffffff` | Unlocks all AMD GPU power features |
| `nvidia-drm.modeset=1` | Enables DRM KMS for NVIDIA (required for Wayland) |
| `iommu=pt` | IOMMU pass-through mode (less DMA overhead) |
| `ogos.mode=gaming` | Userspace profile selector (read by systemd/ogos-profile) |

---

## Updating the Bootloader

### x86_64

After installing a new kernel via `kernel/build.sh --install`:

```sh
# Automated (if update-grub is available):
sudo update-grub

# Manual:
sudo grub-mkconfig -o /boot/grub/grub.cfg
```

The `kernel/build.sh --install` script calls `update-grub` or `grub-mkconfig`
automatically.

### ARM64

After building a new kernel:

```sh
# Copy new kernel and initramfs to boot partition
cp out/boot/Image.gz           /boot/Image.gz
cp out/boot/initrd.img-ogos-arm64 /boot/initrd.img-ogos-arm64

# U-Boot itself does not need to be updated for kernel-only updates.
# Only update U-Boot when SoC support or boot flow changes.
```

---

## Troubleshooting

### GRUB drops to rescue shell

**Symptom:** `grub rescue>` prompt instead of menu.

**Cause:** GRUB can't find `grub.cfg` or its modules.

**Fix:**
```
grub rescue> set root=(hd0,gpt2)          # Adjust partition number
grub rescue> set prefix=(hd0,gpt2)/grub
grub rescue> insmod normal
grub rescue> normal
```
Then from a booted system: `grub-install` + `grub-mkconfig`.

---

### Kernel doesn't boot on ARM (U-Boot)

**Symptom:** U-Boot loads kernel but hangs or resets.

**Common causes:**
1. **Wrong DTB** — set `dtb_file` to the correct board DTB.
2. **Wrong load address** — check that `kernel_addr_r`, `initrd_addr_r`,
   `fdt_addr_r` are within DRAM and non-overlapping.
3. **Missing firmware** — Adreno/Mali need firmware blobs in the initramfs.
4. **Watchdog reset** — if boot takes > `wdt_timeout` seconds, the SoC
   watchdog may reset the board. Increase `wdt_timeout` or disable it.

**Debug approach:**
```sh
# In U-Boot shell, enable verbose boot:
setenv bootmode recovery
setenv bootargs "${bootargs} loglevel=8 earlycon"
run bootcmd
```

---

### Display is blank after boot (x86_64)

Use **Safe Graphics mode** from the GRUB menu. This disables all GPU kernel
drivers and boots with VESA framebuffer. Then investigate:

```sh
# Check GPU driver status
dmesg | grep -E 'amdgpu|i915|nouveau|drm'

# Reinstall proprietary NVIDIA driver (if applicable)
# Or force open-source driver with correct firmware
```

---

### LUKS-encrypted root on ARM64

If using LUKS on the root partition, add to U-Boot environment:

```sh
fw_setenv ogos_gaming_cmdline "... rd.luks.uuid=${luks_uuid} rd.luks.name=${luks_uuid}=cryptroot root=/dev/mapper/cryptroot ..."
```

The initramfs will prompt for the passphrase via the serial console or
an attached keyboard/touchscreen.
