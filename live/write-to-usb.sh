#!/usr/bin/env bash
# =============================================================================
#  OpenGame OS — Safe USB Writer
#  File: live/write-to-usb.sh
#
#  Writes an OpenGame OS ISO image to a USB drive. Safer and more user-friendly
#  than running raw dd manually — validates the device, warns clearly, verifies
#  the write, and optionally sets up a persistence partition.
#
#  Usage:
#    sudo ./write-to-usb.sh [ISO_PATH] [USB_DEVICE]
#
#  Arguments (both optional — will be prompted for if omitted):
#    ISO_PATH    — path to the .iso file to write
#                  default: latest ISO in ../build/output/*.iso
#    USB_DEVICE  — block device to write to (e.g. /dev/sdb)
#                  default: prompted interactively from a list
#
#  Examples:
#    sudo ./write-to-usb.sh
#    sudo ./write-to-usb.sh ../build/output/opengame-os-live-20250101.iso
#    sudo ./write-to-usb.sh ../build/output/opengame-os-live-20250101.iso /dev/sdb
#
#  What it does:
#    1.  Finds or validates the ISO file
#    2.  Lists all removable USB devices
#    3.  Asks for explicit device path confirmation (safety step)
#    4.  Unmounts all partitions on the target device
#    5.  Writes the ISO using dd with progress display
#    6.  Calls sync to flush kernel write buffers
#    7.  Verifies the write (compares first 512 bytes of ISO to USB)
#    8.  Asks if you want to add a persistence partition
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
    MAGENTA='\033[0;35m'
    BOLD='\033[1m'
    DIM='\033[2m'
    RESET='\033[0m'
else
    RED='' GREEN='' YELLOW='' CYAN='' MAGENTA='' BOLD='' DIM='' RESET=''
fi

info()    { echo -e "${CYAN}[INFO]${RESET}    $*"; }
success() { echo -e "${GREEN}[OK]${RESET}      $*"; }
warn()    { echo -e "${YELLOW}[WARN]${RESET}    $*" >&2; }
error()   { echo -e "${RED}[ERROR]${RESET}   $*" >&2; }
die()     { error "$*"; exit 1; }
banner()  { echo -e "\n${BOLD}${MAGENTA}$*${RESET}"; }
hr()      { echo -e "${DIM}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}"; }

# ---------------------------------------------------------------------------
# Script directory — used to find create-persistence.sh
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---------------------------------------------------------------------------
# Usage / help
# ---------------------------------------------------------------------------
usage() {
    cat << 'USAGE_EOF'

  OpenGame OS — USB Writer
  ========================

  Usage:
    sudo ./write-to-usb.sh [ISO_PATH] [USB_DEVICE]

  Arguments:
    ISO_PATH    Path to the .iso file (optional — auto-detects latest build)
    USB_DEVICE  Block device path e.g. /dev/sdb (optional — prompted)

  Examples:
    sudo ./write-to-usb.sh
    sudo ./write-to-usb.sh opengame-os-live-20250101.iso
    sudo ./write-to-usb.sh opengame-os-live-20250101.iso /dev/sdb

USAGE_EOF
    exit 0
}

[[ "${1:-}" == "--help" ]] || [[ "${1:-}" == "-h" ]] && usage

# ---------------------------------------------------------------------------
# Root check
# ---------------------------------------------------------------------------
if [[ $EUID -ne 0 ]]; then
    die "This script must be run as root.\n  Try: sudo $0 ${*:-}"
fi

# ---------------------------------------------------------------------------
# Dependency check
# ---------------------------------------------------------------------------
REQUIRED_TOOLS=(dd lsblk findmnt umount partprobe cmp)
for tool in "${REQUIRED_TOOLS[@]}"; do
    if ! command -v "${tool}" &>/dev/null; then
        die "Required tool not found: '${tool}'\n  Install with: sudo apt-get install coreutils util-linux"
    fi
done

# ---------------------------------------------------------------------------
# Title banner
# ---------------------------------------------------------------------------
echo ""
hr
echo -e "${BOLD}         OpenGame OS — USB Drive Writer${RESET}"
hr
echo ""

# ---------------------------------------------------------------------------
# Stage 1: Find / validate ISO
# ---------------------------------------------------------------------------
banner "Stage 1: Locating ISO image"

