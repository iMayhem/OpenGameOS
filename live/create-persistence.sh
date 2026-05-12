#!/usr/bin/env bash
# =============================================================================
#  OpenGame OS — USB Persistence Partition Creator
#  File: live/create-persistence.sh
#
#  Creates a persistence partition on an OpenGame OS USB drive so that
#  changes (settings, installed games, saved games, WiFi passwords, etc.)
#  survive reboots.
#
#  IMPORTANT:
#    Run this AFTER you have already written the ISO to the USB drive
#    (using write-to-usb.sh or Rufus / balenaEtcher).
#    This script only adds a NEW partition in the remaining free space —
#    it does NOT touch the existing ISO partitions.
#
#  Usage:
#    sudo ./create-persistence.sh /dev/sdX [SIZE_GB]
#
#  Arguments:
#    /dev/sdX   — the USB block device (e.g. /dev/sdb, /dev/sdc)
#    SIZE_GB    — size of the persistence partition in GiB (optional)
#                 default: use all remaining unpartitioned space
#
#  Examples:
#    sudo ./create-persistence.sh /dev/sdb          # use all free space
#    sudo ./create-persistence.sh /dev/sdb 4        # 4 GiB partition
#    sudo ./create-persistence.sh /dev/sdb 16       # 16 GiB partition
#
#  What it does:
#    1. Validates the device (removable, exists, not the system disk)
#    2. Shows the current partition table
#    3. Asks for confirmation
#    4. Creates a new GPT partition in the remaining space
#    5. Formats it as ext4 labelled "persistence"
#    6. Mounts it and writes /persistence.conf
#    7. Unmounts and reports success
#
#  After running this script, boot OpenGame OS with:
#    GRUB → "Try OpenGame OS Live with Persistence"
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# ---------------------------------------------------------------------------
# Colour helpers
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    CYAN='\033[0;36m'
    BOLD='\033[1m'
    DIM='\033[2m'
    RESET='\033[0m'
else
    RED='' GREEN='' YELLOW='' CYAN='' BOLD='' DIM='' RESET=''
fi

info()    { echo -e "${CYAN}[INFO]${RESET}  $*"; }
success() { echo -e "${GREEN}[OK]${RESET}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${RESET}  $*" >&2; }
error()   { echo -e "${RED}[ERROR]${RESET} $*" >&2; }
die()     { error "$*"; exit 1; }
banner()  { echo -e "\n${BOLD}$*${RESET}"; }

# ---------------------------------------------------------------------------
# Usage / help
# ---------------------------------------------------------------------------
usage() {
    cat << 'USAGE_EOF'

  OpenGame OS — Persistence Partition Creator
  ============================================

  Usage:
    sudo ./create-persistence.sh /dev/sdX [SIZE_GB]

  Arguments:
    /dev/sdX   Block device of the USB drive (e.g. /dev/sdb)
    SIZE_GB    Optional: partition size in GiB (default: all remaining space)

  Examples:
    sudo ./create-persistence.sh /dev/sdb
    sudo ./create-persistence.sh /dev/sdb 8

  Run this AFTER writing the OpenGame OS ISO to the USB drive.

USAGE_EOF
    exit 0
}

[[ "${1:-}" == "--help" ]] || [[ "${1:-}" == "-h" ]] && usage

# ---------------------------------------------------------------------------
# Root check
# ---------------------------------------------------------------------------
if [[ $EUID -ne 0 ]]; then
    die "This script must be run as root.\n  Try: sudo $0 $*"
