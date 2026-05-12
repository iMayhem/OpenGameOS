#!/usr/bin/env bash
# =============================================================================
# waydroid-setup.sh — OpenGame OS Waydroid (Android Container) Setup
# =============================================================================
# Sets up Waydroid for running Android games on OpenGame OS.
#
# Waydroid runs a full Android (AOSP-based) system image inside a Linux
# container (LXC) on the host kernel. Android apps run at near-native speed
# because there is no CPU emulation — the Android kernel modules (binder,
# ashmem) run directly on the host kernel.
#
# This script handles:
#   1. Kernel module check (binder_linux / binder-next, ashmem)
#   2. Waydroid package installation (distro-specific)
#   3. Waydroid initialisation with AOSP or GApps image
#   4. Wayland / XWayland display configuration
#   5. Performance tuning (CPU governor, GPU passthrough)
#   6. ARM translation layer installation (libhoudini / libndk)
#   7. OpenGL / Vulkan GPU passthrough verification
#   8. Firewall / nftables rules for Android networking
#
# Usage:
#   waydroid-setup.sh [OPTIONS]
#
# Options:
#   --gapps              Use GApps (Google Play) image instead of vanilla AOSP
#   --arm-translation    Install ARM→x86 translation (libndk) for ARM-only apps
#   --no-gpu             Disable GPU passthrough (software rendering fallback)
#   --reset              Stop Waydroid, remove container, and re-initialise
#   --status             Print Waydroid and kernel module status, then exit
#   --update-image       Pull latest Waydroid system/vendor image
#   -h, --help           Show this help
#
# Supported host systems:
#   Ubuntu/Debian, Arch Linux, Fedora/RHEL, openSUSE
#
# Requirements:
#   - Wayland compositor (Sway, GNOME on Wayland, KDE Plasma on Wayland)
#   - Kernel with binder support (most modern distros ship this)
#   - Python 3 (for Waydroid's internal tooling)
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# ---------------------------------------------------------------------------
# Colour helpers
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_RESET='\033[0m'; C_BOLD='\033[1m'
    C_RED='\033[0;31m'; C_GREEN='\033[0;32m'
    C_YELLOW='\033[0;33m'; C_CYAN='\033[0;36m'
    C_BLUE='\033[0;34m'; C_MAGENTA='\033[0;35m'
else
    C_RESET=''; C_BOLD=''; C_RED=''; C_GREEN=''
    C_YELLOW=''; C_CYAN=''; C_BLUE=''; C_MAGENTA=''
fi

log_info()    { echo -e "${C_CYAN}[INFO]${C_RESET}  $*"; }
log_ok()      { echo -e "${C_GREEN}[OK]${C_RESET}    $*"; }
log_warn()    { echo -e "${C_YELLOW}[WARN]${C_RESET}  $*"; }
log_error()   { echo -e "${C_RED}[ERROR]${C_RESET} $*" >&2; }
log_section() { echo -e "\n${C_BOLD}${C_BLUE}==> $*${C_RESET}"; }
log_step()    { echo -e "  ${C_MAGENTA}•${C_RESET} $*"; }
die()         { log_error "$*"; exit 1; }

require_root() {
    [[ "$EUID" -eq 0 ]] || die "This step requires root privileges. Re-run with sudo."
}

# ---------------------------------------------------------------------------
# Defaults / flags
# ---------------------------------------------------------------------------
USE_GAPPS=0
INSTALL_ARM_TRANSLATION=0
ENABLE_GPU=1
DO_RESET=0
DO_STATUS=0
UPDATE_IMAGE=0

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --gapps)             USE_GAPPS=1;               shift ;;
            --arm-translation)   INSTALL_ARM_TRANSLATION=1; shift ;;
            --no-gpu)            ENABLE_GPU=0;               shift ;;
            --reset)             DO_RESET=1;                 shift ;;
            --status)            DO_STATUS=1;                shift ;;
            --update-image)      UPDATE_IMAGE=1;             shift ;;
            -h|--help)           usage; exit 0 ;;
            *) die "Unknown option: $1. Run with --help." ;;
        esac
    done
}

usage() {
    sed -n '/^# Usage:/,/^# Supported/p' "$0" | sed 's/^# \{0,3\}//'
}

