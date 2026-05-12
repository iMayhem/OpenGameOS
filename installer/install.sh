#!/usr/bin/env bash
# =============================================================================
#  OpenGame OS — Interactive Installer
#  Guided installer: partitions disk, extracts rootfs, installs bootloader,
#  configures user. Supports both UEFI (GPT) and BIOS (MBR) systems.
#
#  Usage:
#    sudo ./install.sh [--unattended <config-file>] [--help]
#
#  Unattended mode: pass a config file with KEY=VALUE pairs (see --help).
#
#  This script is intended to be run from within the live environment
#  (booted from the ISO). The rootfs squashfs is expected at:
#    /run/live/medium/live/filesystem.squashfs
#  Or a tarball at:
#    /run/live/medium/live/filesystem.tar.xz
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# ---------------------------------------------------------------------------
# Terminal / colour setup
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
  RED='\033[0;31m';   GREEN='\033[0;32m';  YELLOW='\033[1;33m'
  CYAN='\033[0;36m';  BLUE='\033[0;34m';   MAGENTA='\033[0;35m'
  BOLD='\033[1m';     DIM='\033[2m';        RESET='\033[0m'
  # tput for interactive prompts
  COLS=$(tput cols 2>/dev/null || echo 80)
else
  RED='' GREEN='' YELLOW='' CYAN='' BLUE='' MAGENTA='' BOLD='' DIM='' RESET=''
  COLS=80
fi

SEPARATOR=$(printf '%*s' "${COLS}" '' | tr ' ' '─')

info()    { echo -e "${CYAN}  [INFO]${RESET}  $*"; }
success() { echo -e "${GREEN}  [ OK ]${RESET}  $*"; }
warn()    { echo -e "${YELLOW}  [WARN]${RESET}  $*" >&2; }
error()   { echo -e "${RED}  [ERR ]${RESET}  $*" >&2; }
die()     { error "$*"; exit 1; }
header()  { echo -e "\n${BOLD}${BLUE}${SEPARATOR}${RESET}"; \
            echo -e "${BOLD}  $*${RESET}"; \
            echo -e "${BOLD}${BLUE}${SEPARATOR}${RESET}\n"; }
prompt()  { echo -ne "${BOLD}${GREEN}  ==> ${RESET}${BOLD}$*${RESET} "; }

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
INSTALLER_VERSION="0.1.0"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARTITIONS_DIR="${SCRIPT_DIR}/partitions"
MOUNT_BASE="/mnt/opengame-install"

# Possible rootfs sources (in priority order)
ROOTFS_SQUASHFS="/run/live/medium/live/filesystem.squashfs"
ROOTFS_TARBALL="/run/live/medium/live/filesystem.tar.xz"
# Fallback: look next to the installer itself
[[ -f "${ROOTFS_SQUASHFS}" ]] || ROOTFS_SQUASHFS="${SCRIPT_DIR}/../build/output/iso-staging/live/filesystem.squashfs"
[[ -f "${ROOTFS_TARBALL}"  ]] || ROOTFS_TARBALL="${SCRIPT_DIR}/../build/output/iso-staging/live/filesystem.tar.xz"

UNATTENDED=false
CONFIG_FILE=""
MOUNTED_DIRS=()

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
usage() {
  cat <<EOF
${BOLD}OpenGame OS Installer v${INSTALLER_VERSION}${RESET}

Usage: $(basename "$0") [OPTIONS]

Options:
  --unattended <file>   Run in unattended mode using a config file
  --help                Show this help

Unattended config file keys:
  TARGET_DISK=/dev/sda
  PARTITION_SCHEME=gpt       # gpt or mbr
  SWAP_SIZE=4G               # e.g. 2G, 4G, 0 (no swap)
  USERNAME=gamer
  PASSWORD=gamer
  HOSTNAME=opengame-os
  TIMEZONE=UTC
  LOCALE=en_US.UTF-8
  INSTALL_STEAM=yes
  INSTALL_NVIDIA_DRIVER=no

EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --unattended) UNATTENDED=true; CONFIG_FILE="$2"; shift 2 ;;
    --help|-h)    usage; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
done

