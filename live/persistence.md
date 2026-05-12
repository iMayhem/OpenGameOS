# OpenGame OS Live — Persistence

> **Make your live USB remember your changes across reboots.**
> Install games, change settings, save files — and it's all there next time you boot.

---

## Table of Contents

1. [What is Persistence?](#what-is-persistence)
2. [How It Works Technically](#how-it-works-technically)
3. [Requirements](#requirements)
4. [Setting Up Persistence](#setting-up-persistence)
   - [Method A: Automatic Setup Script](#method-a-automatic-setup-script)
   - [Method B: Manual Setup with fdisk](#method-b-manual-setup-with-fdisk)
5. [Verifying Persistence Works](#verifying-persistence-works)
6. [Managing Persistence Storage](#managing-persistence-storage)
7. [Selective Persistence](#selective-persistence)
8. [Encrypted Persistence](#encrypted-persistence)
9. [Troubleshooting](#troubleshooting)

---

## What is Persistence?

By default, the OpenGame OS live session stores all changes in RAM. When you reboot, everything resets to the original state from the squashfs image.

**Persistence** is an opt-in feature that gives you a real storage layer on top of the live filesystem. With persistence enabled:

| Without Persistence | With Persistence |
|---|---|
| Games installed → lost on reboot | Games installed → **saved** ✅ |
| Settings changed → lost on reboot | Settings changed → **saved** ✅ |
| Files saved to home → lost on reboot | Files in `/home/gamer` → **saved** ✅ |
| Packages installed → lost on reboot | Packages installed → **saved** ✅ |
| Wi-Fi passwords → lost on reboot | Wi-Fi passwords → **saved** ✅ |

Essentially, a persistence-enabled live USB behaves like an installed OS — but it still boots from the squashfs on the USB, meaning you can still boot it on any compatible machine.

---

## How It Works Technically

### The Four-Layer Stack (with persistence)

```
/dev/null/persistence-stack.txt#L1-18
┌──────────────────────────────────────────────┐
│            Your Live Session                 │
│  Files, settings, installed packages         │
├──────────────────────────────────────────────┤
│                 OverlayFS                    │  merged view = your /
├──────────────────────┬───────────────────────┤
│  Upper layer         │   Lower layers        │
│  Persistence ext4    │   SquashFS (USB)      │
│  /dev/sdX3 or file   │   Read-only base      │
│  Changes go here     │   The original OS     │
└──────────────────────┴───────────────────────┘
```

### What `live-boot` Does

When `live-boot` detects a partition (or file) with the label `persistence` and a valid `/persistence.conf`, it adds it as the **upper** (writable) layer in the overlayfs mount. Instead of a tmpfs that disappears on reboot, real storage is used.

The detection logic in `live-boot`:
1. Scans all available block devices at boot
2. Looks for partitions labelled `persistence` (or files named `persistence` on the USB)
3. Checks for `/persistence.conf` inside that partition
4. Mounts it as the overlayfs upper layer

### The `persistence.conf` File

This file tells `live-boot` what directories to persist and how:

```/dev/null/persistence.conf#L1-5
# Persist the entire root filesystem
/ union

# Alternative: persist only /home
# /home union
```

The `union` keyword means "merge this with the squashfs lower layer using overlayfs". Without `union`, it would be a bind mount (replace entirely), which is rarely what you want.

---

## Requirements

- Your USB drive must be **large enough** for both the ISO and the persistence partition
  - ISO occupies typically 2–4 GB
  - Persistence: recommend at least **8 GB** for a usable system (16+ GB for gaming)
- You need a Linux machine (or a live OpenGame OS session!) to repartition the drive
- The `fdisk`, `mkfs.ext4`, and `e2label` tools (available in any Debian/Ubuntu system)

**Minimum USB size for persistence:** 16 GB (8 GB ISO + 8 GB persistence)
**Recommended:** 32 GB or 64 GB

---

## Setting Up Persistence

### Method A: Automatic Setup Script

The easiest way. Run this **from the live OpenGame OS session** or from another Linux machine after writing the ISO to USB.

**⚠️ Replace `/dev/sdX` with your actual USB device. Use `lsblk` to confirm.**

```/dev/null/setup-persistence.sh#L1-80
#!/bin/bash
# OpenGame OS Persistence Setup Script
# Run as root on a machine where the USB is plugged in (but NOT booted from it)

set -euo pipefail

DEVICE="${1:-}"
if [[ -z "${DEVICE}" ]]; then
  echo "Usage: sudo $0 /dev/sdX"
  echo ""
  echo "Available drives:"
  lsblk -d -o NAME,SIZE,MODEL | grep -v loop
  exit 1
fi

# Safety check
if [[ "$(realpath "${DEVICE}")" == "$(realpath /dev/$(lsblk -no pkname /proc/1/fd/0 2>/dev/null || true))" ]]; then
  echo "ERROR: ${DEVICE} appears to be your boot device. Refusing."
  exit 1
fi

echo "Setting up persistence on ${DEVICE}..."
echo "WARNING: This will add a new partition to ${DEVICE}."
echo "The ISO data already on the drive will NOT be touched."
read -p "Continue? (yes/no): " confirm
[[ "${confirm}" == "yes" ]] || exit 0

# Find the last sector in use
LAST_SECTOR=$(parted -s "${DEVICE}" unit s print | awk '/^ [0-9]/ {print $3}' | tr -d 's' | sort -n | tail -1)
START_SECTOR=$(( LAST_SECTOR + 2048 ))

echo "Creating persistence partition starting at sector ${START_SECTOR}..."
parted -s "${DEVICE}" mkpart primary ext4 "${START_SECTOR}s" 100%

# Find the new partition
PART_NUM=$(parted -s "${DEVICE}" print | awk '/^ [0-9]/ {print $1}' | sort -n | tail -1)
PART_DEV="${DEVICE}${PART_NUM}"

echo "Formatting ${PART_DEV} as ext4..."
mkfs.ext4 -F -L "persistence" "${PART_DEV}"

echo "Mounting and writing persistence.conf..."
TMP_MNT=$(mktemp -d)
mount "${PART_DEV}" "${TMP_MNT}"
echo "/ union" > "${TMP_MNT}/persistence.conf"
umount "${TMP_MNT}"
rmdir "${TMP_MNT}"

echo ""
echo "✅ Persistence partition created successfully!"
echo "   Device   : ${PART_DEV}"
echo "   Label    : persistence"
echo "   Config   : / union"
echo ""
echo "Reboot from the USB — changes will now persist across reboots."
```

Save this as `setup-persistence.sh` and run it:

```/dev/null/run-setup.sh#L1-4
chmod +x setup-persistence.sh
sudo ./setup-persistence.sh /dev/sdX
```

---

### Method B: Manual Setup with fdisk

If you prefer to do it step-by-step and understand exactly what's happening.

#### Step 1: Identify your USB drive

```/dev/null/step1-identify.sh#L1-8
# List all block devices with sizes
lsblk

# Look for your USB drive — e.g.:
# sdb      8:16   1  32G  0 disk
# ├─sdb1   8:17   1   3G  0 part  ← ISO partition 1 (El Torito / hybrid)
# ├─sdb2   8:18   1  10M  0 part  ← ISO partition 2 (EFI partition)
# └─sdb3   8:19   1   0B  0 part  ← Free space (we'll add here)
```

Confirm the device is your USB, not your hard drive:
```/dev/null/step1b-confirm.sh#L1-4
# Check the size and model
lsblk -o NAME,SIZE,MODEL,TRAN /dev/sdX

# TRAN should say "usb"
```

#### Step 2: View the current partition table

```/dev/null/step2-view.sh#L1-6
sudo fdisk -l /dev/sdX

# You'll see something like:
# Device     Boot Start     End Sectors  Size Id Type
# /dev/sdb1  *        0 7340031 7340032  3.5G  0 Empty
# /dev/sdb2         300    8491    8192    4M ef EFI (FAT-12/16/32)
```

Note the **End** sector of the last partition. Your new partition starts just after it.

#### Step 3: Create the persistence partition with fdisk

```/dev/null/step3-fdisk.sh#L1-22
sudo fdisk /dev/sdX

# Inside fdisk, type these commands:
#
# n          ← new partition
# p          ← primary
# <Enter>    ← accept next available partition number
# <Enter>    ← accept default start sector (right after last partition)
# <Enter>    ← accept default end sector (use all remaining space)
#            ← OR type +16G to create a 16 GB partition
# w          ← write and exit
```

#### Step 4: Format the new partition as ext4

```/dev/null/step4-format.sh#L1-8
# Format as ext4 (replace sdbN with your actual partition, e.g. sdb3)
sudo mkfs.ext4 -F /dev/sdXN

# Set the volume label to "persistence" (live-boot requires this exact label)
sudo e2label /dev/sdXN persistence

# Verify
sudo e2label /dev/sdXN
# Should print: persistence
```

#### Step 5: Create `persistence.conf`

```/dev/null/step5-conf.sh#L1-12
# Mount the new partition
sudo mkdir -p /mnt/persistence
sudo mount /dev/sdXN /mnt/persistence

# Write the persistence configuration
echo "/ union" | sudo tee /mnt/persistence/persistence.conf

# Verify
cat /mnt/persistence/persistence.conf
# Should show: / union

# Unmount
sudo umount /mnt/persistence
```

#### Step 6: Sync and eject

```/dev/null/step6-sync.sh#L1-5
sync
sudo eject /dev/sdX
```

Your USB drive is now ready. The next time you boot from it, `live-boot` will detect the persistence partition and use it automatically. **No changes to the GRUB config are needed.**

---

## Verifying Persistence Works

After setting up the persistence partition and rebooting:

```/dev/null/verify-persistence.sh#L1-20
# Check that live-boot found and mounted the persistence partition
dmesg | grep -i persistence

# Expected output includes lines like:
# [  3.1234] live-boot: Persistence found on /dev/sdb3
# [  3.2345] live-boot: Mounting persistence: / union

# Check what's mounted as /
mount | grep overlay

# Expected output:
# overlay on / type overlay (rw,lowerdir=...,upperdir=...,workdir=...)
# The upperdir should point to the persistence partition, not a tmpfs

# Confirm the persistence partition is mounted
lsblk | grep -i persist
df -h | grep persist

# Quick test: create a file and reboot
echo "persistence test $(date)" > ~/test-persistence.txt
cat ~/test-persistence.txt
# Reboot, then: cat ~/test-persistence.txt — it should still be there
```

---

## Managing Persistence Storage

### Check how much space you've used

```/dev/null/check-space.sh#L1-8
# From inside the live session
df -h /

# Check the persistence partition directly
lsblk -o NAME,SIZE,FSUSED,FSUSE%,LABEL | grep persistence

# Or mount it and check
sudo du -sh /run/live/persistence/
```

### Clear all persistent data (factory reset the live USB)

```/dev/null/factory-reset.sh#L1-12
# WARNING: This deletes ALL your saved changes.
# Run from another machine (not booted from the USB being reset)

# Option 1: Format the persistence partition (fastest)
sudo mkfs.ext4 -F -L persistence /dev/sdXN
sudo mount /dev/sdXN /mnt/tmp
echo "/ union" | sudo tee /mnt/tmp/persistence.conf
sudo umount /mnt/tmp

# Option 2: Just delete files but keep the partition
sudo mount /dev/sdXN /mnt/tmp
sudo rm -rf /mnt/tmp/*
echo "/ union" | sudo tee /mnt/tmp/persistence.conf
sudo umount /mnt/tmp
```

### Backup your persistence data

```/dev/null/backup-persistence.sh#L1-10
# Back up the persistence partition to a .tar.gz
# Run from a machine with the USB plugged in (not booted from it)
sudo mount /dev/sdXN /mnt/persist-backup
sudo tar -czf ~/ogos-persistence-backup-$(date +%Y%m%d).tar.gz \
  -C /mnt/persist-backup \
  --exclude='./upper/proc' \
  --exclude='./upper/sys' \
  --exclude='./upper/dev' \
  .
sudo umount /mnt/persist-backup
```

### Restore a backup

```/dev/null/restore-persistence.sh#L1-8
sudo mkfs.ext4 -F -L persistence /dev/sdXN
sudo mount /dev/sdXN /mnt/persist-restore
sudo tar -xzf ~/ogos-persistence-backup-YYYYMMDD.tar.gz \
  -C /mnt/persist-restore
sudo umount /mnt/persist-restore
```

---

## Selective Persistence

Instead of persisting the entire root (`/ union`), you can choose to persist only specific directories. This is useful if you want a read-only system but writable home directory.

### Persist only `/home`

```/dev/null/home-only.conf#L1-4
# /persistence.conf on your persistence partition
/home union
```

Changes to system files (installed packages, `/etc`, `/opt`) are **not** saved. Only your home directory is persistent.

### Persist home and custom data directory

```/dev/null/custom-persist.conf#L1-6
# /persistence.conf on your persistence partition
/home union
/opt/ogos-launcher union
/etc/NetworkManager/system-connections union
```

### Persist everything except a few directories

To exclude specific paths from persistence, you need to control what `live-boot` sees. The most practical approach is `/ union` plus periodic cleanup of paths you don't want:

```/dev/null/exclude-script.sh#L1-10
#!/bin/bash
# Cleanup script — run at shutdown via systemd to prune unwanted paths
# /etc/systemd/system/ogos-persist-cleanup.service

rm -rf /var/cache/apt/archives/*.deb   2>/dev/null || true
rm -rf /tmp/*                           2>/dev/null || true
rm -rf /var/log/*.log                   2>/dev/null || true
journalctl --vacuum-size=50M            2>/dev/null || true
```

---

## Encrypted Persistence

For a persistent USB you carry around, encryption is strongly recommended. `live-boot` supports LUKS-encrypted persistence partitions.

### Setting up encrypted persistence

```/dev/null/encrypted-persistence.sh#L1-40
#!/bin/bash
# Set up an encrypted persistence partition
# Run from a live Linux environment or another Linux machine

DEVICE="/dev/sdXN"   # Replace with your partition

# Step 1: Format with LUKS
sudo cryptsetup luksFormat \
  --type luks2 \
  --cipher aes-xts-plain64 \
  --key-size 512 \
  --hash sha256 \
  "${DEVICE}"
# Enter a strong passphrase when prompted

# Step 2: Open the LUKS container
sudo cryptsetup luksOpen "${DEVICE}" ogos-persist

# Step 3: Format the opened container as ext4
sudo mkfs.ext4 -F -L persistence /dev/mapper/ogos-persist

# Step 4: Write persistence.conf
sudo mkdir -p /mnt/epersist
sudo mount /dev/mapper/ogos-persist /mnt/epersist
echo "/ union" | sudo tee /mnt/epersist/persistence.conf
sudo umount /mnt/epersist

# Step 5: Close the LUKS container
sudo cryptsetup luksClose ogos-persist

echo ""
echo "Encrypted persistence partition ready."
echo "At boot, live-boot will prompt for your passphrase."
```

### Booting with encrypted persistence

When `live-boot` detects an encrypted persistence partition, it prompts you for the passphrase at boot time before the graphical session starts. No additional kernel parameters are needed — `live-boot` handles LUKS detection automatically.

---

## Troubleshooting

### "Persistence not found" — changes lost after reboot

Check the following in order:

**1. Is the partition label exactly `persistence`?**
```/dev/null/check-label.sh#L1-4
sudo blkid /dev/sdXN
# Look for: LABEL="persistence"
# If wrong: sudo e2label /dev/sdXN persistence
```

**2. Does `/persistence.conf` exist?**
```/dev/null/check-conf.sh#L1-6
sudo mount /dev/sdXN /mnt/check
cat /mnt/check/persistence.conf
# Should show: / union
sudo umount /mnt/check
```

**3. Is the filesystem readable?**
```/dev/null/check-fs.sh#L1-4
sudo fsck.ext4 -n /dev/sdXN
# -n means read-only check, no modifications
```

**4. Check live-boot logs from the booted session**
```/dev/null/check-boot-logs.sh#L1-4
dmesg | grep -i live
journalctl -b | grep -i persistence
```

---

### Persistence partition fills up

```/dev/null/cleanup-space.sh#L1-16
# Check usage
df -h /

# Find the biggest space consumers
sudo du -sh /* 2>/dev/null | sort -h | tail -20

# Clean apt cache (safe to delete)
sudo apt-get clean
sudo apt-get autoremove

# Clean journal logs
sudo journalctl --vacuum-size=50M

# Clean pip cache
pip3 cache purge 2>/dev/null || true
```

If the partition is too small, the only solution is to resize it. Back up your data, delete the partition, create a larger one, and restore.

---

### Persistence works but is very slow

The persistence partition performance depends entirely on your USB drive's write speed. Cheap USB 2.0 drives have write speeds of 5–10 MB/s, which feels sluggish when installing packages or writing large files.

**Solutions:**
- Use a **USB 3.0 drive** with rated write speeds above 30 MB/s
- Use a **high-endurance** USB drive (Samsung FIT, SanDisk Ultra Fit)
- Or consider installing OpenGame OS to a real SSD instead

---

### Overlayfs errors in `dmesg`

If you see errors like `overlayfs: failed to lock dir` or `overlayfs: unrecognized mount option`, the persistence partition may have been left in an inconsistent state from an unclean shutdown.

```/dev/null/fix-overlayfs.sh#L1-8
# Boot without persistence (hold SHIFT at GRUB, edit the boot entry, remove
# the "persistence" word from the cmdline if present, or rename persistence.conf)

# Then run fsck from the live session
sudo umount /dev/sdXN 2>/dev/null || true
sudo fsck.ext4 -y /dev/sdXN

# Remount and check persistence.conf is still intact
```

---

*See also: [README.md](./README.md) — Live boot overview and system requirements*