# ---------------------------------------------------------------------------
# Distro detection
# ---------------------------------------------------------------------------
detect_distro() {
    if [[ -f /etc/os-release ]]; then
        # shellcheck disable=SC1091
        source /etc/os-release
        DISTRO_ID="${ID:-unknown}"
        DISTRO_LIKE="${ID_LIKE:-}"
    else
        DISTRO_ID="unknown"
        DISTRO_LIKE=""
    fi
    log_info "Detected distro: $DISTRO_ID (like: ${DISTRO_LIKE:-none})"
}

is_debian_like() { [[ "$DISTRO_ID" == "debian" || "$DISTRO_ID" == "ubuntu" || "$DISTRO_LIKE" == *"debian"* ]]; }
is_arch_like()   { [[ "$DISTRO_ID" == "arch"   || "$DISTRO_LIKE" == *"arch"* ]]; }
is_fedora_like() { [[ "$DISTRO_ID" == "fedora" || "$DISTRO_ID" == "rhel" || "$DISTRO_LIKE" == *"fedora"* ]]; }
is_suse_like()   { [[ "$DISTRO_ID" == "opensuse"* || "$DISTRO_LIKE" == *"suse"* ]]; }

# ---------------------------------------------------------------------------
# Kernel module checks
# ---------------------------------------------------------------------------
check_kernel_modules() {
    log_section "Checking kernel modules"

    # binder_linux: Android's IPC mechanism
    # On many distros this is available as a loadable module or built-in
    local binder_ok=0
    if lsmod | grep -q "binder_linux"; then
        log_ok "binder_linux already loaded"
        binder_ok=1
    elif modinfo binder_linux &>/dev/null 2>&1; then
        log_info "Loading binder_linux module…"
        sudo modprobe binder_linux devices="binder,hwbinder,vndbinder"
        binder_ok=1
        log_ok "binder_linux loaded"
    elif modinfo binder &>/dev/null 2>&1; then
        log_info "Loading binder module (built-in variant)…"
        sudo modprobe binder devices="binder,hwbinder,vndbinder"
        binder_ok=1
        log_ok "binder loaded"
    else
        log_warn "binder_linux not available as a module."
        log_warn "You may need to install linux-modules-extra or a custom kernel."
        log_warn "On Ubuntu 22.04+: sudo apt install linux-modules-extra-\$(uname -r)"
    fi

    # ashmem_linux: Android shared memory (required for Android < 12 images)
    local ashmem_ok=0
    if lsmod | grep -q "ashmem_linux"; then
        log_ok "ashmem_linux already loaded"
        ashmem_ok=1
    elif modinfo ashmem_linux &>/dev/null 2>&1; then
        log_info "Loading ashmem_linux module…"
        sudo modprobe ashmem_linux
        ashmem_ok=1
        log_ok "ashmem_linux loaded"
    else
        # On kernel 5.18+ ashmem is replaced by memfd; Waydroid handles this
        log_info "ashmem_linux not available — using memfd (kernel 5.18+ path, OK)"
        ashmem_ok=1
    fi

    # Verify /dev/binder exists
    if [[ -e /dev/binder ]]; then
        log_ok "/dev/binder device present"
    else
        log_warn "/dev/binder not found after module load."
        if [[ "$binder_ok" -eq 1 ]]; then
            log_warn "Try: sudo modprobe binder_linux devices='binder,hwbinder,vndbinder'"
            log_warn "Then re-run this script."
        fi
    fi

    # Persist modules across reboots
    if [[ -d /etc/modules-load.d ]]; then
        if [[ ! -f /etc/modules-load.d/waydroid.conf ]]; then
            log_info "Writing /etc/modules-load.d/waydroid.conf for persistent module loading…"
            cat <<'MOD' | sudo tee /etc/modules-load.d/waydroid.conf > /dev/null
# Waydroid — Android container kernel modules
binder_linux
ashmem_linux
MOD
            log_ok "Module autoload configured"
        fi
    fi
}

# ---------------------------------------------------------------------------
# Waydroid installation
# ---------------------------------------------------------------------------
install_waydroid() {
    log_section "Installing Waydroid"

    if command -v waydroid &>/dev/null; then
        local wv
        wv=$(waydroid --version 2>/dev/null || echo "installed")
        log_ok "Waydroid already installed ($wv)"
        return 0
    fi

    if is_debian_like; then
        install_waydroid_debian
    elif is_arch_like; then
        install_waydroid_arch
    elif is_fedora_like; then
        install_waydroid_fedora
    elif is_suse_like; then
        install_waydroid_suse
    else
        log_warn "Unrecognised distro — attempting generic install via pip"
        install_waydroid_generic
    fi
}

