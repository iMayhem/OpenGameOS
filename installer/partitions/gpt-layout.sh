#!/usr/bin/env bash
# =============================================================================
#  OpenGame OS — GPT Partition Layout
#  Sets up a GPT partition table on a disk for UEFI x86_64 systems.
#
#  Layout:
#    Partition 1: EFI System Partition  (512 MiB, FAT32, type EF00)
#    Partition 2: Linux Swap            (configurable, type 8200)
#    Partition 3: Linux root /          (rest of disk, type 8300)
#
#  Usage:
#    sudo ./gpt-layout.sh --disk /dev/sda [--swap-size 4G] [--efi-size 512M]
#
#  Called by: installer/install.sh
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

info()    { echo -e "${CYAN}  [GPT]${RESET} $*"; }
success() { echo -e "${GREEN}  [ OK]${RESET} $*"; }
warn()    { echo -e "${YELLOW}  [WRN]${RESET} $*" >&2; }
die()     { echo -e "${RED}  [ERR]${RESET} $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
DISK=""
SWAP_SIZE="4G"
EFI_SIZE="512M"

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
usage() {
  cat <<EOF
Usage: $(basename "$0") --disk <device> [OPTIONS]

Options:
  --disk       <device>   Target disk (e.g. /dev/sda, /dev/nvme0n1)
  --swap-size  <size>     Swap partition size (e.g. 2G, 4G, 0 to disable) [default: 4G]
  --efi-size   <size>     EFI partition size (e.g. 256M, 512M) [default: 512M]
  --help                  Show this help

Examples:
  $(basename "$0") --disk /dev/sda
  $(basename "$0") --disk /dev/nvme0n1 --swap-size 8G --efi-size 512M
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --disk)      DISK="$2";      shift 2 ;;
    --swap-size) SWAP_SIZE="$2"; shift 2 ;;
    --efi-size)  EFI_SIZE="$2";  shift 2 ;;
    --help|-h)   usage; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done

# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------
[[ $EUID -eq 0 ]]          || die "Must be run as root."
[[ -n "${DISK}" ]]         || die "No disk specified. Use --disk <device>."
[[ -b "${DISK}" ]]         || die "Not a block device: ${DISK}"
command -v sgdisk &>/dev/null || die "sgdisk not found. Install gdisk."
command -v parted &>/dev/null || die "parted not found."

# Check disk is not mounted
if grep -qs "${DISK}" /proc/mounts; then
  die "${DISK} has mounted partitions. Unmount them first."
fi

# Determine total disk size in MiB for validation
DISK_BYTES=$(blockdev --getsize64 "${DISK}" 2>/dev/null || echo 0)
DISK_MIB=$(( DISK_BYTES / 1024 / 1024 ))
info "Disk: ${DISK} (${DISK_MIB} MiB)"

# ---------------------------------------------------------------------------
# Size conversion helper: converts "4G", "512M" → MiB integer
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
    *)     die "Unknown size unit in '${val}'" ;;
  esac
}

EFI_MIB=$(to_mib "${EFI_SIZE}")
SWAP_MIB=0
[[ "${SWAP_SIZE}" != "0" ]] && SWAP_MIB=$(to_mib "${SWAP_SIZE}")

MIN_DISK_MIB=$(( EFI_MIB + SWAP_MIB + 4096 ))  # 4GB minimum root
if [[ "${DISK_MIB}" -lt "${MIN_DISK_MIB}" ]]; then
  die "Disk too small: ${DISK_MIB} MiB. Need at least ${MIN_DISK_MIB} MiB."
fi

# ---------------------------------------------------------------------------
# Calculate sector boundaries
# All arithmetic in MiB, then convert to sectors (1 MiB = 2048 sectors at 512B)
# ---------------------------------------------------------------------------
SECTOR_SIZE=$(blockdev --getss "${DISK}" 2>/dev/null || echo 512)
MIB_TO_SECTORS=$(( 1024 * 1024 / SECTOR_SIZE ))

# Alignment: start at 1 MiB (sector 2048), align all boundaries to 1 MiB
EFI_START=1          # MiB
EFI_END=$(( EFI_START + EFI_MIB - 1 ))

if [[ "${SWAP_MIB}" -gt 0 ]]; then
  SWAP_START=$(( EFI_END + 1 ))
  SWAP_END=$(( SWAP_START + SWAP_MIB - 1 ))
  ROOT_START=$(( SWAP_END + 1 ))
else
  ROOT_START=$(( EFI_END + 1 ))
fi