ISO_ARG="${1:-}"
ISO_FILE=""

if [[ -n "${ISO_ARG}" ]]; then
    # User specified an ISO path
    if [[ ! -f "${ISO_ARG}" ]]; then
        die "Specified ISO file not found: '${ISO_ARG}'"
    fi
    ISO_FILE="${ISO_ARG}"
    success "Using specified ISO: ${ISO_FILE}"
else
    # Auto-detect latest ISO in ../build/output/
    OUTPUT_DIR="${SCRIPT_DIR}/../build/output"
    if [[ -d "${OUTPUT_DIR}" ]]; then
        # Find the most recently modified .iso file
        ISO_FILE="$(find "${OUTPUT_DIR}" -maxdepth 1 -name "*.iso" -type f \
            -printf '%T@ %p\n' 2>/dev/null \
            | sort -rn \
            | head -1 \
            | awk '{print $2}')"
    fi

    if [[ -z "${ISO_FILE}" ]]; then
        error "No ISO file found in ${OUTPUT_DIR}/"
        echo ""
        echo "  Build the ISO first:"
        echo "    cd ../build && sudo ./build-iso.sh"
        echo ""
        echo "  Or specify the path manually:"
        echo "    sudo $0 /path/to/opengame-os.iso"
        echo ""
        exit 1
    fi
    success "Auto-detected ISO: ${ISO_FILE}"
fi

# Show ISO details
ISO_SIZE_BYTES="$(stat -c '%s' "${ISO_FILE}")"
ISO_SIZE_GIB="$(echo "scale=2; ${ISO_SIZE_BYTES} / 1024 / 1024 / 1024" | bc 2>/dev/null || echo '?')"
ISO_MTIME="$(stat -c '%y' "${ISO_FILE}" | cut -d. -f1)"
ISO_SHA256=""
if command -v sha256sum &>/dev/null; then
    info "Computing SHA-256 checksum (this takes a moment)..."
    ISO_SHA256="$(sha256sum "${ISO_FILE}" | awk '{print $1}')"
fi

echo ""
echo -e "  ${BOLD}ISO details:${RESET}"
echo "    Path    : ${ISO_FILE}"
echo "    Size    : ${ISO_SIZE_GIB} GiB (${ISO_SIZE_BYTES} bytes)"
echo "    Modified: ${ISO_MTIME}"
[[ -n "${ISO_SHA256}" ]] && echo "    SHA-256 : ${ISO_SHA256}"
echo ""

# Check for a .sha256 sidecar file and verify if found
SHA256_FILE="${ISO_FILE}.sha256"
if [[ -f "${SHA256_FILE}" ]]; then
    EXPECTED_SHA256="$(awk '{print $1}' "${SHA256_FILE}")"
    if [[ "${ISO_SHA256}" == "${EXPECTED_SHA256}" ]]; then
        success "SHA-256 checksum verified."
    else
        warn "SHA-256 mismatch!"
        warn "  Expected: ${EXPECTED_SHA256}"
        warn "  Actual  : ${ISO_SHA256}"
        echo ""
        read -r -p "  The ISO may be corrupt. Continue anyway? [y/N]: " CORRUPT_CONT
        if [[ ! "${CORRUPT_CONT}" =~ ^[Yy]$ ]]; then
            die "Aborted — ISO checksum verification failed."
        fi
    fi
fi

# ---------------------------------------------------------------------------
# Stage 2: List removable devices
# ---------------------------------------------------------------------------
banner "Stage 2: Available USB drives"
echo ""

# Build a list of removable block devices
echo -e "  ${BOLD}Removable devices detected:${RESET}"
echo ""

FOUND_ANY=false
while IFS= read -r dev_path; do
    dev_name="$(basename "${dev_path}")"
    removable_file="/sys/block/${dev_name}/removable"
    [[ -f "${removable_file}" ]] || continue
    [[ "$(cat "${removable_file}")" == "1" ]] || continue

    FOUND_ANY=true
    # Get size, model, transport
    size="$(lsblk -dn -o SIZE "${dev_path}" 2>/dev/null || echo '?')"
    model="$(lsblk -dn -o MODEL "${dev_path}" 2>/dev/null | xargs || echo 'Unknown')"
    tran="$(lsblk -dn -o TRAN "${dev_path}" 2>/dev/null | xargs || echo '?')"
    vendor="$(cat "/sys/block/${dev_name}/device/vendor" 2>/dev/null | xargs || echo '')"

    echo -e "    ${GREEN}${dev_path}${RESET}  ${BOLD}${size}${RESET}  ${vendor} ${model}  [${tran}]"

    # Show partitions
    lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINT "${dev_path}" 2>/dev/null \
        | tail -n +2 \
        | sed 's/^/      /' || true
    echo ""
