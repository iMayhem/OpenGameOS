# OpenGame OS — Live Mode Guide

Run OpenGame OS directly from a USB drive without installing anything.  
Try it, test your hardware, and install only when you're ready.

---

## Table of Contents

1. [What is Live Mode?](#what-is-live-mode)
2. [System Requirements](#system-requirements)
3. [Writing to USB](#writing-to-usb)
4. [Boot Options](#boot-options)
5. [Persistence — Saving Changes](#persistence--saving-changes)
6. [Installing to Disk](#installing-to-disk)
7. [Files in This Directory](#files-in-this-directory)
8. [Troubleshooting](#troubleshooting)

---

## What is Live Mode?

Live mode lets you run a complete OpenGame OS environment directly from a USB
drive — no installation required, and nothing is written to your hard drive.

**What you can do in live mode:**

- **Test hardware compatibility** — GPU drivers, audio, controllers, WiFi, and
  Bluetooth all load exactly as they would on an installed system. If your
  controller works in live mode, it works after installing.
- **Try the launcher** — Experience the full gaming launcher, browse your
  library (Steam, Lutris, etc.), and test the UI before committing.
- **Run games** — You can play games directly from the live session. Game saves
  live in RAM only (unless you enable persistence — see below).
- **Recover a broken install** — Boot the live USB on a machine with a broken
  OpenGame OS install and use it as a recovery environment.
- **Install to disk** — When you're happy, click *Install to Disk* or press
  **F4** to start the graphical installer.

**What live mode is NOT:**

- It is not persistent by default. Changes (settings, installed packages, game
  downloads) are lost on reboot unless you use a persistence partition.
- It is not as fast as an installed system — everything runs from USB, which
  is slower than a SSD.
- It does not write anything to your hard drive (unless you explicitly run the
  installer or mount a partition yourself).

---

## System Requirements

| Component    | Minimum                  | Recommended               |
|--------------|--------------------------|---------------------------|
| **RAM**      | 2 GB                     | 4 GB+ (8 GB for gaming)   |
| **USB Drive**| 8 GB                     | 16 GB+ (32 GB with games) |
| **USB Speed**| USB 2.0 (slow but works) | USB 3.0+ (strongly recommended) |
| **CPU**      | Any x86_64               | 4+ cores, 2 GHz+          |
| **GPU**      | Any with Mesa / NVIDIA   | Dedicated GPU (AMD or NVIDIA) |
| **Display**  | 720p                     | 1080p or higher           |
| **BIOS**     | Legacy BIOS or UEFI      | UEFI with Secure Boot off |

> **Note on RAM:** The live system keeps the entire compressed filesystem
> (SquashFS) in RAM. 2 GB is the absolute minimum; with less than 4 GB you will
> not be able to run modern games in live mode. More RAM = better performance.

> **Note on USB speed:** On a USB 2.0 drive, boot takes 2–4 minutes and
> everything feels sluggish. USB 3.0 cuts boot time to under 60 seconds and
> makes the system feel much more responsive.

---

## Writing to USB

### Option A — Linux (recommended): `write-to-usb.sh`

The safest and easiest way on Linux. The script validates the device,
warns you before erasing anything, writes the ISO, verifies it, and
optionally adds a persistence partition in one go.

```bash
# 1. Build the ISO (if you haven't already)
cd build/
sudo ./build-iso.sh

# 2. Write to USB (auto-detects the latest ISO)
cd ../live/
sudo ./write-to-usb.sh

# Or specify both paths explicitly:
sudo ./write-to-usb.sh ../build/output/opengame-os-live-YYYYMMDD.iso /dev/sdb
```

The script will:
1. Find the latest ISO in `build/output/`
2. List all removable USB drives with sizes and model names
3. Ask you to type the device path to confirm (prevents accidents)
4. Unmount any partitions on that device
5. Write with `dd bs=4M conv=fsync status=progress`
6. Run `sync` to flush kernel buffers
7. Verify the write (first 512 bytes + mid-image spot check)
8. Ask if you want to add persistence

### Option B — Linux: raw `dd`

If you prefer to run `dd` yourself:

```bash
# Find your USB device
lsblk -o NAME,SIZE,MODEL,TRAN | grep usb

# Unmount any partitions (replace sdX with your device)
sudo umount /dev/sdX?

# Write the ISO
sudo dd \
    if=opengame-os-live-YYYYMMDD.iso \
    of=/dev/sdX \
    bs=4M \
    conv=fsync \
    status=progress

# Flush buffers
sync
```

> **Warning:** Double-check your device path. `dd` will happily overwrite
> your hard drive if you specify the wrong device. Use `lsblk` first.

### Option C — Windows: Rufus

1. Download [Rufus](https://rufus.ie) (free, open source)
2. Insert your USB drive
3. Open Rufus and select the OpenGame OS ISO
4. Partition scheme: **GPT** (for UEFI) or **MBR** (for legacy BIOS)
5. Click **Start** → select **Write in DD Image mode** when prompted
6. Wait for completion

> **Important:** When Rufus asks "Write in ISO Image mode or DD Image mode?",
> always choose **DD Image mode**. ISO mode will produce a non-bootable drive.

### Option D — Windows: balenaEtcher

1. Download [balenaEtcher](https://etcher.balena.io) (free)
2. Click **Flash from file** → select the ISO
3. Click **Select target** → choose your USB drive
4. Click **Flash!**
5. Wait for the write and built-in verification to complete

balenaEtcher always writes in raw mode — no mode selection needed.

### Option E — macOS: `dd`

```bash
# Find your USB device (look for /dev/diskN where N > 0)
diskutil list

# Unmount the disk (but don't eject it)
diskutil unmountDisk /dev/diskN

# Write the ISO (use rdiskN for raw access — much faster)
sudo dd \
    if=opengame-os-live-YYYYMMDD.iso \
    of=/dev/rdiskN \
    bs=4m

# Eject when done
diskutil eject /dev/diskN
```

> macOS `dd` does not show progress by default. Send `SIGINFO` to see
> progress: press **Ctrl+T** while `dd` is running.

---

## Boot Options

When you boot from the USB drive, GRUB presents the following menu:

### 1. Try OpenGame OS Live
**The default option.** Boots into a full live session with no persistence.
Changes are stored in RAM only and are lost on reboot.

- Best for: trying the OS, hardware testing, quick demos
- Kernel params: `boot=live quiet splash`

### 2. Try OpenGame OS Live with Persistence
Boots into a live session that reads and writes to the persistence partition
(if one was created with `create-persistence.sh`). Changes survive reboots.

- Best for: using OpenGame OS regularly from USB
- Kernel params: `boot=live persistence quiet splash`
- Requires: a persistence partition labelled `persistence` (see below)

### 3. Install to Disk
Boots a minimal live session and immediately launches the graphical installer.
The gaming launcher does not start — you go straight to setup.

- Best for: installing OpenGame OS to your hard drive
- Kernel params: `boot=live ogos-installer quiet splash`

### 4. Safe Graphics Mode
Boots the live session with the `nomodeset` kernel parameter. This disables
kernel mode-setting and falls back to a generic VESA/VGA driver.

Use this if:
- The screen goes black after GRUB
- You get graphical corruption or a frozen desktop
- Your GPU is not supported by the standard Mesa / NVIDIA driver

- Kernel params: `boot=live nomodeset`

### 5. Live Recovery Shell
Boots to a minimal shell environment without starting the display server.
Useful for troubleshooting a broken live or installed system.

- Kernel params: `boot=live live-recovery`

### 6. Boot from Hard Drive
Chains to the bootloader on your internal hard drive. Use this if you
accidentally booted from USB but want to boot your installed OS.

---

## Persistence — Saving Changes

### What is persistence?

By default, live mode stores all changes in RAM. When you reboot, everything
goes back to the original state from the USB. Persistence works around this by
union-mounting a writable ext4 partition over the read-only SquashFS image.

With persistence enabled:

- **Game saves** are written to the persistence partition
- **Installed packages** (`apt install ...`) survive reboots
- **Steam library and downloads** are preserved (space permitting)
- **WiFi passwords** are remembered
- **System settings** (display resolution, audio, etc.) are saved
- **SSH keys and user files** persist

Without persistence:

- Every reboot starts from a clean slate
- RAM usage is slightly higher (overlay is in memory)
- Nothing can corrupt your USB drive's data

### Setting up persistence

**After** writing the ISO to USB, run:

```bash
# Use all remaining free space on the USB drive
sudo ./create-persistence.sh /dev/sdX

# Or specify a size (e.g. 8 GiB)
sudo ./create-persistence.sh /dev/sdX 8
```

The script will:
1. Validate that `/dev/sdX` is a removable device
2. Show the current partition table
3. Ask for confirmation (you type the device path)
4. Create a new GPT partition in the remaining space
5. Format it as ext4 with the label `persistence`
6. Mount it and write `/persistence.conf` containing `/ union`

**Then** reboot and choose **"Try OpenGame OS Live with Persistence"** from GRUB.

### What gets saved — technical details

`live-boot` uses an OverlayFS union mount:

```
/  (read-write)
├── lower:  SquashFS from USB (read-only, the OS image)
└── upper:  ext4 persistence partition (read-write, your changes)
```

The `/ union` line in `persistence.conf` means the entire root filesystem is
overlaid. This is the most flexible option. You can change it to persist only
specific directories:

```
# /persistence.conf — only persist home and system configs
/home union
/etc union
```

### Limitations

| Limitation | Details |
|---|---|
| **Tied to the USB drive** | Persistence data lives on that specific USB. Switching drives = starting fresh. |
| **Space constrained** | The persistence partition is fixed in size at creation. If you install large packages and fill it up, apt will fail. |
| **Not a replacement for install** | Package management (especially kernel updates) is less reliable in persistence mode than on a proper install. |
| **OverlayFS quirks** | Some applications (databases, containers) don't work well with OverlayFS. |

### Clearing persistence

To start fresh without recreating the USB drive:

```bash
# Boot WITHOUT persistence (use the plain "Try OpenGame OS Live" option)
# Then from a terminal:

# Mount the persistence partition
sudo mount /dev/sdXN /mnt

# See what's taking space
du -sh /mnt/*

# Wipe and recreate it
sudo umount /mnt
sudo mkfs.ext4 -L persistence /dev/sdXN
sudo mount /dev/sdXN /mnt
echo "/ union" | sudo tee /mnt/persistence.conf
sudo umount /mnt
```

---

## Installing to Disk

When you're ready to make OpenGame OS your permanent system:

### Method 1: GRUB menu

Select **"Install to Disk"** from the GRUB boot menu. The system boots a minimal
live session and launches the graphical installer directly.

### Method 2: From the live session

Once booted into live mode:

- Press **F4** anywhere in the launcher
- Click the **Install to Disk** button in the top-right corner of the launcher
- Open a terminal and run: `ogos-install`

### What the installer does

The graphical installer (`/opt/ogos-installer/graphical-installer.py`) walks
you through:

1. **Language and locale** — keyboard layout, timezone, display language
2. **Disk selection** — choose which drive to install to
   - Full disk install (recommended for most users)
   - Manual partitioning (advanced)
   - Dual-boot alongside Windows or another Linux
3. **User setup** — username, password, hostname
4. **Optional components** — Steam, Lutris, RetroArch, NVIDIA drivers
5. **Confirmation screen** — review all choices before any changes are made
6. **Installation** — debootstrap + package install + bootloader setup
7. **Completion** — prompts you to remove the USB and reboot

The installer does **not** begin modifying your disk until you confirm on the
final review screen.

### After installation

1. Remove the USB drive when prompted
2. Reboot — OpenGame OS boots from your hard drive
3. First boot runs a brief hardware detection pass
4. Log in and enjoy native-speed gaming

---

## Files in This Directory

| File | Description |
|---|---|
| `ogos-live-setup.sh` | First-boot setup script — CPU governor, welcome message, user environment, launcher config |
| `ogos-live.service` | systemd unit that triggers `ogos-live-setup.sh` on live boot |
| `create-persistence.sh` | Creates a persistence partition on an existing OpenGame OS USB drive |
| `write-to-usb.sh` | Safely writes the ISO to a USB drive with verification |
| `README.md` | This file |

### Installation paths (inside the live image)

| Source file | Installed to |
|---|---|
| `ogos-live-setup.sh` | `/opt/ogos-services/live/ogos-live-setup.sh` |
| `ogos-live.service` | `/etc/systemd/system/ogos-live.service` |

Both are installed during the ISO build by `build/build-iso.sh`.

`write-to-usb.sh` and `create-persistence.sh` are **host tools** — run them on
your regular Linux system (not inside the live session).

---

## Troubleshooting

### Black screen after GRUB

**Symptom:** The GRUB menu appears, you select an option, and the screen goes
black (sometimes with a blinking cursor).

**Cause:** The kernel mode-setting driver for your GPU failed to initialise.
Common on very old or very new GPUs, and some NVIDIA cards with Nouveau.

**Fix:**
1. Reboot and select **"Safe Graphics Mode"** from GRUB
2. Once booted, check which driver is in use: `glxinfo | grep renderer`
3. For NVIDIA GPUs: the proprietary driver may need to be installed after booting

### System won't boot from USB at all

**Symptom:** The computer ignores the USB and boots from the hard drive, or
you get a "No bootable device" error.

**Checklist:**
1. **Secure Boot** — Most common cause. Go to BIOS/UEFI settings and
   **disable Secure Boot**. Look under Security, Boot, or Advanced tabs.
2. **Boot order** — Set USB to boot before the hard drive in BIOS boot order.
3. **Fast Boot** — Disable "Fast Boot" or "Ultra Fast Boot" in BIOS — it can
   skip USB detection entirely.
4. **USB port** — Try a different USB port. Some systems only boot from USB 2.0
   ports even if USB 3.0 is available.
5. **Re-write the ISO** — The USB write may have been incomplete. Re-run
   `write-to-usb.sh` and check for verification errors.
6. **UEFI vs Legacy** — Some systems need CSM/Legacy mode enabled. If you see
   the USB in the boot menu as "UEFI: ..." try the plain version (or vice versa).

### No WiFi in live mode

**Symptom:** WiFi adapter is not detected, or no networks appear in the network
manager.

**Workaround (short term):** Connect via Ethernet. This is the most reliable fix.

**Fixes:**
1. **Missing firmware** — Many WiFi cards need proprietary firmware blobs.
   Connect via Ethernet, then run: `sudo apt-get install firmware-linux-nonfree`
2. **Intel WiFi** — Install: `sudo apt-get install firmware-iwlwifi`
3. **Realtek / Broadcom** — Install: `sudo apt-get install firmware-realtek`
   or `sudo apt-get install firmware-brcm80211`
4. Check what the kernel says about your WiFi card:
   `dmesg | grep -i -E "wifi|wlan|802.11|firmware"`

> On an installed system these firmware packages are already included.
> Live mode uses the same packages but some hardware needs additional blobs.

### Running out of RAM / system feels slow

**Symptom:** Applications are laggy, games crash with out-of-memory errors,
the system swap is full.

**What's happening:** In live mode, every write to the filesystem goes to a
RAM overlay (tmpfs). Installing large packages or downloading games fills up
available RAM.

**Fixes:**
1. **Don't install large packages** in live mode — install after putting the
   OS on a real drive.
2. **Enable zram** (compressed RAM swap): `sudo systemctl enable --now zramswap`
3. **Close unused apps** to free memory: `free -h` to check, `htop` to find hogs
4. **Use persistence** — with a persistence partition, writes go to the USB
   drive instead of RAM, freeing up memory.
5. **Add more RAM** — if testing, 8 GB makes a noticeable difference.

### Controllers not detected

**Symptom:** Gamepad buttons are not recognised in games or the launcher.

**Checks:**
```bash
# List all input devices
ls /dev/input/by-id/ | grep -i -E "joystick|game|controller|xbox|ps[0-9]"

# Check if the kernel recognised the controller
dmesg | grep -i -E "xbox|playstation|hid|joystick|gamepad" | tail -20

# Test button inputs
sudo evtest /dev/input/eventN   # replace N with the event number
```

**Common fixes:**
- **Xbox controllers (USB):** Should work out of the box with `xpad`
- **Xbox controllers (Bluetooth):** May need `xpadneo` driver — install from
  a terminal after connecting via Ethernet
- **PS4/PS5 controllers:** Use USB or pair via Bluetooth; check
  `dmesg | grep Sony`
- **Nintendo Pro Controller:** Supported via `hid-nintendo`; pair via Bluetooth

### Audio not working

**Symptom:** No sound from speakers or headphones, or only one device appears.

**Checks:**
```bash
# Is PipeWire running?
systemctl --user status pipewire

# List available sinks
pactl list sinks short

# Set volume to 100% on the default sink
pactl set-sink-volume @DEFAULT_SINK@ 100%

# Unmute
pactl set-sink-mute @DEFAULT_SINK@ false
```

**Common fixes:**
- Run `alsamixer`, press **F6** to select your sound card, and un-mute (press **M**
  on muted channels shown with `MM`)
- HDMI audio: select the HDMI output explicitly in the audio settings
- Check `dmesg | grep snd` for driver errors

### Installer won't start

**Symptom:** You selected "Install to Disk" from GRUB but the installer window
never appeared, or it crashed.

**Check the log:**
```bash
cat /var/log/ogos-installer.log
journalctl -u ogos-live-setup --no-pager
```

**Manual launch:**
```bash
sudo python3 /opt/ogos-installer/graphical-installer.py
```

**Fallback (text-mode installer):**
```bash
sudo /opt/ogos-installer/cli-installer.sh
```

---

## Advanced: Kernel Command-Line Options

You can add these to any GRUB boot entry by pressing **e** to edit it:

| Parameter | Effect |
|---|---|
| `boot=live` | Required — activates live-boot |
| `persistence` | Activates persistence (requires a labelled partition) |
| `ogos-installer` | Launches graphical installer instead of gaming launcher |
| `live-recovery` | Boots to recovery shell, skips display server |
| `nomodeset` | Disables KMS, uses generic VESA driver |
| `quiet` | Suppresses most boot messages |
| `splash` | Shows boot splash screen |
| `debug` | Verbose output — useful for diagnosing boot failures |
| `noeject` | Don't prompt to remove USB on shutdown |
| `toram` | Copy entire SquashFS to RAM before boot (fast, needs 4+ GB RAM) |
| `ip=dhcp` | Request DHCP immediately on boot (for netboot / PXE) |

### Example: boot with persistence and debug output

In GRUB, press **e** on the "Try with Persistence" entry, and change:
```
boot=live persistence quiet splash
```
to:
```
boot=live persistence debug
```
Press **Ctrl+X** or **F10** to boot.

---

*OpenGame OS Live Mode — run, test, install.*