info "Partition plan:"
info "  Part 1 (EFI):  ${EFI_START} MiB — ${EFI_END} MiB  (${EFI_MIB} MiB)"
if [[ "${SWAP_MIB}" -gt 0 ]]; then
info "  Part 2 (swap): ${SWAP_START} MiB — ${SWAP_END} MiB  (${SWAP_MIB} MiB)"
info "  Part 3 (root): ${ROOT_START} MiB — end of disk"
else
info "  Part 2 (root): ${ROOT_START} MiB — end of disk  (no swap)"
fi

# ---------------------------------------------------------------------------
# Wipe existing data
# ---------------------------------------------------------------------------
info "Wiping existing partition signatures..."
wipefs --all --force "${DISK}" 2>/dev/null || true
# Zero the first and last 1MB to clear any old partition tables
dd if=/dev/zero of="${DISK}" bs=1M count=1 conv=notrunc 2>/dev/null || true
dd if=/dev/zero of="${DISK}" bs=1M count=1 seek=$(( DISK_MIB - 1 )) conv=notrunc 2>/dev/null || true

sync

# ---------------------------------------------------------------------------
# Create GPT partition table with sgdisk
# ---------------------------------------------------------------------------
info "Creating GPT partition table..."

if [[ "${SWAP_MIB}" -gt 0 ]]; then
  # Layout with swap
  sgdisk \
    --zap-all \
    --clear \
    --set-alignment=2048 \
    \
    --new=1:${EFI_START}MiB:+${EFI_MIB}MiB \
    --typecode=1:EF00 \
    --change-name=1:"EFI System" \
    \
    --new=2:${SWAP_START}MiB:+${SWAP_MIB}MiB \
    --typecode=2:8200 \
    --change-name=2:"Linux swap" \
    \
    --new=3:${ROOT_START}MiB:0 \
    --typecode=3:8300 \
    --change-name=3:"OpenGame OS root" \
    \
    "${DISK}" || die "sgdisk failed"
else
  # Layout without swap
  sgdisk \
    --zap-all \
    --clear \
    --set-alignment=2048 \
    \
    --new=1:${EFI_START}MiB:+${EFI_MIB}MiB \
    --typecode=1:EF00 \
    --change-name=1:"EFI System" \
    \
    --new=2:${ROOT_START}MiB:0 \
    --typecode=2:8300 \
    --change-name=2:"OpenGame OS root" \
    \
    "${DISK}" || die "sgdisk failed"
fi

# ---------------------------------------------------------------------------
# Make BIOS boot partition entry (hybrid MBR for dual BIOS+UEFI boot)
# ---------------------------------------------------------------------------
# Note: this creates a protective MBR that allows older BIOS systems to still
# detect the disk, and allows GRUB's i386-pc to install itself.
sgdisk --hybrid 1:2:3 "${DISK}" 2>/dev/null || true

# ---------------------------------------------------------------------------
# Inform kernel of new partition table
# ---------------------------------------------------------------------------
info "Updating kernel partition table..."
partprobe "${DISK}" 2>/dev/null || true
udevadm settle 2>/dev/null || true
sleep 2

# Some systems need this too
blockdev --rereadpt "${DISK}" 2>/dev/null || true
sleep 1

# ---------------------------------------------------------------------------
# Verify partitions were created
# ---------------------------------------------------------------------------
if [[ "${DISK}" == *"nvme"* ]] || [[ "${DISK}" == *"mmcblk"* ]]; then
  P="${DISK}p"
else
  P="${DISK}"
fi

[[ -b "${P}1" ]] || die "EFI partition not found: ${P}1"
if [[ "${SWAP_MIB}" -gt 0 ]]; then
  [[ -b "${P}2" ]] || die "Swap partition not found: ${P}2"
  [[ -b "${P}3" ]] || die "Root partition not found: ${P}3"
else
  [[ -b "${P}2" ]] || die "Root partition not found: ${P}2"
fi

# ---------------------------------------------------------------------------
# Print final layout
# ---------------------------------------------------------------------------
info "Final partition layout:"
sgdisk --print "${DISK}" 2>/dev/null || parted "${DISK}" print 2>/dev/null || true

success "GPT layout complete on ${DISK}:"
success "  ${P}1 — EFI System Partition (${EFI_SIZE})"
if [[ "${SWAP_MIB}" -gt 0 ]]; then
  success "  ${P}2 — Linux Swap (${SWAP_SIZE})"
  success "  ${P}3 — Linux root / (remaining space)"
else
  success "  ${P}2 — Linux root / (remaining space, no swap)"
fi