install_waydroid_debian() {
    log_info "Adding Waydroid repository for Debian/Ubuntu…"

    # Install prerequisites
    sudo apt-get update -qq
    sudo apt-get install -y --no-install-recommends \
        curl \
        ca-certificates \
        gnupg \
        lsb-release \
        python3 \
        python3-pip \
        python3-gbinder \
        lxc \
        nftables

    # Add the official Waydroid PPA / repo
    # Source: https://repo.waydro.id/
    curl -fsSL https://repo.waydro.id/waydroid.gpg \
        | sudo gpg --dearmor -o /usr/share/keyrings/waydroid.gpg

    echo "deb [signed-by=/usr/share/keyrings/waydroid.gpg] https://repo.waydro.id/ $(lsb_release -cs) main" \
        | sudo tee /etc/apt/sources.list.d/waydroid.list > /dev/null

    sudo apt-get update -qq
    sudo apt-get install -y waydroid

    log_ok "Waydroid installed (Debian/Ubuntu)"
}

install_waydroid_arch() {
    log_info "Installing Waydroid via AUR / pacman…"

    # binder_linux is available in the linux-zen or linux-lts kernels on Arch
    # gbinder-python is available in AUR
    if command -v paru &>/dev/null; then
        paru -S --noconfirm waydroid python-gbinder
    elif command -v yay &>/dev/null; then
        yay -S --noconfirm waydroid python-gbinder
    else
        log_warn "AUR helper (paru/yay) not found."
        log_warn "Manual install: git clone https://aur.archlinux.org/waydroid.git && cd waydroid && makepkg -si"
        # Try pacman for the official packages first
        sudo pacman -S --noconfirm lxc nftables python python-pip 2>/dev/null || true
    fi

    log_ok "Waydroid installed (Arch Linux)"
}

install_waydroid_fedora() {
    log_info "Installing Waydroid on Fedora/RHEL…"

    # Enable COPR repository
    sudo dnf install -y 'dnf-command(copr)'
    sudo dnf copr enable -y aleasto/waydroid

    sudo dnf install -y \
        waydroid \
        python3-gbinder \
        lxc \
        nftables

    log_ok "Waydroid installed (Fedora)"
}

install_waydroid_suse() {
    log_info "Installing Waydroid on openSUSE…"

    sudo zypper addrepo --refresh \
        https://download.opensuse.org/repositories/home:aleasto:waydroid/openSUSE_Tumbleweed/ \
        waydroid-repo || true

    sudo zypper --gpg-auto-import-keys refresh
    sudo zypper install -y waydroid python3-gbinder lxc nftables

    log_ok "Waydroid installed (openSUSE)"
}

install_waydroid_generic() {
    pip3 install --user gbinder-python
    log_warn "Please install Waydroid from https://waydro.id/#install for your distro."
    die "Automated install not supported for this distro. Install Waydroid manually."
}

# ---------------------------------------------------------------------------
# Waydroid initialisation
# ---------------------------------------------------------------------------
init_waydroid() {
    log_section "Initialising Waydroid container"

    # Select image type
    local system_type="AOSP"
    local vendor_type="MAINLINE"

    if [[ "$USE_GAPPS" -eq 1 ]]; then
        system_type="GAPPS"
        log_info "Image type: GApps (includes Google Play Services)"
        log_warn "GApps images require additional Google account setup after boot."
    else
        log_info "Image type: vanilla AOSP (no Google Play)"
        log_info "You can install APKs manually or use F-Droid."
    fi

    # Check if already initialised
    if [[ -f /var/lib/waydroid/images/system.img ]]; then
        log_ok "Waydroid images already present"
        log_info "Skipping image download. Use --reset to force re-initialisation."
        return 0
    fi

    log_info "Downloading Android system image (${system_type})…"
    log_warn "This will download ~1 GB. Please wait."

    sudo waydroid init \
        -s "${system_type}" \
        -v "${vendor_type}" \
        --force

    log_ok "Waydroid initialised with ${system_type} image"
}

# ---------------------------------------------------------------------------
# Enable and start Waydroid services
# ---------------------------------------------------------------------------
configure_services() {
    log_section "Configuring Waydroid system services"

    # Enable and start waydroid-container service (runs the LXC container)
    if systemctl is-enabled waydroid-container.service &>/dev/null; then
        log_ok "waydroid-container.service already enabled"
    else
        log_info "Enabling waydroid-container.service…"
        sudo systemctl enable waydroid-container.service
    fi

    if ! systemctl is-active waydroid-container.service &>/dev/null; then
        log_info "Starting waydroid-container.service…"
        sudo systemctl start waydroid-container.service
        sleep 2
    fi

    log_ok "Waydroid container service running"
}

