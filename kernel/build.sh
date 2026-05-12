#!/usr/bin/env bash
# =============================================================================
# OpenGame OS — Kernel Build Script
# =============================================================================
#
# Usage:
#   ./build.sh [OPTIONS]
#
# Options:
#   --arch <x86_64|arm64>     Target architecture (default: x86_64)
#   --version <tag>           Kernel version tag, e.g. v6.9.3 (default: latest stable)
#   --jobs <n>                Parallel build jobs (default: nproc)
#   --no-patches              Skip applying patches (use upstream config only)
#   --menuconfig              Open interactive menuconfig before building
#   --clean                   Remove build artifacts before building
#   --install                 Install kernel to /boot and update bootloader
#   --output-dir <path>       Where to place build output (default: ./out)
#   --help                    Show this help message
#
# Examples:
#   ./build.sh
#   ./build.sh --arch arm64 --version v6.9.3 --jobs 16
#   ./build.sh --menuconfig --no-patches
#
# Requirements:
#   - gcc or clang (cross-compiler if targeting non-native arch)
#   - make, bc, flex, bison, libssl-dev, libelf-dev
#   - git, wget or curl
#   - For ARM64 cross-compile: aarch64-linux-gnu-gcc
#
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# =============================================================================
# Color output helpers
# =============================================================================

# Check if stdout is a terminal (disable colors if piped)
if [ -t 1 ]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    CYAN='\033[0;36m'
    BOLD='\033[1m'
    RESET='\033[0m'
else
    RED='' GREEN='' YELLOW='' BLUE='' CYAN='' BOLD='' RESET=''
fi

log_info()    { echo -e "${BLUE}[INFO]${RESET}  $*"; }
log_ok()      { echo -e "${GREEN}[OK]${RESET}    $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${RESET}  $*"; }
log_error()   { echo -e "${RED}[ERROR]${RESET} $*" >&2; }
log_step()    { echo -e "\n${BOLD}${CYAN}==> $*${RESET}"; }
log_section() { echo -e "\n${BOLD}${BLUE}--- $* ---${RESET}\n"; }

# Timestamp prefix for build log file
log_ts() { date '+%Y-%m-%d %H:%M:%S'; }

# =============================================================================
# Error handling
# =============================================================================

BUILD_FAILED=0

cleanup_on_exit() {
    local exit_code=$?
    if [ $exit_code -ne 0 ] || [ $BUILD_FAILED -eq 1 ]; then
        log_error "Build failed (exit code: $exit_code)"
        log_error "Check the log file for details: ${BUILD_LOG}"
        if [ -d "${KERNEL_SRC}" ]; then
            log_warn "Kernel source left at: ${KERNEL_SRC}"
            log_warn "You can re-run with --clean to start fresh"
        fi
        exit 1
    fi
}
trap cleanup_on_exit EXIT

die() {
    BUILD_FAILED=1
    log_error "$*"
    exit 1
}

# Wrapper: run command, tee to log file, exit on failure
run() {
    local desc="$1"; shift
    log_info "$desc"
    if ! "$@" >> "${BUILD_LOG}" 2>&1; then
        die "Command failed: $*\nSee ${BUILD_LOG} for details."
    fi
}

# =============================================================================
# Default configuration
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OGOS_ROOT="$(dirname "${SCRIPT_DIR}")"

# Build parameters (overridable via CLI)
ARCH="x86_64"
KERNEL_VERSION=""          # Empty = auto-detect latest stable
PARALLEL_JOBS="$(nproc)"
APPLY_PATCHES=1
OPEN_MENUCONFIG=0
CLEAN_BUILD=0
INSTALL_KERNEL=0
OUTPUT_DIR="${SCRIPT_DIR}/out"

# Kernel mirror (kernel.org CDN)
KERNEL_MIRROR="https://cdn.kernel.org/pub/linux/kernel"
KERNEL_SRC=""              # Set after version detection
BUILD_LOG="${SCRIPT_DIR}/build-$(date +%Y%m%d-%H%M%S).log"

# Patch directory
PATCHES_DIR="${SCRIPT_DIR}/patches"
CONFIG_DIR="${SCRIPT_DIR}/config"

