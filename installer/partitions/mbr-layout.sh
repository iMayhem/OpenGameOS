#!/usr/bin/env bash
# =============================================================================
#  OpenGame OS — MBR Partition Layout
#  Sets up an MBR/DOS partition table for legacy BIOS x86_64 or ARM systems.
#
#  Layout:
#    Partition 1: /boot        (512 MiB, ext4, bootable)
#    Partition 2: Linux Swap   (configurable, type 82)
#    Partition 3: Linux root / (rest of disk, ext4, type 83)
#
#  For ARM boards (SD card / eMMC):
#    Partition 1: /boot/firmware  (256 MiB, FAT32, bootable)
#    Partition 2: Linux Swap      (optional)
#    Partition 3: Linux root /    (rest of disk, ext4)
#
#  Usage:
#    sudo ./mbr-layout.sh --disk /dev/sda [--swap-size 4G] [--mode arm]
#
#  Called by: installer/install.sh and build-arm-image.sh
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# ---------------------------------------------------------------------------
# Colours
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
  RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
  CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'
else
  RED='' GREEN='' YELLOW='' CYAN='' BOLD='' RESET=''
fi

info()    { echo -e "${CYAN}  [MBR]${RESET} $*"; }
success() { echo -e "${GREEN}  [ OK]${RESET} $*"; }
warn()    { echo -e "${YELLOW}  [WRN]${RESET} $*" >&2; }
die()     { echo -e "${RED}  [ERR]${RESET} $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
DISK=""
SWAP_SIZE="4G"
BOOT_SIZE="512M"
MODE="bios"      # bios (ext4 /boot) or arm (FAT32 /boot/firmware)

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
usage() {
  cat <<EOF
Usage: $(basename "$0") --disk <device> [OPTIONS]

Options:
  --disk       <device>   Target disk (e.g. /dev/sda, /dev/mmcblk0)
  --swap-size  <size>     Swap partition size (e.g. 2G, 4G, 0 to disable) [default: 4G]
  --boot-size  <size>     Boot partition size [default: 512M]
  --mode       <mode>     Layout mode: bios (ext4 /boot) or arm (FAT32 firmware) [default: bios]
  --help                  Show this help

Examples:
  $(basename "$0") --disk /dev/sda                          # Standard BIOS layout
  $(basename "$0") --disk /dev/mmcblk0 --mode arm --swap-size 2G  # ARM/RPi layout
  $(basename "$0") --disk /dev/sda --swap-size 0            # No swap
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --disk)       DISK="$2";       shift 2 ;;
    --swap-size)  SWAP_SIZE="$2";  shift 2 ;;
    --boot-size)  BOOT_SIZE="$2";  shift 2 ;;
    --mode)       MODE="$2";       shift 2 ;;
    --help|-h)    usage; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done

# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------
[[ $EUID -eq 0 ]]   || die "Must be run as root."
[[ -n "${DISK}" ]]  || die "No disk specified. Use --disk <device>."
[[ -b "${DISK}" ]]  || die "Not a block device: ${DISK}"

command -v parted  &>/dev/null || die "parted not found. Install parted."
command -v fdisk   &>/dev/null || die "fdisk not found. Install util-linux."
command -v sfdisk  &>/dev/null || die "sfdisk not found. Install util-linux."

case "${MODE}" in
  bios|arm) ;;
  *) die "Unknown mode: ${MODE}. Use 'bios' or 'arm'." ;;
esac

# Check disk is not mounted
if grep -qs "${DISK}" /proc/mounts; then
  die "${DISK} has mounted partitions. Unmount them first."
fi

# Disk size
DISK_BYTES=$(blockdev --getsize64 "${DISK}" 2>/dev/null || echo 0)
DISK_MIB=$(( DISK_BYTES / 1024 / 1024 ))
info "Disk: ${DISK} (${DISK_MIB} MiB, mode: ${MODE})"