fi

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
if [[ $# -lt 1 ]]; then
    error "No device specified."
    usage
fi

USB_DEV="$1"
SIZE_GB="${2:-}"   # empty = use all remaining space

# Strip trailing slash just in case the user typed /dev/sdb/
USB_DEV="${USB_DEV%/}"

# ---------------------------------------------------------------------------
# Dependency check
# ---------------------------------------------------------------------------
banner "Checking dependencies..."
REQUIRED_TOOLS=(sgdisk mkfs.ext4 lsblk partprobe findmnt mount umount)
for tool in "${REQUIRED_TOOLS[@]}"; do
    if ! command -v "${tool}" &>/dev/null; then
        die "Required tool not found: '${tool}'\n  Install with: sudo apt-get install gdisk e2fsprogs util-linux"
    fi
done
success "All required tools are present."

# ---------------------------------------------------------------------------
# Validate device
# ---------------------------------------------------------------------------
banner "Validating device: ${USB_DEV}"

# 1. Must exist as a block device
if [[ ! -b "${USB_DEV}" ]]; then
    die "Device '${USB_DEV}' does not exist or is not a block device.\n  Available block devices:\n$(lsblk -dpno NAME,SIZE,MODEL | grep -v loop || true)"
fi

# 2. Extract the short device name for /sys checks (e.g. "sdb" from "/dev/sdb")
DEV_NAME="$(basename "${USB_DEV}")"

# 3. Must be a removable device
REMOVABLE_PATH="/sys/block/${DEV_NAME}/removable"
if [[ -f "${REMOVABLE_PATH}" ]]; then
    REMOVABLE="$(cat "${REMOVABLE_PATH}")"
    if [[ "${REMOVABLE}" != "1" ]]; then
        warn "Device '${USB_DEV}' is NOT marked as removable in /sys."
        echo ""
        echo -e "  ${YELLOW}This may be a hard drive, not a USB stick.${RESET}"
        echo -e "  ${BOLD}Proceeding with a non-removable device is dangerous!${RESET}"
        echo ""
        read -r -p "  Are you absolutely sure this is a USB drive? Type YES to continue: " CONFIRM_REMOVABLE
        if [[ "${CONFIRM_REMOVABLE}" != "YES" ]]; then
            die "Aborted by user."
        fi
    else
        success "Device is removable (USB confirmed)."
    fi
else
    warn "/sys/block/${DEV_NAME}/removable not found — cannot verify removability."
fi

# 4. Must not be the system root disk
ROOT_DEV="$(findmnt -n -o SOURCE / 2>/dev/null | sed 's/[0-9]*$//' || echo '')"
if [[ -n "${ROOT_DEV}" ]] && [[ "${USB_DEV}" == "${ROOT_DEV}" ]]; then
    die "Device '${USB_DEV}' is the current system root disk!\n  This would destroy your operating system. Aborting."
fi

# 5. Must not be the currently booted live medium (same check from another angle)
LIVE_MEDIUM="$(findmnt -n -o SOURCE /run/live/medium 2>/dev/null || true)"
if [[ -n "${LIVE_MEDIUM}" ]]; then
    LIVE_DEV="$(echo "${LIVE_MEDIUM}" | sed 's/[0-9]*$//')"
    if [[ "${USB_DEV}" == "${LIVE_DEV}" ]]; then
        die "Device '${USB_DEV}' is the currently booted live medium!\n  Cannot modify a running live USB. Boot from a different device first."
    fi
fi

# 6. Validate SIZE_GB if provided
if [[ -n "${SIZE_GB}" ]]; then
    if ! [[ "${SIZE_GB}" =~ ^[0-9]+$ ]] || [[ "${SIZE_GB}" -lt 1 ]]; then
        die "Invalid SIZE_GB: '${SIZE_GB}'. Must be a positive integer (minimum 1)."
    fi
    SGDISK_END="+${SIZE_GB}G"
    info "Persistence partition size: ${SIZE_GB} GiB"
else
    SGDISK_END="0"   # sgdisk interprets 0 as "use all remaining space"
    info "Persistence partition size: all remaining free space"
fi

success "Device validation passed."

# ---------------------------------------------------------------------------
# Show current partition table
# ---------------------------------------------------------------------------
banner "Current partition table on ${USB_DEV}:"
echo ""
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT "${USB_DEV}" || true
echo ""
sgdisk --print "${USB_DEV}" 2>/dev/null || \
    fdisk -l "${USB_DEV}" 2>/dev/null || \
    true
echo ""

# Get device size for display
DEV_SIZE_BYTES="$(lsblk -bdn -o SIZE "${USB_DEV}" 2>/dev/null || echo 0)"
DEV_SIZE_GIB=$(( DEV_SIZE_BYTES / 1024 / 1024 / 1024 ))
info "Total device size: ~${DEV_SIZE_GIB} GiB"

# ---------------------------------------------------------------------------
# Safety confirmation
# ---------------------------------------------------------------------------
banner "Confirmation Required"
echo ""
echo -e "  ${BOLD}This will add a new partition to: ${RED}${USB_DEV}${RESET}"
echo -e "  ${DIM}Existing partitions will NOT be modified.${RESET}"
echo -e "  ${DIM}If sgdisk needs to convert MBR → GPT, it will do so safely.${RESET}"
echo ""
echo -e "  ${YELLOW}Important: Make sure all partitions on ${USB_DEV} are unmounted.${RESET}"
echo ""
read -r -p "  Type the device path to confirm (e.g. ${USB_DEV}): " USER_CONFIRM

if [[ "${USER_CONFIRM}" != "${USB_DEV}" ]]; then
    die "Confirmation mismatch — got '${USER_CONFIRM}', expected '${USB_DEV}'. Aborting."
fi

# ---------------------------------------------------------------------------
# Unmount any mounted partitions on this device
# ---------------------------------------------------------------------------
banner "Unmounting all partitions on ${USB_DEV}..."

# Find all partitions of this device and unmount them
while IFS= read -r part; do
    if [[ -z "${part}" ]]; then continue; fi
    if mountpoint -q "${part}" 2>/dev/null || findmnt -n "${part}" &>/dev/null; then
        info "Unmounting ${part}..."
        umount -l "${part}" 2>/dev/null || warn "Could not unmount ${part} — it may already be unmounted."
    fi
done < <(lsblk -lnpo NAME "${USB_DEV}" 2>/dev/null | tail -n +2 || true)

# Also check by mount point reference
for mount_point in $(findmnt -ln -o TARGET -S "${USB_DEV}" 2>/dev/null || true); do
    umount -l "${mount_point}" 2>/dev/null || true
done

success "Unmount phase complete."

# ---------------------------------------------------------------------------
# Create the persistence partition
# ---------------------------------------------------------------------------
banner "Creating persistence partition on ${USB_DEV}..."

# Determine the next available partition number
NEXT_PART_NUM="$(sgdisk --print "${USB_DEV}" 2>/dev/null \
    | grep "^Number\|^ *[0-9]" \
    | grep -v "^Number" \
    | awk '{print $1}' \
    | sort -n \
    | tail -1)"
NEXT_PART_NUM=$(( ${NEXT_PART_NUM:-0} + 1 ))
info "New partition will be number: ${NEXT_PART_NUM}"

# Create the partition
# -n PART:START:END — 0:0:SIZE means: auto number, first free sector, size
# -t PART:8300     — Linux filesystem type
# -c PART:"name"   — partition name label
info "Running sgdisk..."
sgdisk \
    -n "${NEXT_PART_NUM}:0:${SGDISK_END}" \
    -t "${NEXT_PART_NUM}:8300" \
    -c "${NEXT_PART_NUM}:persistence" \
    "${USB_DEV}"

success "Partition ${NEXT_PART_NUM} created."

# Force the kernel to re-read the partition table
info "Re-reading partition table..."
partprobe "${USB_DEV}" 2>/dev/null || true
sleep 2   # Give udev time to create device nodes

# Build the new partition device path
# Handles both /dev/sdbN and /dev/nvme0n1pN style names
if [[ "${USB_DEV}" =~ [0-9]$ ]]; then
    # Device name ends in a number (e.g. /dev/nvme0n1) — use 'p' separator
    NEW_PART="${USB_DEV}p${NEXT_PART_NUM}"
else
    NEW_PART="${USB_DEV}${NEXT_PART_NUM}"
fi

# Wait for the device node to appear (udev can be slow)
WAIT=0
while [[ ! -b "${NEW_PART}" ]]; do
    if [[ ${WAIT} -ge 15 ]]; then
        die "Partition device node '${NEW_PART}' did not appear after 15 seconds.\n  Try running: sudo partprobe ${USB_DEV}"
    fi
    info "Waiting for ${NEW_PART} to appear... (${WAIT}s)"
    sleep 1
    (( WAIT++ )) || true
done

success "Partition device node: ${NEW_PART}"

# ---------------------------------------------------------------------------
# Format as ext4 with label "persistence"
# ---------------------------------------------------------------------------
banner "Formatting ${NEW_PART} as ext4 (label: persistence)..."

mkfs.ext4 \
    -L persistence \
    -m 1 \
    -O dir_index,filetype,has_journal,sparse_super,uninit_bg \
    "${NEW_PART}"

success "Formatted ${NEW_PART} as ext4 with label 'persistence'."

# ---------------------------------------------------------------------------
# Mount it and write /persistence.conf
# ---------------------------------------------------------------------------
banner "Configuring persistence..."

MOUNT_POINT="$(mktemp -d /tmp/ogos-persistence-XXXXXX)"
mount "${NEW_PART}" "${MOUNT_POINT}"

# /persistence.conf tells live-boot which directories to union-mount
# "/ union" means the entire root filesystem is overlaid with persistence
cat > "${MOUNT_POINT}/persistence.conf" << 'CONF_EOF'
# OpenGame OS Persistence Configuration
# This file is read by live-boot at startup.
#
# Format: <path> <options>
#   / union      — overlay the entire root filesystem (all changes persist)
#
# Alternative: persist only specific directories:
#   /home union  — only home directory changes persist
#   /etc union   — only system config changes persist
#
# The default "/ union" gives the fullest experience: installed packages,
# game saves, settings, WiFi passwords — everything is saved.
/ union
CONF_EOF

# Write an info file so users know what this partition is for
cat > "${MOUNT_POINT}/README.txt" << 'README_EOF'
OpenGame OS Persistence Partition
===================================

This partition stores changes from your OpenGame OS live session so they
survive reboots. It was created by create-persistence.sh.

What gets saved:
  - Game saves and progress
  - Installed applications and packages
  - System and launcher settings
  - WiFi network passwords
  - Steam library and downloaded games (if there's enough space)
  - SSH keys and certificates

To activate persistence:
  - Boot from GRUB → "Try OpenGame OS Live with Persistence"

To disable persistence temporarily:
  - Boot from GRUB → "Try OpenGame OS Live" (no persistence option)

To clear all saved data:
  - Boot without persistence
  - Run: sudo mkfs.ext4 -L persistence /dev/<this_partition>
README_EOF

umount "${MOUNT_POINT}"
rmdir "${MOUNT_POINT}"

success "persistence.conf written."

# ---------------------------------------------------------------------------
# Verify the result
# ---------------------------------------------------------------------------
banner "Final verification:"
echo ""
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT "${USB_DEV}"
echo ""
sgdisk --print "${USB_DEV}" 2>/dev/null | tail -20 || true
echo ""

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
success "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
success " Persistence partition created successfully!"
success "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""
info "Device  : ${USB_DEV}"
info "Partition: ${NEW_PART}"
info "Label   : persistence"
info "Filesystem: ext4"
echo ""
echo -e "  ${BOLD}Next step:${RESET}"
echo "  Boot your computer from this USB drive and select:"
echo "  → \"Try OpenGame OS Live with Persistence\""
echo ""
echo -e "  ${DIM}Your changes will now survive reboots.${RESET}"
echo ""
exit 0