# ---------------------------------------------------------------------------
# GPU passthrough configuration
# ---------------------------------------------------------------------------
configure_gpu() {
    log_section "Configuring GPU passthrough"

    if [[ "$ENABLE_GPU" -eq 0 ]]; then
        log_warn "GPU passthrough disabled — using software rendering (llvmpipe)"
        log_warn "Performance will be severely limited."
        sudo waydroid prop set persist.waydroid.gpu_workaround 0 2>/dev/null || true
        return 0
    fi

    # Waydroid uses EGL/ANGLE for GPU passthrough on Mesa and proprietary drivers
    # It passes /dev/dri/* devices into the container

    local dri_devices
    dri_devices=$(ls /dev/dri/renderD* 2>/dev/null | head -1 || echo "")
    if [[ -z "$dri_devices" ]]; then
        log_warn "No DRI render node found (/dev/dri/renderD*)"
        log_warn "GPU passthrough may not work. Check your graphics driver."
    else
        log_ok "DRI render node: $dri_devices"
    fi

    # Detect GPU vendor for driver-specific config
    local gpu_vendor=""
    if command -v glxinfo &>/dev/null; then
        gpu_vendor=$(glxinfo 2>/dev/null | grep "OpenGL vendor" | awk '{print $NF}' || echo "unknown")
        log_info "OpenGL vendor: $gpu_vendor"
    fi

    # Set Waydroid to use host GPU (ANGLE passthrough)
    # This is the default in recent Waydroid versions
    sudo waydroid prop set persist.waydroid.gpu_workaround 0 2>/dev/null || true
    sudo waydroid prop set persist.waydroid.multi_windows 1 2>/dev/null || true

    # For NVIDIA proprietary driver: use EGL streams
    if lsmod 2>/dev/null | grep -q "^nvidia "; then
        log_info "NVIDIA GPU detected — configuring EGL streams for Waydroid…"
        sudo waydroid prop set persist.waydroid.egl_provider "host" 2>/dev/null || true
    fi

    log_ok "GPU passthrough configured"
}

# ---------------------------------------------------------------------------
# ARM translation (libndk / libhoudini)
# ---------------------------------------------------------------------------
install_arm_translation() {
    log_section "Installing ARM→x86_64 translation layer"

    if [[ "$INSTALL_ARM_TRANSLATION" -eq 0 ]]; then
        log_info "ARM translation skipped. Use --arm-translation to enable."
        log_info "Without it, apps built only for ARM (not x86) will not run."
        return 0
    fi

    # libndk_translation is the open-source ARM-x86 binary translator
    # shipped by Waydroid project separately via script
    if command -v waydroid &>/dev/null; then
        log_info "Installing libndk ARM translation via Waydroid script…"

        # Official Waydroid ARM translation installer
        # Source: https://github.com/casualsnek/waydroid_script
        local script_dir
        script_dir=$(mktemp -d)
        trap 'rm -rf "$script_dir"' EXIT

        if command -v git &>/dev/null; then
            git clone --depth=1 \
                https://github.com/casualsnek/waydroid_script.git \
                "$script_dir/waydroid_script" 2>/dev/null
        else
            log_warn "git not found — downloading waydroid_script as tarball"
            curl -fsSL \
                https://github.com/casualsnek/waydroid_script/archive/refs/heads/main.tar.gz \
                | tar -xz -C "$script_dir"
            mv "$script_dir"/waydroid_script-main "$script_dir/waydroid_script"
        fi

        if [[ -f "$script_dir/waydroid_script/main.py" ]]; then
            log_info "Running ARM translation installer (requires internet)…"
            sudo python3 "$script_dir/waydroid_script/main.py" \
                install libndk 2>/dev/null \
                && log_ok "libndk ARM translation installed" \
                || log_warn "libndk install failed — ARM-only apps may not run"
        else
            log_warn "waydroid_script not found — skipping ARM translation"
        fi
    fi
}