# =============================================================================
# Argument parsing
# =============================================================================

show_help() {
    grep '^# ' "${BASH_SOURCE[0]}" | head -30 | sed 's/^# //'
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --arch)
            ARCH="${2:?--arch requires a value (x86_64 or arm64)}"
            shift 2
            ;;
        --version)
            KERNEL_VERSION="${2:?--version requires a value}"
            shift 2
            ;;
        --jobs)
            PARALLEL_JOBS="${2:?--jobs requires a number}"
            shift 2
            ;;
        --no-patches)
            APPLY_PATCHES=0
            shift
            ;;
        --menuconfig)
            OPEN_MENUCONFIG=1
            shift
            ;;
        --clean)
            CLEAN_BUILD=1
            shift
            ;;
        --install)
            INSTALL_KERNEL=1
            shift
            ;;
        --output-dir)
            OUTPUT_DIR="${2:?--output-dir requires a path}"
            shift 2
            ;;
        --help|-h)
            show_help
            ;;
        *)
            die "Unknown option: $1  (try --help)"
            ;;
    esac
done

# Validate architecture
case "${ARCH}" in
    x86_64|arm64) ;;
    *) die "Unsupported architecture: ${ARCH}. Use x86_64 or arm64." ;;
esac

# =============================================================================
# Architecture-specific settings
# =============================================================================

case "${ARCH}" in
    x86_64)
        KERNEL_ARCH="x86_64"
        CROSS_COMPILE=""        # Native build assumed
        MAKE_IMAGE="bzImage"
        CONFIG_FILE="${CONFIG_DIR}/ogos-x86_64.config"
        INSTALL_IMAGE="arch/x86/boot/bzImage"
        ;;
    arm64)
        KERNEL_ARCH="arm64"
        # Detect cross-compiler
        if command -v aarch64-linux-gnu-gcc &>/dev/null; then
            CROSS_COMPILE="aarch64-linux-gnu-"
        elif command -v aarch64-unknown-linux-gnu-gcc &>/dev/null; then
            CROSS_COMPILE="aarch64-unknown-linux-gnu-"
        elif [[ "$(uname -m)" == "aarch64" ]]; then
            CROSS_COMPILE=""    # Native ARM64 build
        else
            die "ARM64 cross-compiler not found. Install: apt install gcc-aarch64-linux-gnu"
        fi
        MAKE_IMAGE="Image.gz"
        CONFIG_FILE="${CONFIG_DIR}/ogos-arm64.config"
        INSTALL_IMAGE="arch/arm64/boot/Image.gz"
        ;;
esac

# =============================================================================
# Dependency checks
# =============================================================================

log_section "Checking build dependencies"

REQUIRED_TOOLS=(make gcc flex bison bc git wget openssl)
OPTIONAL_TOOLS=(clang lld pahole dwarves)
MISSING_REQUIRED=()
MISSING_OPTIONAL=()

for tool in "${REQUIRED_TOOLS[@]}"; do
    if ! command -v "${tool}" &>/dev/null; then
        MISSING_REQUIRED+=("${tool}")
    else
        log_ok "${tool} found: $(command -v "${tool}")"
    fi
done

for tool in "${OPTIONAL_TOOLS[@]}"; do
    if ! command -v "${tool}" &>/dev/null; then
        MISSING_OPTIONAL+=("${tool}")
    else
        log_ok "${tool} found: $(command -v "${tool}")"
    fi
done

