---
name: Bug Report
about: Report a bug in OpenGame OS (build system, installer, or runtime)
title: "[BUG] "
labels: ["bug", "triage"]
assignees: ""
---

<!--
Thank you for taking the time to report a bug!
Please fill out as much of this template as possible. The more detail you
provide, the faster we can diagnose and fix the issue.

Before submitting, please:
  1. Search existing issues to avoid duplicates.
  2. Test with the latest release ISO / ARM image.
  3. Read HARDWARE.md to check if your hardware has known limitations.
-->

## Summary

<!-- A clear and concise description of the bug. One or two sentences. -->


## OpenGame OS Version

<!-- Which version/build date are you running? -->
- **ISO / Image date**: (e.g. 2024-01-15)
- **Version string**: (run `cat /etc/opengame-release` or check the grub menu)
- **Build type**: [ ] x86_64 ISO  [ ] ARM image — Target: ___________

## What Happened

<!-- Describe what went wrong. Include exact error messages if any. -->


## Steps to Reproduce

<!-- Step-by-step instructions to reproduce the bug reliably. -->

1. 
2. 
3. 

## Expected Behavior

<!-- What did you expect to happen instead? -->


## Actual Behavior

<!-- What actually happened? Include any error output. -->


## Environment

### System Hardware
<!-- Fill in your hardware details -->

| Component | Details |
|-----------|---------|
| CPU | (e.g. AMD Ryzen 7 5800X3D, Intel Core i7-13700K) |
| GPU | (e.g. AMD RX 6800 XT, NVIDIA RTX 3080, Intel Arc A770) |
| RAM | (e.g. 32 GB DDR4-3600) |
| Storage | (e.g. Samsung 970 EVO 1 TB NVMe, Kingston 240 GB SATA) |
| Motherboard | (e.g. ASUS ROG Strix B550-F, MSI MAG Z690 Tomahawk) |
| Wi-Fi / Network | (e.g. Intel AX210, Realtek RTL8822CE, Intel I225-V) |

### Boot Information
- **Boot mode**: [ ] UEFI  [ ] BIOS/Legacy
- **Secure Boot**: [ ] Enabled  [ ] Disabled
- **Partition scheme**: [ ] GPT  [ ] MBR

### For ARM Builds
- **Board**: (e.g. Raspberry Pi 4 Model B 8 GB)
- **SD Card / eMMC**: (brand, speed class, capacity)
- **U-Boot version** (if known):

## Category

<!-- Which area is the bug in? Check all that apply. -->
- [ ] Build system (`build-iso.sh`, `build-arm-image.sh`, `build-rootfs.sh`)
- [ ] Installer (`install.sh`)
- [ ] Partitioning (`gpt-layout.sh`, `mbr-layout.sh`)
- [ ] Boot / GRUB / U-Boot
- [ ] Kernel / drivers
- [ ] GPU / graphics (Mesa, AMDGPU, NVIDIA, Intel)
- [ ] Audio (PipeWire, ALSA)
- [ ] Display / Wayland / gamescope
- [ ] Gaming (Steam, Lutris, Wine/DXVK)
- [ ] Network / Bluetooth
- [ ] Input (controller, keyboard, mouse)
- [ ] Other: ___________

## Logs and Output

### For build failures: `make iso` / `make arm-image` output
<details>
<summary>Build log (click to expand)</summary>

```
Paste the full terminal output here.
You can capture it with: sudo make iso 2>&1 | tee /tmp/build.log
Then paste /tmp/build.log here.
```

</details>

### For installer failures: `/var/log/opengame-install.log`
<details>
<summary>Installer log (click to expand)</summary>

```
Paste /var/log/opengame-install.log here.
```

</details>

### For runtime issues: `journalctl` / `dmesg`
<details>
<summary>Journal / dmesg output (click to expand)</summary>

```
# For boot/driver issues:
sudo dmesg | grep -i "error\|fail\|warn" | head -50

# For service failures:
sudo journalctl -b -p err --no-pager | head -100

# For graphics issues:
sudo journalctl -b -u greetd -u gamescope --no-pager
```

</details>

### Hardware info
<details>
<summary>lspci / lsblk output (click to expand)</summary>

```
# Run: lspci -k && echo "---" && lsblk -f && echo "---" && free -h
Paste output here.
```

</details>

## Additional Context

<!-- Screenshots, photos of the screen, additional notes, things you've tried. -->


## Possible Fix

<!-- Optional: if you have an idea of what might be causing the issue or
     a potential fix, describe it here. -->