# ---------------------------------------------------------------------------
# Size conversion: "4G", "512M" → MiB integer
# ---------------------------------------------------------------------------
to_mib() {
  local val="$1"
  local num unit
  num="${val//[^0-9]/}"
  unit="${val//[0-9]/}"
  unit="${unit^^}"
  case "${unit}" in
    G|GIB) echo $(( num * 1024 )) ;;
    M|MIB) echo "${num}" ;;
    T|TIB) echo $(( num * 1024 * 1024 )) ;;
    K|KIB) echo $(( num / 1024 )) ;;
    *)     die "Unknown size unit: '${val}'" ;;
  esac
}

BOOT_MIB=$(to_mib "${BOOT_SIZE}")
SWAP_MIB=0
[[ "${SWAP_SIZE}" != "0" ]] && SWAP_MIB=$(to_mib "${SWAP_SIZE}")

MIN_MIB=$(( BOOT_MIB + SWAP_MIB + 2048 ))  # 2 GiB min root
if [[ "${DISK_MIB}" -lt "${MIN_MIB}" ]]; then
  die "Disk too small: ${DISK_MIB} MiB. Need at least ${MIN_MIB} MiB."
fi

# ---------------------------------------------------------------------------
# Partition boundaries (MiB)
# Start at 1 MiB for proper alignment
# ---------------------------------------------------------------------------
BOOT_START=1
BOOT_END=$(( BOOT_START + BOOT_MIB - 1 ))

if [[ "${SWAP_MIB}" -gt 0 ]]; then
  SWAP_START=$(( BOOT_END + 1 ))
  SWAP_END=$(( SWAP_START + SWAP_MIB - 1 ))
  ROOT_START=$(( SWAP_END + 1 ))
else
  ROOT_START=$(( BOOT_END + 1 ))
fi

info "Partition plan (MBR, ${MODE} mode):"
info "  Part 1 (boot):  ${BOOT_START}–${BOOT_END} MiB  (${BOOT_MIB} MiB, bootable)"
if [[ "${SWAP_MIB}" -gt 0 ]]; then
info "  Part 2 (swap):  ${SWAP_START}–${SWAP_END} MiB  (${SWAP_MIB} MiB)"
info "  Part 3 (root):  ${ROOT_START} MiB – end of disk"
else
info "  Part 2 (root):  ${ROOT_START} MiB – end of disk  (no swap)"
fi

# ---------------------------------------------------------------------------
# Wipe existing partition table
# ---------------------------------------------------------------------------
info "Wiping existing signatures on ${DISK}..."
wipefs --all --force "${DISK}" 2>/dev/null || true
dd if=/dev/zero of="${DISK}" bs=512 count=4096 conv=notrunc 2>/dev/null || true
sync

# ---------------------------------------------------------------------------
# Create MBR partition table using sfdisk
# sfdisk is the most reliable tool for scripted MBR layout
# ---------------------------------------------------------------------------
info "Creating MBR partition table with sfdisk..."

# Determine boot partition type
if [[ "${MODE}" == "arm" ]]; then
  BOOT_TYPE="c"   # FAT32 with LBA (type 0x0c)
else
  BOOT_TYPE="83"  # Linux filesystem (ext4)
fi

if [[ "${SWAP_MIB}" -gt 0 ]]; then
  sfdisk "${DISK}" <<SFDISK
label: dos
label-id: 0x$(openssl rand -hex 4 2>/dev/null || echo "deadbeef")

# Boot partition
${DISK}1 : start=${BOOT_START}MiB, size=${BOOT_MIB}MiB,  type=${BOOT_TYPE}, bootable

# Swap partition
${DISK}2 : start=${SWAP_START}MiB, size=${SWAP_MIB}MiB, type=82

# Root partition (rest of disk)
${DISK}3 : start=${ROOT_START}MiB, type=83
SFDISK
else
  sfdisk "${DISK}" <<SFDISK
label: dos
label-id: 0x$(openssl rand -hex 4 2>/dev/null || echo "deadbeef")

# Boot partition
${DISK}1 : start=${BOOT_START}MiB, size=${BOOT_MIB}MiB, type=${BOOT_TYPE}, bootable