if [ ${#MISSING_REQUIRED[@]} -gt 0 ]; then
    log_error "Missing required tools: ${MISSING_REQUIRED[*]}"
    log_error "On Debian/Ubuntu: apt install build-essential bc flex bison libssl-dev libelf-dev git wget"
    log_error "On Fedora/RHEL:   dnf install gcc make bc flex bison openssl-devel elfutils-libelf-devel git wget"
    die "Please install missing dependencies and retry."
fi

if [ ${#MISSING_OPTIONAL[@]} -gt 0 ]; then
    log_warn "Optional tools not found (build will proceed): ${MISSING_OPTIONAL[*]}"
fi

# Check for required header files
for header in /usr/include/openssl/ssl.h /usr/include/elf.h; do
    if [ ! -f "${header}" ]; then
        log_warn "Header not found: ${header} — install libssl-dev / elfutils-libelf-devel"
    fi
done

log_ok "All required dependencies satisfied."

# =============================================================================
# Kernel version detection
# =============================================================================

log_section "Resolving kernel version"

resolve_latest_stable() {
    # kernel.org releases.json — parse latest stable version
    local releases_url="https://www.kernel.org/releases.json"
    local version

    if command -v curl &>/dev/null; then
        version=$(curl -fsSL "${releases_url}" | grep -o '"version": *"[^"]*"' | grep -v 'mainline\|rc\|next' | head -1 | grep -o '[0-9][0-9.]*')
    elif command -v wget &>/dev/null; then
        version=$(wget -qO- "${releases_url}" | grep -o '"version": *"[^"]*"' | grep -v 'mainline\|rc\|next' | head -1 | grep -o '[0-9][0-9.]*')
    else
        die "Neither curl nor wget found — cannot fetch kernel version."
    fi

    if [ -z "${version}" ]; then
        die "Failed to detect latest stable kernel version from kernel.org"
    fi

    echo "${version}"
}

if [ -z "${KERNEL_VERSION}" ]; then
    log_info "No version specified — fetching latest stable from kernel.org..."
    KERNEL_VERSION="$(resolve_latest_stable)"
    log_ok "Resolved latest stable kernel version: ${KERNEL_VERSION}"
else
    # Strip leading 'v' if present
    KERNEL_VERSION="${KERNEL_VERSION#v}"
    log_ok "Using specified kernel version: ${KERNEL_VERSION}"
fi

# Extract major version (e.g., 6.9.3 -> 6)
KERNEL_MAJOR="${KERNEL_VERSION%%.*}"
# Extract x.y (e.g., 6.9.3 -> 6.9)
KERNEL_XY="${KERNEL_VERSION%.*}"
# Source tarball
KERNEL_TARBALL="linux-${KERNEL_VERSION}.tar.xz"
KERNEL_TARBALL_URL="${KERNEL_MIRROR}/v${KERNEL_MAJOR}.x/${KERNEL_TARBALL}"
KERNEL_SRC="${SCRIPT_DIR}/src/linux-${KERNEL_VERSION}"

log_info "Kernel tarball URL : ${KERNEL_TARBALL_URL}"
log_info "Kernel source dir  : ${KERNEL_SRC}"

# =============================================================================
# Setup output directories
# =============================================================================

mkdir -p "${OUTPUT_DIR}"
mkdir -p "$(dirname "${KERNEL_SRC}")"
exec > >(tee -a "${BUILD_LOG}") 2>&1

log_info "Build log: ${BUILD_LOG}"
log_info "Output dir: ${OUTPUT_DIR}"

# =============================================================================
# Clean previous build
# =============================================================================

if [ "${CLEAN_BUILD}" -eq 1 ]; then
    log_step "Cleaning previous build artifacts"

    if [ -d "${KERNEL_SRC}" ]; then
        log_info "Removing kernel source: ${KERNEL_SRC}"
        rm -rf "${KERNEL_SRC}"
    fi

    if [ -d "${OUTPUT_DIR}" ]; then
        log_info "Removing output dir: ${OUTPUT_DIR}"
        rm -rf "${OUTPUT_DIR}"
        mkdir -p "${OUTPUT_DIR}"
    fi

    log_ok "Clean complete."
fi

# =============================================================================
# Download kernel source
# =============================================================================

log_step "Fetching Linux ${KERNEL_VERSION} source"

TARBALL_PATH="${SCRIPT_DIR}/src/${KERNEL_TARBALL}"
TARBALL_SIG_PATH="${TARBALL_PATH}.sign"
TARBALL_SIG_URL="${KERNEL_TARBALL_URL}.sign"

if [ -d "${KERNEL_SRC}" ]; then
    log_warn "Source directory already exists: ${KERNEL_SRC}"
    log_warn "Skipping download. Use --clean to force re-download."
else
    # Download tarball if not already cached
    if [ ! -f "${TARBALL_PATH}" ]; then
        log_info "Downloading ${KERNEL_TARBALL}..."
        if command -v wget &>/dev/null; then
            wget --progress=bar:force --timeout=60 --tries=3 \
                 -O "${TARBALL_PATH}" \
                 "${KERNEL_TARBALL_URL}" \
                 || die "Failed to download kernel tarball from ${KERNEL_TARBALL_URL}"
        else
            curl -fL --progress-bar --retry 3 \
                 -o "${TARBALL_PATH}" \
                 "${KERNEL_TARBALL_URL}" \
                 || die "Failed to download kernel tarball from ${KERNEL_TARBALL_URL}"
        fi
        log_ok "Downloaded: ${TARBALL_PATH}"
    else
        log_ok "Tarball already cached: ${TARBALL_PATH}"
    fi

    # Verify PGP signature if gpg is available
    if command -v gpg &>/dev/null; then
        log_info "Verifying PGP signature..."
        if [ ! -f "${TARBALL_SIG_PATH}" ]; then
            wget -qO "${TARBALL_SIG_PATH}" "${TARBALL_SIG_URL}" \
                || { log_warn "Could not download .sign file — skipping verification"; }
        fi
        if [ -f "${TARBALL_SIG_PATH}" ]; then
            # Import kernel signing keys (Greg KH + Linus Torvalds)
            gpg --keyserver hkps://keys.openpgp.org \
                --recv-keys \
                    647F28654894E3BD457199BE38DBBDC86092693E \
                    ABAF11C65A2970B130ABE3C479BE3E4300411886 \
                2>/dev/null || log_warn "Could not import kernel signing keys (offline?)"
            if gpg --verify "${TARBALL_SIG_PATH}" "${TARBALL_PATH}" 2>/dev/null; then
                log_ok "PGP signature verified successfully."
            else
                log_warn "PGP verification failed or keys not trusted — proceeding anyway."
                log_warn "For production use, verify the tarball manually."
            fi
        fi
    else
        log_warn "gpg not found — skipping PGP verification (install gnupg2 for this check)"
    fi

    # Extract source
    log_info "Extracting ${KERNEL_TARBALL}..."
    mkdir -p "${KERNEL_SRC}"
    tar -xf "${TARBALL_PATH}" -C "${SCRIPT_DIR}/src" \
        || die "Extraction failed. Tarball may be corrupt — delete it and retry."
    log_ok "Extracted to: ${KERNEL_SRC}"
fi

# =============================================================================
# Apply patches
# =============================================================================

if [ "${APPLY_PATCHES}" -eq 1 ]; then
    log_step "Applying OpenGame OS kernel patches"

    if [ ! -d "${PATCHES_DIR}" ]; then
        log_warn "Patches directory not found: ${PATCHES_DIR}"
        log_warn "Skipping patch application."
    else
        # Collect all .patch files, sorted numerically
        mapfile -t PATCH_FILES < <(find "${PATCHES_DIR}" -maxdepth 1 -name '*.patch' | sort)

        if [ ${#PATCH_FILES[@]} -eq 0 ]; then
            log_warn "No .patch files found in ${PATCHES_DIR} — skipping."
        else
            log_info "Found ${#PATCH_FILES[@]} patch(es) to apply."
            PATCH_FAIL_COUNT=0

            for patch_file in "${PATCH_FILES[@]}"; do
                patch_name="$(basename "${patch_file}")"
                log_info "  Applying: ${patch_name}"

                # Dry-run first to detect conflicts before modifying tree
                if ! patch -p1 --dry-run -d "${KERNEL_SRC}" < "${patch_file}" >> "${BUILD_LOG}" 2>&1; then
                    log_error "  FAILED dry-run: ${patch_name}"
                    log_error "  This patch does not apply cleanly to Linux ${KERNEL_VERSION}."
                    log_error "  It may need rebasing. Check ${BUILD_LOG} for details."
                    PATCH_FAIL_COUNT=$((PATCH_FAIL_COUNT + 1))
                    continue
                fi

                # Apply for real
                if patch -p1 -d "${KERNEL_SRC}" < "${patch_file}" >> "${BUILD_LOG}" 2>&1; then
                    log_ok "  Applied: ${patch_name}"
                else
                    log_error "  FAILED to apply: ${patch_name}"
                    PATCH_FAIL_COUNT=$((PATCH_FAIL_COUNT + 1))
                fi
            done

            if [ "${PATCH_FAIL_COUNT}" -gt 0 ]; then
                log_warn "${PATCH_FAIL_COUNT} patch(es) failed. Build will continue with remaining patches."
                log_warn "See ${BUILD_LOG} for details. Consider running with --no-patches to build unpatched."
            else
                log_ok "All ${#PATCH_FILES[@]} patches applied successfully."
            fi
        fi
    fi
else
    log_warn "Patch application skipped (--no-patches specified)."
fi

# =============================================================================
# Kernel configuration
# =============================================================================

log_step "Configuring kernel for ${ARCH}"

if [ ! -f "${CONFIG_FILE}" ]; then
    die "Kernel config not found: ${CONFIG_FILE}"
fi

# Copy our config as the base
log_info "Copying config: ${CONFIG_FILE} -> ${KERNEL_SRC}/.config"
cp "${CONFIG_FILE}" "${KERNEL_SRC}/.config"

# Run olddefconfig to fill in any new/missing options with their defaults
# This is safe — it does not prompt, it just defaults unset options.
log_info "Running make olddefconfig to fill new options with defaults..."
make -C "${KERNEL_SRC}" \
    ARCH="${KERNEL_ARCH}" \
    CROSS_COMPILE="${CROSS_COMPILE}" \
    olddefconfig \
    >> "${BUILD_LOG}" 2>&1 \
    || die "make olddefconfig failed"
log_ok "Configuration complete."

# Open menuconfig if requested (interactive — must be on a TTY)
if [ "${OPEN_MENUCONFIG}" -eq 1 ]; then
    log_step "Opening menuconfig (interactive)"
    if [ ! -t 0 ]; then
        log_warn "stdin is not a TTY — skipping menuconfig (cannot run interactively)"
    else
        make -C "${KERNEL_SRC}" \
            ARCH="${KERNEL_ARCH}" \
            CROSS_COMPILE="${CROSS_COMPILE}" \
            menuconfig \
            || die "menuconfig failed"
        log_ok "menuconfig closed. Continuing with modified config."
    fi
fi

# Save the final .config to our output dir for reference
mkdir -p "${OUTPUT_DIR}/config"
cp "${KERNEL_SRC}/.config" "${OUTPUT_DIR}/config/final-${ARCH}.config"
log_info "Final config saved: ${OUTPUT_DIR}/config/final-${ARCH}.config"

# =============================================================================
# Build the kernel
# =============================================================================

log_step "Building Linux ${KERNEL_VERSION} for ${ARCH} (${PARALLEL_JOBS} jobs)"

BUILD_START_TS="$(date +%s)"

# Build the main kernel image
log_info "Building kernel image (${MAKE_IMAGE})..."
make -C "${KERNEL_SRC}" \
    ARCH="${KERNEL_ARCH}" \
    CROSS_COMPILE="${CROSS_COMPILE}" \
    -j"${PARALLEL_JOBS}" \
    "${MAKE_IMAGE}" \
    >> "${BUILD_LOG}" 2>&1 \
    || die "Kernel image build failed. Check ${BUILD_LOG}"

log_ok "Kernel image built."

# Build kernel modules
log_info "Building kernel modules..."
make -C "${KERNEL_SRC}" \
    ARCH="${KERNEL_ARCH}" \
    CROSS_COMPILE="${CROSS_COMPILE}" \
    -j"${PARALLEL_JOBS}" \
    modules \
    >> "${BUILD_LOG}" 2>&1 \
    || die "Module build failed. Check ${BUILD_LOG}"

log_ok "Kernel modules built."

BUILD_END_TS="$(date +%s)"
BUILD_DURATION=$((BUILD_END_TS - BUILD_START_TS))
BUILD_MINS=$((BUILD_DURATION / 60))
BUILD_SECS=$((BUILD_DURATION % 60))

log_ok "Build completed in ${BUILD_MINS}m ${BUILD_SECS}s"

# =============================================================================
# Install modules into output dir
# =============================================================================

log_step "Installing modules to output directory"

MODULES_INSTALL_DIR="${OUTPUT_DIR}/modules"
mkdir -p "${MODULES_INSTALL_DIR}"

make -C "${KERNEL_SRC}" \
    ARCH="${KERNEL_ARCH}" \
    CROSS_COMPILE="${CROSS_COMPILE}" \
    INSTALL_MOD_PATH="${MODULES_INSTALL_DIR}" \
    modules_install \
    >> "${BUILD_LOG}" 2>&1 \
    || die "modules_install failed"

log_ok "Modules installed to: ${MODULES_INSTALL_DIR}"

# =============================================================================
# Copy kernel image and system map to output directory
# =============================================================================

log_step "Copying build artifacts to output directory"

BOOT_OUTPUT="${OUTPUT_DIR}/boot"
mkdir -p "${BOOT_OUTPUT}"

# Kernel image
KERNEL_IMAGE_SRC="${KERNEL_SRC}/${INSTALL_IMAGE}"
KERNEL_IMAGE_DEST="${BOOT_OUTPUT}/vmlinuz-${KERNEL_VERSION}-ogos-${ARCH}"

if [ -f "${KERNEL_IMAGE_SRC}" ]; then
    cp "${KERNEL_IMAGE_SRC}" "${KERNEL_IMAGE_DEST}"
    log_ok "Kernel image: ${KERNEL_IMAGE_DEST}"
else
    die "Kernel image not found at expected path: ${KERNEL_IMAGE_SRC}"
fi

# System.map
SYSMAP_SRC="${KERNEL_SRC}/System.map"
SYSMAP_DEST="${BOOT_OUTPUT}/System.map-${KERNEL_VERSION}-ogos-${ARCH}"
if [ -f "${SYSMAP_SRC}" ]; then
    cp "${SYSMAP_SRC}" "${SYSMAP_DEST}"
    log_ok "System.map: ${SYSMAP_DEST}"
fi

# .config (for reference)
CONFIG_DEST="${BOOT_OUTPUT}/config-${KERNEL_VERSION}-ogos-${ARCH}"
cp "${KERNEL_SRC}/.config" "${CONFIG_DEST}"
log_ok "Kernel config: ${CONFIG_DEST}"

# =============================================================================
# Build initramfs with dracut (optional, skip if dracut not available)
# =============================================================================

log_step "Building initramfs"

INITRD_DEST="${BOOT_OUTPUT}/initrd.img-${KERNEL_VERSION}-ogos-${ARCH}"

if command -v dracut &>/dev/null; then
    log_info "Using dracut to build initramfs..."
    dracut \
        --force \
        --kver "${KERNEL_VERSION}" \
        --kmoddir "${MODULES_INSTALL_DIR}/lib/modules/${KERNEL_VERSION}" \
        --add "base fs-lib kernel-modules rootfs-block" \
        --add "drm" \
        --omit "plymouth" \
        --compress "zstd" \
        --ro-mnt \
        "${INITRD_DEST}" \
        >> "${BUILD_LOG}" 2>&1 \
        && log_ok "initramfs built: ${INITRD_DEST}" \
        || log_warn "dracut failed — initramfs not built. You will need to build it separately."
elif command -v mkinitramfs &>/dev/null; then
    log_info "Using mkinitramfs to build initramfs..."
    mkinitramfs \
        -k "${KERNEL_VERSION}" \
        -d "${MODULES_INSTALL_DIR}/lib/modules/${KERNEL_VERSION}" \
        -o "${INITRD_DEST}" \
        >> "${BUILD_LOG}" 2>&1 \
        && log_ok "initramfs built: ${INITRD_DEST}" \
        || log_warn "mkinitramfs failed — initramfs not built."
else
    log_warn "Neither dracut nor mkinitramfs found — initramfs not built."
    log_warn "You will need to build it separately before the system can boot."
fi

# =============================================================================
# Optional: Install to /boot and update GRUB
# =============================================================================

if [ "${INSTALL_KERNEL}" -eq 1 ]; then
    log_step "Installing kernel to /boot"

    if [ "$(id -u)" -ne 0 ]; then
        die "--install requires root privileges. Re-run with sudo."
    fi

    BOOT_DEST="/boot"

    # Install kernel image
    install -v -m 644 "${KERNEL_IMAGE_DEST}" "${BOOT_DEST}/vmlinuz-ogos-${ARCH}" \
        || die "Failed to copy kernel to ${BOOT_DEST}"

    # Install System.map
    install -v -m 644 "${SYSMAP_DEST}" "${BOOT_DEST}/System.map-ogos-${ARCH}"

    # Install config
    install -v -m 644 "${CONFIG_DEST}" "${BOOT_DEST}/config-ogos-${ARCH}"

    # Install initrd if it was built
    if [ -f "${INITRD_DEST}" ]; then
        install -v -m 644 "${INITRD_DEST}" "${BOOT_DEST}/initrd.img-ogos-${ARCH}"
    fi

    # Install modules to system
    log_info "Installing modules to /lib/modules..."
    make -C "${KERNEL_SRC}" \
        ARCH="${KERNEL_ARCH}" \
        CROSS_COMPILE="${CROSS_COMPILE}" \
        INSTALL_MOD_PATH="" \
        modules_install \
        >> "${BUILD_LOG}" 2>&1 \
        || log_warn "System-level modules_install failed — modules may not be installed."

    log_ok "Kernel installed to ${BOOT_DEST}"

    # Update GRUB (x86_64 only)
    if [ "${ARCH}" = "x86_64" ]; then
        if command -v update-grub &>/dev/null; then
            log_info "Updating GRUB..."
            update-grub >> "${BUILD_LOG}" 2>&1 \
                && log_ok "GRUB updated." \
                || log_warn "update-grub failed — update GRUB manually."
        elif command -v grub-mkconfig &>/dev/null; then
            log_info "Running grub-mkconfig..."
            grub-mkconfig -o /boot/grub/grub.cfg >> "${BUILD_LOG}" 2>&1 \
                && log_ok "GRUB config regenerated." \
                || log_warn "grub-mkconfig failed."
        else
            log_warn "GRUB update tool not found — update GRUB manually."
            log_warn "Copy bootloader/grub/ogos.cfg entries to your GRUB config."
        fi
    fi
fi

# =============================================================================
# Build summary
# =============================================================================

log_section "Build Summary"

echo -e "  ${BOLD}Architecture:${RESET}   ${ARCH}"
echo -e "  ${BOLD}Kernel version:${RESET} ${KERNEL_VERSION}"
echo -e "  ${BOLD}Patches applied:${RESET} $([ "${APPLY_PATCHES}" -eq 1 ] && echo "Yes" || echo "No (--no-patches)")"
echo -e "  ${BOLD}Build time:${RESET}     ${BUILD_MINS}m ${BUILD_SECS}s"
echo -e "  ${BOLD}Output dir:${RESET}     ${OUTPUT_DIR}"
echo -e "  ${BOLD}Build log:${RESET}      ${BUILD_LOG}"
echo ""
echo -e "  ${BOLD}Artifacts:${RESET}"
for f in "${BOOT_OUTPUT}"/*; do
    size="$(du -sh "$f" 2>/dev/null | cut -f1)"
    echo -e "    ${GREEN}✓${RESET} $(basename "$f")  (${size})"
done
echo ""

if [ "${INSTALL_KERNEL}" -eq 1 ]; then
    log_ok "Kernel installed to /boot. Reboot to use OpenGame OS kernel ${KERNEL_VERSION}."
else
    log_ok "Build complete. Use --install (with sudo) to install to /boot."
    log_info "To manually install:"
    log_info "  cp ${KERNEL_IMAGE_DEST} /boot/"
    log_info "  cp ${INITRD_DEST} /boot/  (if built)"
    log_info "  update-grub  (or add entry to GRUB manually)"
fi

exit 0