done < <(lsblk -dpno NAME 2>/dev/null | grep -v loop || true)

if [[ "${FOUND_ANY}" == false ]]; then
    warn "No removable devices detected."
    echo ""
    echo "  All block devices on this system:"
    lsblk -o NAME,SIZE,FSTYPE,LABEL,TRAN,MOUNTPOINT | grep -v loop | sed 's/^/    /' || true
    echo ""
fi

# ---------------------------------------------------------------------------
# Stage 3: Choose target device
# ---------------------------------------------------------------------------
banner "Stage 3: Select target device"

USB_DEV_ARG="${2:-}"

if [[ -n "${USB_DEV_ARG}" ]]; then
    USB_DEV="${USB_DEV_ARG}"
    info "Using specified device: ${USB_DEV}"
else
    echo ""
    read -r -p "  Enter USB device path (e.g. /dev/sdb): " USB_DEV
fi

USB_DEV="${USB_DEV%/}"   # Strip trailing slash

# Validate device exists
if [[ ! -b "${USB_DEV}" ]]; then
    die "Device '${USB_DEV}' does not exist or is not a block device."
fi

# Check it's removable (or warn)
DEV_NAME="$(basename "${USB_DEV}")"
REMOVABLE_PATH="/sys/block/${DEV_NAME}/removable"
if [[ -f "${REMOVABLE_PATH}" ]]; then
    if [[ "$(cat "${REMOVABLE_PATH}")" != "1" ]]; then
        warn "Device '${USB_DEV}' is NOT marked as removable!"
        echo ""
        echo -e "  ${RED}${BOLD}WARNING: This may be your internal hard drive!${RESET}"
        echo -e "  Continuing will ${RED}PERMANENTLY DESTROY${RESET} all data on ${USB_DEV}."
        echo ""
        read -r -p "  Type 'I understand this is not my hard drive' to proceed: " NOT_HDD
        if [[ "${NOT_HDD}" != "I understand this is not my hard drive" ]]; then
            die "Aborted."
        fi
    fi
fi

# Check it's not the system root
ROOT_DEV="$(findmnt -n -o SOURCE / 2>/dev/null | sed 's/[0-9]*$//' || echo '')"
if [[ -n "${ROOT_DEV}" ]] && [[ "${USB_DEV}" == "${ROOT_DEV}" ]]; then
    die "${BOLD}CRITICAL: '${USB_DEV}' is your current system root disk!${RESET}\n  This would destroy your OS. Aborting."
fi

# Check device is large enough for the ISO
DEV_SIZE_BYTES="$(lsblk -bdn -o SIZE "${USB_DEV}" 2>/dev/null || echo 0)"
if [[ ${DEV_SIZE_BYTES} -lt ${ISO_SIZE_BYTES} ]]; then
    DEV_SIZE_GIB="$(echo "scale=2; ${DEV_SIZE_BYTES} / 1024 / 1024 / 1024" | bc 2>/dev/null || echo '?')"
    die "USB drive is too small!\n  ISO size: ${ISO_SIZE_GIB} GiB\n  USB size: ${DEV_SIZE_GIB} GiB\n  Use a larger USB drive."
fi

DEV_SIZE_GIB="$(echo "scale=1; ${DEV_SIZE_BYTES} / 1024 / 1024 / 1024" | bc 2>/dev/null || echo '?')"
DEV_MODEL="$(lsblk -dn -o MODEL "${USB_DEV}" 2>/dev/null | xargs || echo 'Unknown')"