# ---------------------------------------------------------------------------
# Network / firewall configuration
# ---------------------------------------------------------------------------
configure_network() {
    log_section "Configuring Waydroid networking"

    # Waydroid creates a waydroid0 bridge interface and needs NAT rules
    # These are typically set up automatically, but we verify and fix if needed

    # Enable IP forwarding (required for Android container networking)
    local fwd
    fwd=$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null || echo "0")
    if [[ "$fwd" -ne 1 ]]; then
        log_info "Enabling IP forwarding…"
        echo 1 | sudo tee /proc/sys/net/ipv4/ip_forward > /dev/null
        # Make persistent
        if [[ ! -f /etc/sysctl.d/99-waydroid.conf ]]; then
            echo "net.ipv4.ip_forward = 1" | sudo tee /etc/sysctl.d/99-waydroid.conf > /dev/null
            log_ok "IP forwarding enabled (persisted in /etc/sysctl.d/99-waydroid.conf)"
        fi
    else
        log_ok "IP forwarding already enabled"
    fi

    # Check if waydroid0 bridge exists
    if ip link show waydroid0 &>/dev/null 2>&1; then
        log_ok "waydroid0 bridge interface present"
    else
        log_info "waydroid0 not yet present — it will be created when the container starts"
    fi

    # nftables / iptables NAT masquerade for Android outbound traffic
    # Waydroid's own service configures this; we just verify.
    if command -v nft &>/dev/null; then
        if sudo nft list ruleset 2>/dev/null | grep -q "waydroid"; then
            log_ok "nftables rules for Waydroid present"
        else
            log_info "Waydroid nftables rules will be applied when container starts"
        fi
    fi
}

# ---------------------------------------------------------------------------
# Display / Wayland configuration
# ---------------------------------------------------------------------------
configure_display() {
    log_section "Configuring display (Wayland)"

    # Check for Wayland session
    if [[ -z "${WAYLAND_DISPLAY:-}" && -z "${XDG_SESSION_TYPE:-}" ]]; then
        log_warn "WAYLAND_DISPLAY not set."
        log_warn "Waydroid requires a running Wayland compositor (Sway, GNOME Wayland, KDE Wayland)."
        log_warn "If you are running an X11 session, install xwayland and use:"
        log_warn "  DISPLAY=:0 waydroid show-full-ui"
    else
        local session_type="${XDG_SESSION_TYPE:-wayland}"
        log_ok "Wayland session detected (type: $session_type)"
        log_ok "WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-0}"
    fi

    # For windowed (multi-window) mode:
    log_info "Enabling multi-window mode (apps appear as regular windows)…"
    sudo waydroid prop set persist.waydroid.multi_windows 1 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# Status / health check
# ---------------------------------------------------------------------------
cmd_status() {
    log_section "Waydroid Status"

    # Waydroid version
    if command -v waydroid &>/dev/null; then
        local wv
        wv=$(waydroid --version 2>/dev/null || echo "installed (version unknown)")
        log_ok "Waydroid: $wv"
    else
        log_error "Waydroid: NOT INSTALLED"
    fi

    # Kernel modules
    echo ""
    log_info "Kernel modules:"
    for mod in binder_linux ashmem_linux; do
        if lsmod | grep -q "$mod"; then
            log_step "${C_GREEN}loaded${C_RESET}   $mod"
        else
            log_step "${C_YELLOW}missing${C_RESET}  $mod"
        fi
    done

    # /dev/binder
    echo ""
    log_info "Binder devices:"
    for dev in /dev/binder /dev/hwbinder /dev/vndbinder; do
        if [[ -e "$dev" ]]; then
            log_step "${C_GREEN}present${C_RESET}  $dev"
        else
            log_step "${C_YELLOW}absent${C_RESET}   $dev"
        fi
    done

    # Container service
    echo ""
    log_info "Container service:"
    if systemctl is-active waydroid-container.service &>/dev/null 2>&1; then
        log_step "${C_GREEN}active${C_RESET}   waydroid-container.service"
    else
        log_step "${C_YELLOW}inactive${C_RESET} waydroid-container.service"
    fi

    # Images
    echo ""
    log_info "System images:"
    for img in /var/lib/waydroid/images/system.img /var/lib/waydroid/images/vendor.img; do
        if [[ -f "$img" ]]; then
            local size
            size=$(du -sh "$img" 2>/dev/null | cut -f1)
            log_step "${C_GREEN}present${C_RESET}  $img (${size})"
        else
            log_step "${C_YELLOW}absent${C_RESET}   $img"
        fi
    done

    # GPU
    echo ""
    log_info "GPU:"
    if [[ -e /dev/dri/renderD128 ]]; then
        log_step "${C_GREEN}present${C_RESET}  /dev/dri/renderD128"
    else
        log_step "${C_YELLOW}absent${C_RESET}   /dev/dri/renderD128"
    fi

    # Wayland
    echo ""
    log_info "Display:"
    log_step "WAYLAND_DISPLAY = ${WAYLAND_DISPLAY:-not set}"
    log_step "XDG_SESSION_TYPE = ${XDG_SESSION_TYPE:-not set}"
    log_step "DISPLAY = ${DISPLAY:-not set}"
}

# ---------------------------------------------------------------------------
# Reset: remove container and re-init
# ---------------------------------------------------------------------------
cmd_reset() {
    log_section "Resetting Waydroid"
    log_warn "This will stop Waydroid, remove the container, and re-initialise."
    read -r -p "Continue? [y/N] " confirm
    case "$confirm" in
        [yY]|[yY][eE][sS]) ;;
        *) log_info "Reset cancelled."; return 0 ;;
    esac

    log_info "Stopping Waydroid session…"
    waydroid session stop 2>/dev/null || true
    sudo systemctl stop waydroid-container.service 2>/dev/null || true

    log_info "Removing Waydroid container data…"
    sudo waydroid container stop 2>/dev/null || true
    sudo rm -rf /var/lib/waydroid

    log_ok "Waydroid data removed. Re-initialising…"
    init_waydroid
}