# Root partition (rest of disk)
${DISK}2 : start=${ROOT_START}MiB, type=83
SFDISK
fi

# ---------------------------------------------------------------------------
# Re-read partition table and settle
# ---------------------------------------------------------------------------
info "Informing kernel of new partition table..."
sync
partprobe "${DISK}" 2>/dev/null || true
udevadm settle 2>/dev/null || true
sleep 2

blockdev --rereadpt "${DISK}" 2>/dev/null || true
sleep 1

# ---------------------------------------------------------------------------
# Set bootable flag explicitly on partition 1 using parted
# (sfdisk already does this, but parted guarantees it)
# ---------------------------------------------------------------------------
parted -s "${DISK}" set 1 boot on 2>/dev/null || true

# ---------------------------------------------------------------------------
# Determine partition naming convention
# ---------------------------------------------------------------------------
if [[ "${DISK}" == *"nvme"* ]] || [[ "${DISK}" == *"mmcblk"* ]]; then
  P="${DISK}p"
else
  P="${DISK}"
fi

# ---------------------------------------------------------------------------
# Verify created partitions
# ---------------------------------------------------------------------------
info "Verifying partitions..."
[[ -b "${P}1" ]] || die "Boot partition not found: ${P}1"
if [[ "${SWAP_MIB}" -gt 0 ]]; then
  [[ -b "${P}2" ]] || die "Swap partition not found: ${P}2"
  [[ -b "${P}3" ]] || die "Root partition not found: ${P}3"
else
  [[ -b "${P}2" ]] || die "Root partition not found: ${P}2"
fi

# ---------------------------------------------------------------------------
# For ARM mode: Rockchip/Allwinner boards need specific U-Boot offsets
# preserved in the partition table. Print a reminder.
# ---------------------------------------------------------------------------
if [[ "${MODE}" == "arm" ]]; then
  warn "ARM mode: Make sure to write U-Boot BEFORE formatting partitions."
  warn "  Rockchip (RK3399/RK3328): dd if=u-boot-rockchip.bin of=${DISK} seek=64 bs=512 conv=notrunc"
  warn "  Allwinner (H3/H5/H6):     dd if=u-boot-sunxi-with-spl.bin of=${DISK} bs=1024 seek=8 conv=notrunc"
  warn "  Amlogic (S905/S922X):     dd if=u-boot.bin of=${DISK} seek=1 bs=512 conv=notrunc"
  warn "  RPi 2/3/4: No U-Boot dd needed — uses firmware files in FAT32 partition."
fi

# ---------------------------------------------------------------------------
# Print final layout
# ---------------------------------------------------------------------------
info "Final partition layout:"
fdisk -l "${DISK}" 2>/dev/null || parted "${DISK}" print 2>/dev/null || true

success "MBR layout complete on ${DISK}:"
success "  ${P}1 — Boot (${BOOT_SIZE}, $([ "${MODE}" == arm ] && echo FAT32 || echo ext4), bootable)"
if [[ "${SWAP_MIB}" -gt 0 ]]; then
  success "  ${P}2 — Linux Swap (${SWAP_SIZE})"
  success "  ${P}3 — Linux root / (remaining space)"
else
  success "  ${P}2 — Linux root / (remaining space, no swap)"
fi

# ---------------------------------------------------------------------------
# Output environment variables for calling scripts
# (written to /tmp/opengame-partitions.env so the caller can source them)
# ---------------------------------------------------------------------------
ENV_FILE="/tmp/opengame-partitions.env"
{
  echo "PART_BOOT=${P}1"
  if [[ "${SWAP_MIB}" -gt 0 ]]; then
    echo "PART_SWAP=${P}2"
    echo "PART_ROOT=${P}3"
  else
    echo "PART_SWAP="
    echo "PART_ROOT=${P}2"
  fi
  echo "PART_MODE=${MODE}"
  echo "PART_SCHEME=mbr"
} > "${ENV_FILE}"

info "Partition environment written to ${ENV_FILE}"