# ---------------------------------------------------------------------------
# Stage 4: Final confirmation
# ---------------------------------------------------------------------------
banner "Stage 4: Confirmation"
echo ""
hr
echo ""
echo -e "  ${RED}${BOLD}  ⚠  THIS WILL ERASE ALL DATA ON THE USB DRIVE  ⚠  ${RESET}"
echo ""
hr
echo ""
echo -e "  ${BOLD}Source ISO :${RESET} ${ISO_FILE}"
echo -e "  ${BOLD}ISO Size   :${RESET} ${ISO_SIZE_GIB} GiB"
echo ""
echo -e "  ${BOLD}Target USB :${RESET} ${USB_DEV}"
echo -e "  ${BOLD}USB Model  :${RESET} ${DEV_MODEL}"
echo -e "  ${BOLD}USB Size   :${RESET} ${DEV_SIZE_GIB} GiB"
echo ""
echo -e "  ${RED}ALL existing data on ${USB_DEV} will be permanently overwritten.${RESET}"
echo ""
echo "  To confirm, type the full device path exactly:"
read -r -p "  > " FINAL_CONFIRM

if [[ "${FINAL_CONFIRM}" != "${USB_DEV}" ]]; then
    die "Confirmation mismatch. Aborting — no changes made."
fi

# ---------------------------------------------------------------------------
# Stage 5: Unmount all partitions on the target
# ---------------------------------------------------------------------------
banner "Stage 5: Unmounting ${USB_DEV}..."

while IFS= read -r part; do
    [[ -z "${part}" ]] && continue
    if findmnt -n "${part}" &>/dev/null; then
        info "Unmounting ${part}..."
        umount -l "${part}" 2>/dev/null && success "Unmounted ${part}" || \
            warn "Could not unmount ${part} (may already be unmounted)"
    fi
done < <(lsblk -lnpo NAME "${USB_DEV}" 2>/dev/null | tail -n +2 || true)

success "All partitions unmounted."

# ---------------------------------------------------------------------------
# Stage 6: Write ISO with dd
# ---------------------------------------------------------------------------
banner "Stage 6: Writing ISO to ${USB_DEV}"
echo ""
info "This will take several minutes depending on your USB drive speed."
info "USB 3.0 drive: ~2-5 min  |  USB 2.0 drive: ~10-20 min"
echo ""

WRITE_START="$(date +%s)"

dd \
    if="${ISO_FILE}" \
    of="${USB_DEV}" \
    bs=4M \
    conv=fsync \
    oflag=direct \
    status=progress

WRITE_END="$(date +%s)"
WRITE_DURATION=$(( WRITE_END - WRITE_START ))
WRITE_SPEED_MBS=""
if [[ ${WRITE_DURATION} -gt 0 ]]; then
    WRITE_SPEED_MBS="$(echo "scale=1; ${ISO_SIZE_BYTES} / ${WRITE_DURATION} / 1024 / 1024" | bc 2>/dev/null || echo '?')"
fi

echo ""
success "dd completed in ${WRITE_DURATION}s${WRITE_SPEED_MBS:+ (avg ${WRITE_SPEED_MBS} MB/s)}."

# ---------------------------------------------------------------------------
# Stage 7: Sync
# ---------------------------------------------------------------------------
banner "Stage 7: Flushing write buffers (sync)"

info "Running sync — please wait, do NOT remove the USB drive..."
sync
success "Kernel write buffers flushed. Safe to verify."

# ---------------------------------------------------------------------------
# Stage 8: Verify
# ---------------------------------------------------------------------------
banner "Stage 8: Verifying write"

info "Comparing first 512 bytes of ISO to USB..."

# Read first 512 bytes from both ISO and USB device and compare
ISO_HEADER="$(dd if="${ISO_FILE}" bs=512 count=1 2>/dev/null | md5sum | awk '{print $1}')"
USB_HEADER="$(dd if="${USB_DEV}" bs=512 count=1 2>/dev/null | md5sum | awk '{print $1}')"

if [[ "${ISO_HEADER}" == "${USB_HEADER}" ]]; then
    success "Verification passed — first 512 bytes match."
else
    error "Verification FAILED!"
    error "  ISO header MD5: ${ISO_HEADER}"
    error "  USB header MD5: ${USB_HEADER}"
    warn "The write may have been incomplete or the drive may be faulty."
    warn "Try writing again, or use a different USB drive."
    echo ""
    # Don't exit 1 here — the data may still be mostly correct;
    # let the user decide if they want to retry.
    read -r -p "  Continue anyway? [y/N]: " VERIFY_CONT
    if [[ ! "${VERIFY_CONT}" =~ ^[Yy]$ ]]; then
        exit 1
    fi