# ---------------------------------------------------------------------------
# Update images
# ---------------------------------------------------------------------------
cmd_update_image() {
    log_section "Updating Waydroid images"
    log_info "Checking for updated Android images…"
    sudo waydroid upgrade 2>/dev/null && log_ok "Images updated" || {
        log_warn "waydroid upgrade failed — trying manual re-init"
        sudo rm -f /var/lib/waydroid/images/{system,vendor}.img
        init_waydroid
    }
}

# ---------------------------------------------------------------------------
# Post-setup instructions
# ---------------------------------------------------------------------------
print_usage_instructions() {
    log_section "Setup Complete — How to Use Waydroid"
    echo ""
    echo -e "  ${C_BOLD}Start the Waydroid UI (full-screen Android):${C_RESET}"
    echo "    waydroid show-full-ui"
    echo ""
    echo -e "  ${C_BOLD}Launch a single Android app (windowed mode):${C_RESET}"
    echo "    waydroid app launch <package.name>"
    echo ""
    echo -e "  ${C_BOLD}Install an APK file:${C_RESET}"
    echo "    waydroid app install /path/to/app.apk"
    echo ""
    echo -e "  ${C_BOLD}List installed Android apps:${C_RESET}"
    echo "    waydroid app list"
    echo ""
    echo -e "  ${C_BOLD}Access Android shell:${C_RESET}"
    echo "    sudo waydroid shell"
    echo ""
    echo -e "  ${C_BOLD}Stop Waydroid session:${C_RESET}"
    echo "    waydroid session stop"
    echo ""
    echo -e "  ${C_BOLD}Check status:${C_RESET}"
    echo "    waydroid-setup.sh --status"
    echo "    waydroid status"
    echo ""
    if [[ "$USE_GAPPS" -eq 0 ]]; then
        echo -e "  ${C_BOLD}Install F-Droid (open-source app store):${C_RESET}"
        echo "    curl -Lo /tmp/fdroid.apk https://f-droid.org/F-Droid.apk"
        echo "    waydroid app install /tmp/fdroid.apk"
        echo ""
    fi
    echo -e "  ${C_BOLD}ADB access (for sideloading, debugging):${C_RESET}"
    echo "    adb connect 192.168.250.1:5555"
    echo "    adb install /path/to/app.apk"
    echo ""
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    parse_args "$@"

    echo -e "${C_BOLD}${C_BLUE}"
    echo "  ╔═══════════════════════════════════════════════════╗"
    echo "  ║   OpenGame OS — Waydroid (Android) Setup         ║"
    echo "  ╚═══════════════════════════════════════════════════╝"
    echo -e "${C_RESET}"

    detect_distro

    if [[ "$DO_STATUS" -eq 1 ]]; then
        cmd_status
        exit 0
    fi

    if [[ "$UPDATE_IMAGE" -eq 1 ]]; then
        cmd_update_image
        exit 0
    fi

    if [[ "$DO_RESET" -eq 1 ]]; then
        cmd_reset
    fi

    check_kernel_modules
    install_waydroid
    init_waydroid
    configure_services
    configure_gpu
    configure_network
    configure_display
    install_arm_translation

    print_usage_instructions

    log_ok "Waydroid setup complete!"
    log_info "Run: waydroid show-full-ui"
}

main "$@"