# Load config file for unattended mode
if [[ "${UNATTENDED}" == true ]]; then
  [[ -f "${CONFIG_FILE}" ]] || die "Config file not found: ${CONFIG_FILE}"
  # shellcheck disable=SC1090
  source "${CONFIG_FILE}"
fi

# ---------------------------------------------------------------------------
# Preflight checks
# ---------------------------------------------------------------------------
[[ $EUID -eq 0 ]] || die "Installer must be run as root."

REQUIRED_TOOLS=(parted sgdisk mkfs.ext4 mkfs.vfat mkswap grub-install rsync unsquashfs)
MISSING=()
for t in "${REQUIRED_TOOLS[@]}"; do
  command -v "$t" &>/dev/null || MISSING+=("$t")
done
if [[ ${#MISSING[@]} -gt 0 ]]; then
  error "Missing required tools: ${MISSING[*]}"
  info  "Run: apt-get install parted gdisk e2fsprogs dosfstools grub-pc grub-efi-amd64 rsync squashfs-tools"
  exit 1
fi

# Detect boot mode
if [[ -d /sys/firmware/efi ]]; then
  BOOT_MODE="uefi"
else
  BOOT_MODE="bios"
fi
info "Boot mode detected: ${BOOT_MODE^^}"

# Check rootfs is available
ROOTFS_SOURCE=""
if [[ -f "${ROOTFS_SQUASHFS}" ]]; then
  ROOTFS_SOURCE="${ROOTFS_SQUASHFS}"
  ROOTFS_TYPE="squashfs"
  info "Rootfs source: ${ROOTFS_SOURCE} (squashfs)"
elif [[ -f "${ROOTFS_TARBALL}" ]]; then
  ROOTFS_SOURCE="${ROOTFS_TARBALL}"
  ROOTFS_TYPE="tarball"
  info "Rootfs source: ${ROOTFS_SOURCE} (tar.xz)"
else
  die "No rootfs found! Expected:\n  ${ROOTFS_SQUASHFS}\n  ${ROOTFS_TARBALL}"
fi

# ---------------------------------------------------------------------------
# Cleanup trap
# ---------------------------------------------------------------------------
cleanup() {
  local rc=$?
  if [[ $rc -ne 0 ]]; then
    warn "Installation failed (rc=${rc}). Cleaning up mounts..."
  fi
  # Unmount in reverse order
  for (( i=${#MOUNTED_DIRS[@]}-1 ; i>=0 ; i-- )); do
    mnt="${MOUNTED_DIRS[$i]}"
    mountpoint -q "$mnt" 2>/dev/null && umount -lf "$mnt" 2>/dev/null || true
  done
  if [[ $rc -ne 0 ]]; then
    warn "You can retry or inspect /var/log/opengame-install.log"
  fi
}
trap cleanup EXIT

# Start logging
mkdir -p /var/log
exec > >(tee -a /var/log/opengame-install.log) 2>&1

# ---------------------------------------------------------------------------
# Helper: yes/no prompt
# ---------------------------------------------------------------------------
ask_yes_no() {
  local question="$1" default="${2:-y}"
  if [[ "${UNATTENDED}" == true ]]; then
    echo "${default}"
    return 0
  fi
  local yn_hint
  [[ "${default}" == "y" ]] && yn_hint="[Y/n]" || yn_hint="[y/N]"
  while true; do
    prompt "${question} ${yn_hint}: "
    read -r REPLY
    REPLY="${REPLY:-${default}}"
    case "${REPLY,,}" in
      y|yes) return 0 ;;
      n|no)  return 1 ;;
      *)     echo "  Please answer yes or no." ;;
    esac
  done
}

# ---------------------------------------------------------------------------
# Helper: ask for value with default
# ---------------------------------------------------------------------------
ask_value() {
  local question="$1" default="$2" varname="$3"
  if [[ "${UNATTENDED}" == true ]]; then
    # In unattended mode, use the pre-loaded variable or fall back to default
    printf -v "${varname}" '%s' "${!varname:-${default}}"
    return
  fi
  prompt "${question} [${default}]: "
  read -r input
  printf -v "${varname}" '%s' "${input:-${default}}"
}

# ---------------------------------------------------------------------------
# Helper: ask for password (no echo)
# ---------------------------------------------------------------------------
ask_password() {
  local varname="$1"
  if [[ "${UNATTENDED}" == true ]]; then
    printf -v "${varname}" '%s' "${PASSWORD:-gamer}"
    return
  fi
  while true; do
    prompt "Enter password: "
    read -rs pw1; echo
    prompt "Confirm password: "
    read -rs pw2; echo
    if [[ "${pw1}" == "${pw2}" ]]; then
      printf -v "${varname}" '%s' "${pw1}"
      break
    fi
    echo "  Passwords do not match. Try again."
  done
}

# ---------------------------------------------------------------------------
# Welcome banner
# ---------------------------------------------------------------------------
clear
echo -e "${BOLD}${BLUE}"
cat <<'BANNER'
  ╔═══════════════════════════════════════════════════════════════════════╗
  ║                                                                       ║
  ║    ██████╗ ██████╗ ███████╗███╗   ██╗ ██████╗  █████╗ ███╗   ███╗  ║
  ║   ██╔═══██╗██╔══██╗██╔════╝████╗  ██║██╔════╝ ██╔══██╗████╗ ████║  ║
  ║   ██║   ██║██████╔╝█████╗  ██╔██╗ ██║██║  ███╗███████║██╔████╔██║  ║
  ║   ██║   ██║██╔═══╝ ██╔══╝  ██║╚██╗██║██║   ██║██╔══██║██║╚██╔╝██║  ║
  ║   ╚██████╔╝██║     ███████╗██║ ╚████║╚██████╔╝██║  ██║██║ ╚═╝ ██║  ║
  ║    ╚═════╝ ╚═╝     ╚══════╝╚═╝  ╚═══╝ ╚═════╝ ╚═╝  ╚═╝╚═╝     ╚═╝  ║
  ║                                                                       ║
  ║                      I N S T A L L E R  v0.1.0                      ║
  ╚═══════════════════════════════════════════════════════════════════════╝
BANNER
echo -e "${RESET}"

echo -e "  This installer will guide you through installing OpenGame OS to your disk."
echo -e "  ${YELLOW}WARNING: All data on the selected disk will be ERASED.${RESET}"
echo ""

if ! ask_yes_no "Continue with installation?" "y"; then
  info "Installation cancelled."
  exit 0
fi

# ---------------------------------------------------------------------------
# Step 1: Select target disk
# ---------------------------------------------------------------------------
header "Step 1 of 7: Select Installation Disk"

echo "  Available disks:"
echo ""

# List disks with size and model
declare -A DISK_SIZES DISK_MODELS
while IFS= read -r disk; do
  dev="/dev/${disk}"
  size=$(lsblk -dn -o SIZE "${dev}" 2>/dev/null || echo "?")
  model=$(lsblk -dn -o MODEL "${dev}" 2>/dev/null | xargs || echo "Unknown")
  rotational=$(cat "/sys/block/${disk}/queue/rotational" 2>/dev/null || echo "?")
  [[ "${rotational}" == "0" ]] && disk_type="SSD/NVMe" || disk_type="HDD"
  DISK_SIZES["${dev}"]="${size}"
  DISK_MODELS["${dev}"]="${model}"
  echo -e "    ${BOLD}${dev}${RESET}  ${size}  ${model}  [${disk_type}]"
done < <(lsblk -dn -o NAME,TYPE | awk '$2=="disk"{print $1}')

echo ""

# Safety: don't allow installing to the boot medium itself
BOOT_MEDIUM=$(findmnt -n -o SOURCE /run/live/medium 2>/dev/null | \
              sed 's/p\?[0-9]*$//' || echo "")

if [[ "${UNATTENDED}" == true && -n "${TARGET_DISK:-}" ]]; then
  INSTALL_DISK="${TARGET_DISK}"
else
  while true; do
    ask_value "Enter target disk (e.g. /dev/sda, /dev/nvme0n1)" "" INSTALL_DISK
    [[ -n "${INSTALL_DISK}" ]] || { echo "  Please enter a disk path."; continue; }
    [[ -b "${INSTALL_DISK}" ]] || { echo "  Not a block device: ${INSTALL_DISK}"; continue; }
    # Strip partition suffix for comparison
    BASE_DISK=$(echo "${INSTALL_DISK}" | sed 's/p\?[0-9]*$//')
    if [[ "${BASE_DISK}" == "${BOOT_MEDIUM}" ]]; then
      echo -e "  ${RED}Cannot install to the boot medium!${RESET}"
      continue
    fi
    break
  done
fi

DISK_SIZE="${DISK_SIZES[${INSTALL_DISK}]:-unknown}"
DISK_MODEL="${DISK_MODELS[${INSTALL_DISK}]:-unknown}"

echo ""
echo -e "  ${YELLOW}Target disk: ${BOLD}${INSTALL_DISK}${RESET}${YELLOW} (${DISK_SIZE}, ${DISK_MODEL})${RESET}"
echo -e "  ${RED}${BOLD}ALL DATA ON THIS DISK WILL BE PERMANENTLY ERASED!${RESET}"
echo ""

if ! ask_yes_no "Are you absolutely sure you want to use ${INSTALL_DISK}?" "n"; then
  die "Aborted."
fi

# ---------------------------------------------------------------------------
# Step 2: Partition scheme
# ---------------------------------------------------------------------------
header "Step 2 of 7: Partition Layout"

if [[ "${BOOT_MODE}" == "uefi" ]]; then
  echo "  UEFI system detected. Using GPT partition table (recommended)."
  PARTITION_SCHEME="${PARTITION_SCHEME:-gpt}"
else
  echo "  BIOS system detected. Using MBR partition table."
  PARTITION_SCHEME="${PARTITION_SCHEME:-mbr}"
fi

ask_value "Swap size (e.g. 2G, 4G, 0 to disable)" "4G" SWAP_SIZE

# Determine NVMe naming convention (nvme0n1p1 vs sda1)
if [[ "${INSTALL_DISK}" == *"nvme"* ]] || [[ "${INSTALL_DISK}" == *"mmcblk"* ]]; then
  PART_PREFIX="${INSTALL_DISK}p"
else
  PART_PREFIX="${INSTALL_DISK}"
fi

echo ""
if [[ "${PARTITION_SCHEME}" == "gpt" ]]; then
  echo "  Planned layout (GPT):"
  echo "    ${PART_PREFIX}1  512 MiB   EFI System Partition (FAT32)"
  echo "    ${PART_PREFIX}2  ${SWAP_SIZE}       Linux Swap"
  echo "    ${PART_PREFIX}3  remaining  Linux root (ext4)"
else
  echo "  Planned layout (MBR):"
  echo "    ${PART_PREFIX}1  512 MiB   /boot (ext4)"
  echo "    ${PART_PREFIX}2  ${SWAP_SIZE}       Linux Swap"
  echo "    ${PART_PREFIX}3  remaining  Linux root (ext4)"
fi
echo ""

if ! ask_yes_no "Proceed with this layout?" "y"; then
  die "Aborted."
fi

# ---------------------------------------------------------------------------
# Step 3: User configuration
# ---------------------------------------------------------------------------
header "Step 3 of 7: User Account"

ask_value  "Username"                   "gamer"       USERNAME
ask_value  "Full name (GECOS)"          "Gamer"       USER_FULLNAME
ask_value  "Hostname"                   "opengame-os" SYS_HOSTNAME
ask_password USER_PASSWORD

# ---------------------------------------------------------------------------
# Step 4: Locale and timezone
# ---------------------------------------------------------------------------
header "Step 4 of 7: Locale & Timezone"

ask_value "Timezone (e.g. America/New_York, Europe/London, UTC)" "UTC" SYS_TIMEZONE
ask_value "System locale"                                         "en_US.UTF-8" SYS_LOCALE
ask_value "Keyboard layout"                                       "us" KB_LAYOUT

# Validate timezone
if [[ ! -f "/usr/share/zoneinfo/${SYS_TIMEZONE}" ]]; then
  warn "Timezone '${SYS_TIMEZONE}' not found. Defaulting to UTC."
  SYS_TIMEZONE="UTC"
fi

# ---------------------------------------------------------------------------
# Step 5: Optional components
# ---------------------------------------------------------------------------
header "Step 5 of 7: Optional Components"

INSTALL_STEAM="${INSTALL_STEAM:-yes}"
INSTALL_NVIDIA="${INSTALL_NVIDIA_DRIVER:-no}"
INSTALL_LUTRIS="${INSTALL_LUTRIS:-yes}"

if [[ "${UNATTENDED}" == false ]]; then
  ask_yes_no "Install Steam?" "y" && INSTALL_STEAM="yes" || INSTALL_STEAM="no"
  ask_yes_no "Install NVIDIA proprietary driver?" "n" && INSTALL_NVIDIA="yes" || INSTALL_NVIDIA="no"
  ask_yes_no "Install Lutris?" "y" && INSTALL_LUTRIS="yes" || INSTALL_LUTRIS="no"
fi

# ---------------------------------------------------------------------------
# Confirmation summary
# ---------------------------------------------------------------------------
header "Installation Summary — Please Review"

echo -e "  ${BOLD}Disk         :${RESET} ${INSTALL_DISK} (${DISK_SIZE}, ${DISK_MODEL})"
echo -e "  ${BOLD}Partition    :${RESET} ${PARTITION_SCHEME^^}"
echo -e "  ${BOLD}Swap         :${RESET} ${SWAP_SIZE}"
echo -e "  ${BOLD}Username     :${RESET} ${USERNAME} (${USER_FULLNAME})"
echo -e "  ${BOLD}Hostname     :${RESET} ${SYS_HOSTNAME}"
echo -e "  ${BOLD}Timezone     :${RESET} ${SYS_TIMEZONE}"
echo -e "  ${BOLD}Locale       :${RESET} ${SYS_LOCALE}"
echo -e "  ${BOLD}Keyboard     :${RESET} ${KB_LAYOUT}"
echo -e "  ${BOLD}Steam        :${RESET} ${INSTALL_STEAM}"
echo -e "  ${BOLD}NVIDIA       :${RESET} ${INSTALL_NVIDIA}"
echo -e "  ${BOLD}Lutris       :${RESET} ${INSTALL_LUTRIS}"
echo -e "  ${BOLD}Boot mode    :${RESET} ${BOOT_MODE^^}"
echo ""
echo -e "  ${RED}${BOLD}This is your last chance. All data on ${INSTALL_DISK} will be ERASED.${RESET}"
echo ""

if ! ask_yes_no "Begin installation?" "n"; then
  die "Installation cancelled."
fi

# ---------------------------------------------------------------------------
# Step 6: Partition the disk
# ---------------------------------------------------------------------------
header "Step 6 of 7: Partitioning & Formatting"

info "Wiping existing partition table on ${INSTALL_DISK}..."
wipefs -a "${INSTALL_DISK}" || true
sgdisk --zap-all "${INSTALL_DISK}" 2>/dev/null || true

if [[ "${PARTITION_SCHEME}" == "gpt" ]]; then
  info "Creating GPT layout..."
  "${PARTITIONS_DIR}/gpt-layout.sh" \
    --disk "${INSTALL_DISK}" \
    --swap-size "${SWAP_SIZE}" \
    || die "GPT partitioning failed"

  EFI_PART="${PART_PREFIX}1"
  SWAP_PART="${PART_PREFIX}2"
  ROOT_PART="${PART_PREFIX}3"
else
  info "Creating MBR layout..."
  "${PARTITIONS_DIR}/mbr-layout.sh" \
    --disk "${INSTALL_DISK}" \
    --swap-size "${SWAP_SIZE}" \
    || die "MBR partitioning failed"

  BOOT_PART="${PART_PREFIX}1"
  SWAP_PART="${PART_PREFIX}2"
  ROOT_PART="${PART_PREFIX}3"
fi

# Wait for udev to settle
sleep 2
partprobe "${INSTALL_DISK}" 2>/dev/null || true
udevadm settle
sleep 1

# Format partitions
info "Formatting partitions..."

if [[ "${PARTITION_SCHEME}" == "gpt" ]]; then
  mkfs.vfat -F 32 -n "EFI"           "${EFI_PART}"  || die "mkfs.vfat failed"
  mkswap    -L "swap"                 "${SWAP_PART}" || true
else
  mkfs.ext4 -L "boot" -F             "${BOOT_PART}" || die "mkfs.ext4 boot failed"
fi

mkswap    -L "swap"                   "${SWAP_PART}" 2>/dev/null || true
mkfs.ext4 -L "opengame-root" -F \
  -O "dir_index,extent,large_file,sparse_super" \
  -E "lazy_itable_init=0,lazy_journal_init=0" \
  "${ROOT_PART}" || die "mkfs.ext4 root failed"

# Get UUIDs
ROOT_UUID=$(blkid -s UUID -o value "${ROOT_PART}")
SWAP_UUID=$(blkid -s UUID -o value "${SWAP_PART}" 2>/dev/null || echo "")

if [[ "${PARTITION_SCHEME}" == "gpt" ]]; then
  EFI_UUID=$(blkid -s UUID -o value "${EFI_PART}")
  success "EFI: ${EFI_PART} (UUID: ${EFI_UUID})"
else
  BOOT_UUID=$(blkid -s UUID -o value "${BOOT_PART}")
  success "Boot: ${BOOT_PART} (UUID: ${BOOT_UUID})"
fi
success "Swap: ${SWAP_PART} (UUID: ${SWAP_UUID})"
success "Root: ${ROOT_PART} (UUID: ${ROOT_UUID})"

# Mount root
mkdir -p "${MOUNT_BASE}"
mount "${ROOT_PART}" "${MOUNT_BASE}"
MOUNTED_DIRS+=("${MOUNT_BASE}")

# Mount boot/EFI
if [[ "${PARTITION_SCHEME}" == "gpt" ]]; then
  mkdir -p "${MOUNT_BASE}/boot/efi"
  mount "${EFI_PART}" "${MOUNT_BASE}/boot/efi"
  MOUNTED_DIRS+=("${MOUNT_BASE}/boot/efi")
else
  mkdir -p "${MOUNT_BASE}/boot"
  mount "${BOOT_PART}" "${MOUNT_BASE}/boot"
  MOUNTED_DIRS+=("${MOUNT_BASE}/boot")
fi

success "Partitions formatted and mounted."

# ---------------------------------------------------------------------------
# Step 7: Install rootfs
# ---------------------------------------------------------------------------
header "Step 7 of 7: Installing System"

info "Extracting rootfs from ${ROOTFS_TYPE}..."

if [[ "${ROOTFS_TYPE}" == "squashfs" ]]; then
  # unsquashfs extracts to a directory; rsync it over
  SQUASH_TMP="/tmp/opengame-squashfs"
  rm -rf "${SQUASH_TMP}"
  unsquashfs -d "${SQUASH_TMP}" "${ROOTFS_SOURCE}" \
    || die "unsquashfs failed"
  info "Syncing files to ${MOUNT_BASE}..."
  rsync -aHAXx --info=progress2 \
    --exclude="/proc" --exclude="/sys" \
    --exclude="/dev"  --exclude="/run" \
    "${SQUASH_TMP}/" \
    "${MOUNT_BASE}/" \
    || die "rsync failed"
  rm -rf "${SQUASH_TMP}"
elif [[ "${ROOTFS_TYPE}" == "tarball" ]]; then
  tar \
    --xz \
    --numeric-owner \
    -C "${MOUNT_BASE}" \
    -xpf "${ROOTFS_SOURCE}" \
    --exclude="./proc" --exclude="./sys" \
    --exclude="./dev"  --exclude="./run" \
    || die "tar extraction failed"
fi

success "Rootfs extracted."

# Create essential directories
mkdir -p "${MOUNT_BASE}"/{proc,sys,dev,dev/pts,run,tmp}
chmod 1777 "${MOUNT_BASE}/tmp"

# Mount pseudo-filesystems for post-install chroot steps
mount -t proc  proc  "${MOUNT_BASE}/proc";      MOUNTED_DIRS+=("${MOUNT_BASE}/proc")
mount -t sysfs sysfs "${MOUNT_BASE}/sys";       MOUNTED_DIRS+=("${MOUNT_BASE}/sys")
mount --bind   /dev  "${MOUNT_BASE}/dev";       MOUNTED_DIRS+=("${MOUNT_BASE}/dev")
mount --bind   /dev/pts "${MOUNT_BASE}/dev/pts"; MOUNTED_DIRS+=("${MOUNT_BASE}/dev/pts")
mount --bind   /run  "${MOUNT_BASE}/run";       MOUNTED_DIRS+=("${MOUNT_BASE}/run")

# Prevent services from starting in chroot
cat > "${MOUNT_BASE}/usr/sbin/policy-rc.d" <<'P'
#!/bin/sh
exit 101
P
chmod +x "${MOUNT_BASE}/usr/sbin/policy-rc.d"

# ── Write fstab ─────────────────────────────────────────────────────────────
info "Writing /etc/fstab..."

if [[ "${PARTITION_SCHEME}" == "gpt" ]]; then
  cat > "${MOUNT_BASE}/etc/fstab" <<FSTAB
# /etc/fstab — Generated by OpenGame OS installer
UUID=${ROOT_UUID}  /          ext4  defaults,noatime,errors=remount-ro  0  1
UUID=${EFI_UUID}   /boot/efi  vfat  defaults,umask=0077                 0  2
UUID=${SWAP_UUID}  none       swap  sw                                  0  0
tmpfs              /tmp       tmpfs defaults,nosuid,nodev,size=2G        0  0
tmpfs              /var/tmp   tmpfs defaults,nosuid,nodev,size=512M      0  0
FSTAB
else
  cat > "${MOUNT_BASE}/etc/fstab" <<FSTAB
# /etc/fstab — Generated by OpenGame OS installer
UUID=${ROOT_UUID}  /       ext4  defaults,noatime,errors=remount-ro  0  1
UUID=${BOOT_UUID}  /boot   ext4  defaults,noatime                    0  2
UUID=${SWAP_UUID}  none    swap  sw                                  0  0
tmpfs              /tmp    tmpfs defaults,nosuid,nodev,size=2G        0  0
FSTAB
fi

success "fstab written."

# ── Configure system inside new installation ────────────────────────────────
info "Configuring installed system..."

chroot "${MOUNT_BASE}" /bin/bash -c "
  set -euo pipefail
  export DEBIAN_FRONTEND=noninteractive

  # Hostname
  echo '${SYS_HOSTNAME}' > /etc/hostname
  cat > /etc/hosts <<HOSTS
127.0.0.1   localhost
127.0.1.1   ${SYS_HOSTNAME}
::1         localhost ip6-localhost ip6-loopback
HOSTS

  # Timezone
  ln -sf /usr/share/zoneinfo/${SYS_TIMEZONE} /etc/localtime
  echo '${SYS_TIMEZONE}' > /etc/timezone

  # Locale
  echo '${SYS_LOCALE} UTF-8' > /etc/locale.gen
  locale-gen 2>/dev/null || true
  echo 'LANG=${SYS_LOCALE}' > /etc/locale.conf

  # Keyboard
  cat > /etc/vconsole.conf <<VCONSOLE
KEYMAP=${KB_LAYOUT}
FONT=Lat2-Terminus16
VCONSOLE

  # Update initramfs with correct settings
  update-initramfs -u -k all 2>/dev/null || true

  # Create user
  if id -u '${USERNAME}' &>/dev/null; then
    echo 'User ${USERNAME} already exists, updating...'
  else
    useradd \
      --create-home \
      --shell /bin/bash \
      --comment '${USER_FULLNAME}' \
      --groups sudo,audio,video,input,render,plugdev,netdev,dialout,cdrom,games \
      '${USERNAME}'
  fi
  echo '${USERNAME}:${USER_PASSWORD}' | chpasswd

  # sudo (password-less for gaming convenience — can be hardened post-install)
  echo '${USERNAME} ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/opengame-user
  chmod 440 /etc/sudoers.d/opengame-user

  # Lock root login
  passwd -l root

  # Directories
  sudo -u '${USERNAME}' mkdir -p \
    /home/'${USERNAME}'/.config \
    /home/'${USERNAME}'/.local/share/applications \
    /home/'${USERNAME}'/Games \
    /home/'${USERNAME}'/.steam
  chown -R '${USERNAME}':'${USERNAME}' /home/'${USERNAME}'
" || die "System configuration failed"

success "System configured."

# ── Optional: install additional packages ───────────────────────────────────
if [[ "${INSTALL_STEAM}" == "yes" ]] || \
   [[ "${INSTALL_NVIDIA}" == "yes" ]] || \
   [[ "${INSTALL_LUTRIS}" == "yes" ]]; then

  info "Installing optional packages..."

  OPTIONAL_PKGS=()
  [[ "${INSTALL_STEAM}"  == "yes" ]] && OPTIONAL_PKGS+=(steam)
  [[ "${INSTALL_NVIDIA}" == "yes" ]] && OPTIONAL_PKGS+=(nvidia-driver nvidia-settings)
  [[ "${INSTALL_LUTRIS}" == "yes" ]] && OPTIONAL_PKGS+=(lutris)

  chroot "${MOUNT_BASE}" /bin/bash -c "
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq 2>/dev/null
    apt-get install -y --no-install-recommends ${OPTIONAL_PKGS[*]} 2>/dev/null || true
    apt-get clean
    rm -rf /var/lib/apt/lists/*
  " || warn "Some optional packages failed to install."

  success "Optional packages done."
fi

# ── Bootloader ──────────────────────────────────────────────────────────────
info "Installing GRUB bootloader..."

if [[ "${PARTITION_SCHEME}" == "gpt" ]]; then
  # UEFI GRUB
  grub-install \
    --target=x86_64-efi \
    --efi-directory="${MOUNT_BASE}/boot/efi" \
    --boot-directory="${MOUNT_BASE}/boot" \
    --bootloader-id="OpenGame OS" \
    --recheck \
    || die "grub-install (EFI) failed"

  # Also install fallback BIOS MBR for hybrid boot
  grub-install \
    --target=i386-pc \
    --boot-directory="${MOUNT_BASE}/boot" \
    --recheck \
    "${INSTALL_DISK}" 2>/dev/null || true
else
  # BIOS MBR GRUB
  grub-install \
    --target=i386-pc \
    --boot-directory="${MOUNT_BASE}/boot" \
    --recheck \
    "${INSTALL_DISK}" \
    || die "grub-install (BIOS) failed"
fi

# Generate GRUB config
cat > "${MOUNT_BASE}/etc/default/grub" <<GRUBENV
GRUB_DEFAULT=0
GRUB_TIMEOUT=5
GRUB_TIMEOUT_STYLE=menu
GRUB_DISTRIBUTOR="OpenGame OS"
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash rd.systemd.show_status=false rd.udev.log_priority=3 loglevel=3 apparmor=1 security=apparmor"
GRUB_CMDLINE_LINUX=""
GRUB_TERMINAL_OUTPUT="gfxterm"
GRUB_GFXMODE="auto"
GRUB_GFXPAYLOAD_LINUX=keep
GRUBENV

chroot "${MOUNT_BASE}" update-grub 2>/dev/null || \
  chroot "${MOUNT_BASE}" grub-mkconfig -o /boot/grub/grub.cfg || \
  die "grub-mkconfig failed"

success "GRUB installed and configured."

# ── Cleanup chroot ───────────────────────────────────────────────────────────
rm -f "${MOUNT_BASE}/usr/sbin/policy-rc.d"

# ── Unmount all ─────────────────────────────────────────────────────────────
header "Finalizing Installation"

info "Syncing filesystem..."
sync

info "Unmounting..."
for (( i=${#MOUNTED_DIRS[@]}-1 ; i>=0 ; i-- )); do
  mnt="${MOUNTED_DIRS[$i]}"
  if mountpoint -q "$mnt" 2>/dev/null; then
    umount -l "$mnt" || true
  fi
done
MOUNTED_DIRS=()

# ── Done ─────────────────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}${GREEN}"
echo "  ╔══════════════════════════════════════════════════════════════════╗"
echo "  ║                                                                  ║"
echo "  ║   Installation complete! OpenGame OS has been installed.        ║"
echo "  ║                                                                  ║"
echo "  ║   Please remove the installation media and reboot.              ║"
echo "  ║                                                                  ║"
echo "  ╚══════════════════════════════════════════════════════════════════╝"
echo -e "${RESET}"

echo -e "  ${BOLD}Summary:${RESET}"
echo -e "    Installed to : ${INSTALL_DISK}"
echo -e "    Hostname     : ${SYS_HOSTNAME}"
echo -e "    Username     : ${USERNAME}"
echo -e "    Boot mode    : ${BOOT_MODE^^}"
echo ""
echo -e "  ${DIM}Installation log saved to: /var/log/opengame-install.log${RESET}"
echo ""

if ask_yes_no "Reboot now?" "y"; then
  info "Rebooting..."
  sync
  reboot
else
  info "You can reboot manually when ready."
fi