fi

# Also do a deeper spot-check: compare a 1 MiB block from the middle of the ISO
ISO_SIZE_HALF=$(( ISO_SIZE_BYTES / 2 / 4096 * 4096 ))   # align to 4 KiB
if [[ ${ISO_SIZE_HALF} -gt 0 ]]; then
    ISO_MID_MD5="$(dd if="${ISO_FILE}" bs=4096 skip=$(( ISO_SIZE_HALF / 4096 )) count=256 2>/dev/null | md5sum | awk '{print $1}')"
    USB_MID_MD5="$(dd if="${USB_DEV}"  bs=4096 skip=$(( ISO_SIZE_HALF / 4096 )) count=256 2>/dev/null | md5sum | awk '{print $1}')"
    if [[ "${ISO_MID_MD5}" == "${USB_MID_MD5}" ]]; then
        success "Mid-image spot-check passed."
    else
        warn "Mid-image spot-check mismatch — write may be incomplete."
    fi
fi

# Force the kernel to drop any cached partition data and re-read
partprobe "${USB_DEV}" 2>/dev/null || true
sleep 1

# ---------------------------------------------------------------------------
# Stage 9: Summary
# ---------------------------------------------------------------------------
banner "Write complete!"
echo ""
hr
success " OpenGame OS has been written to ${USB_DEV}"
hr
echo ""
echo -e "  ${BOLD}ISO written :${RESET} ${ISO_FILE}"
echo -e "  ${BOLD}Target      :${RESET} ${USB_DEV} (${DEV_MODEL})"
echo -e "  ${BOLD}Write time  :${RESET} ${WRITE_DURATION}s${WRITE_SPEED_MBS:+ @ ${WRITE_SPEED_MBS} MB/s avg}"
echo ""
echo -e "  ${BOLD}How to boot:${RESET}"
echo "    1. Leave the USB drive plugged in."
echo "    2. Restart your computer."
echo "    3. Press the boot menu key during POST:"
echo "       Dell/HP: F12   |  Lenovo: F12  |  ASUS: F8  |  MSI: F11"
echo "       Most others: F10, F11, F12, or ESC — check your BIOS screen"
echo "    4. Select the USB drive from the boot menu."
echo "    5. Choose 'Try OpenGame OS Live' from the GRUB menu."
echo ""

# ---------------------------------------------------------------------------
# Stage 10: Optional — add persistence
# ---------------------------------------------------------------------------
echo -e "  ${BOLD}Persistence (optional):${RESET}"
echo "    Persistence lets your game saves, settings, and downloads"
echo "    survive reboots — your USB drive becomes like a portable OS."
echo ""
read -r -p "  Would you like to add a persistence partition now? [y/N]: " ADD_PERSISTENCE

if [[ "${ADD_PERSISTENCE}" =~ ^[Yy]$ ]]; then
    PERSISTENCE_SCRIPT="${SCRIPT_DIR}/create-persistence.sh"

    if [[ ! -f "${PERSISTENCE_SCRIPT}" ]]; then
        warn "create-persistence.sh not found at ${PERSISTENCE_SCRIPT}"
        warn "You can add persistence later by running:"
        warn "  sudo ./create-persistence.sh ${USB_DEV}"
    else
        echo ""
        echo "  How much space do you want for persistence?"
        echo "  (Leave blank to use all remaining free space)"
        read -r -p "  Size in GiB [all remaining]: " PERSIST_SIZE

        echo ""
        if [[ -n "${PERSIST_SIZE}" ]]; then
            bash "${PERSISTENCE_SCRIPT}" "${USB_DEV}" "${PERSIST_SIZE}"
        else
            bash "${PERSISTENCE_SCRIPT}" "${USB_DEV}"
        fi
    fi
else
    echo ""
    info "You can add persistence later by running:"
    info "  sudo ./create-persistence.sh ${USB_DEV}"
    info "Then boot with the 'Try with Persistence' GRUB option."
fi

echo ""
success "All done! Enjoy OpenGame OS. 🎮"
echo ""
exit 0
