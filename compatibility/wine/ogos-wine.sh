#!/usr/bin/env bash
# =============================================================================
# ogos-wine.sh — OpenGame OS Wine Prefix Setup & Game Launcher
# =============================================================================
# Sets up a fully-optimized Wine prefix for gaming with:
#   - DXVK        (DirectX 9/10/11 → Vulkan translation)
#   - VKD3D-Proton (DirectX 12 → Vulkan translation)
#   - esync       (eventfd-based synchronization, replaces wineserver mutexes)
#   - fsync       (futex-based synchronization, kernel 5.16+, faster than esync)
#   - MangoHud    (optional in-game performance overlay)
#   - GameMode    (optional CPU/GPU governor optimizations)
#
# Usage:
#   ogos-wine.sh [OPTIONS] [-- <wine executable and args>]
#
# Options:
#   -p, --prefix <path>     Wine prefix directory (default: ~/.wine-ogos)
#   -a, --arch <arch>       Prefix architecture: win32 | win64 (default: win64)
#   -d, --dxvk <path>       Path to DXVK tarball or extracted dir (auto-download if absent)
#   -v, --vkd3d <path>      Path to VKD3D-Proton tarball or extracted dir
#   -w, --wine <path>       Path to Wine binary to use (default: system wine)
#   -g, --game <exe>        Windows executable to launch after setup
#   --no-dxvk               Skip DXVK installation
#   --no-vkd3d              Skip VKD3D-Proton installation
#   --no-esync              Disable esync
#   --no-fsync              Disable fsync (fall back to esync)
#   --no-mangohud           Disable MangoHud overlay even if installed
#   --no-gamemode           Disable GameMode even if installed
#   --reset                 Delete and recreate the prefix from scratch
#   --info                  Print detected runtime info and exit
#   -h, --help              Show this help message
#
# Examples:
#   # Create/update default prefix, install DXVK + VKD3D-Proton:
#   ogos-wine.sh
#
#   # Launch a game through the configured prefix:
#   ogos-wine.sh --game "/path/to/game.exe"
#
#   # Use a custom prefix and skip VKD3D-Proton:
#   ogos-wine.sh --prefix ~/games/mygame-prefix --no-vkd3d --game "game.exe"
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# ---------------------------------------------------------------------------
# Colour helpers
# ---------------------------------------------------------------------------
if [[ -t 1 ]]; then
    C_RESET='\033[0m'
    C_BOLD='\033[1m'
    C_RED='\033[0;31m'
    C_GREEN='\033[0;32m'
    C_YELLOW='\033[0;33m'
    C_CYAN='\033[0;36m'
    C_BLUE='\033[0;34m'
else
    C_RESET=''; C_BOLD=''; C_RED=''; C_GREEN=''; C_YELLOW=''; C_CYAN=''; C_BLUE=''
fi

log_info()    { echo -e "${C_CYAN}[INFO]${C_RESET}  $*"; }
log_ok()      { echo -e "${C_GREEN}[OK]${C_RESET}    $*"; }
log_warn()    { echo -e "${C_YELLOW}[WARN]${C_RESET}  $*"; }
log_error()   { echo -e "${C_RED}[ERROR]${C_RESET} $*" >&2; }
log_section() { echo -e "\n${C_BOLD}${C_BLUE}==> $*${C_RESET}"; }
die()         { log_error "$*"; exit 1; }

# ---------------------------------------------------------------------------
# Versioned defaults for auto-download (update these as new releases land)
# ---------------------------------------------------------------------------
DXVK_VERSION="${OGOS_DXVK_VERSION:-2.3.1}"
VKD3D_VERSION="${OGOS_VKD3D_VERSION:-2.12}"

DXVK_RELEASE_URL="https://github.com/doitsujin/dxvk/releases/download/v${DXVK_VERSION}/dxvk-${DXVK_VERSION}.tar.gz"
VKD3D_RELEASE_URL="https://github.com/HansKristian-Work/vkd3d-proton/releases/download/v${VKD3D_VERSION}/vkd3d-proton-${VKD3D_VERSION}.tar.zst"

CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/ogos/wine"

# ---------------------------------------------------------------------------
# Defaults
# ---------------------------------------------------------------------------
WINE_PREFIX="${WINEPREFIX:-$HOME/.wine-ogos}"
WINE_ARCH="win64"
WINE_BIN=""          # empty → detect from PATH
DXVK_PATH=""
VKD3D_PATH=""
GAME_EXE=""
USE_DXVK=1
USE_VKD3D=1
USE_ESYNC=1
USE_FSYNC=1
USE_MANGOHUD=1
USE_GAMEMODE=1
DO_RESET=0
DO_INFO=0

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -p|--prefix)    WINE_PREFIX="$2";  shift 2 ;;
            -a|--arch)      WINE_ARCH="$2";    shift 2 ;;
            -d|--dxvk)      DXVK_PATH="$2";   shift 2 ;;
            -v|--vkd3d)     VKD3D_PATH="$2";  shift 2 ;;
            -w|--wine)      WINE_BIN="$2";     shift 2 ;;
            -g|--game)      GAME_EXE="$2";     shift 2 ;;
            --no-dxvk)      USE_DXVK=0;        shift   ;;
            --no-vkd3d)     USE_VKD3D=0;       shift   ;;
            --no-esync)     USE_ESYNC=0;        shift   ;;
            --no-fsync)     USE_FSYNC=0;        shift   ;;
            --no-mangohud)  USE_MANGOHUD=0;     shift   ;;
            --no-gamemode)  USE_GAMEMODE=0;     shift   ;;
            --reset)        DO_RESET=1;         shift   ;;
            --info)         DO_INFO=1;          shift   ;;
            -h|--help)      usage; exit 0 ;;
            --)             shift; GAME_EXE="${1:-}"; break ;;
            *)              die "Unknown option: $1. Run with --help for usage." ;;
        esac
    done
}

usage() {
    sed -n '/^# Usage:/,/^# ===/p' "$0" | sed 's/^# \{0,3\}//'
}

# ---------------------------------------------------------------------------
# Dependency checks
# ---------------------------------------------------------------------------
require_bin() {
    local bin="$1"
    if ! command -v "$bin" &>/dev/null; then
        die "Required tool not found: ${bin}. Please install it and retry."
    fi
}

check_dependencies() {
    log_section "Checking dependencies"

    require_bin wine
    require_bin wineboot
    require_bin wineserver
    require_bin winetricks

    # Optional but strongly recommended
    for optional in curl wget tar zstd vulkaninfo glxinfo; do
        if command -v "$optional" &>/dev/null; then
            log_ok "$optional found"
        else
            log_warn "$optional not found (optional, some features may be limited)"
        fi
    done
}

# ---------------------------------------------------------------------------
# System / capability detection
# ---------------------------------------------------------------------------
detect_wine_version() {
    if [[ -n "$WINE_BIN" ]]; then
        WINE_CMD="$WINE_BIN"
    else
        WINE_CMD="$(command -v wine)"
    fi
    WINE_VERSION=$("$WINE_CMD" --version 2>/dev/null | head -1 || echo "unknown")
    log_info "Wine binary  : $WINE_CMD"
    log_info "Wine version : $WINE_VERSION"
}

detect_kernel_sync() {
    local kernel
    kernel=$(uname -r)
    log_info "Kernel: $kernel"

    # fsync requires kernel ≥ 5.16 (futex_waitv syscall #449)
    if [[ $(uname -r | awk -F'[.-]' '{printf "%03d%03d", $1, $2}') -ge 005016 ]]; then
        log_ok "Kernel supports fsync (futex_waitv)"
        FSYNC_AVAILABLE=1
    else
        log_warn "Kernel < 5.16 — fsync unavailable, falling back to esync"
        FSYNC_AVAILABLE=0
        USE_FSYNC=0
    fi

    # esync: check open file descriptor limit
    local fd_limit
    fd_limit=$(ulimit -n 2>/dev/null || echo 0)
    if [[ "$fd_limit" -lt 524288 ]]; then
        log_warn "Open file descriptor limit is ${fd_limit} (recommended ≥ 524288 for esync)."
        log_warn "Run: ulimit -n 524288  or add to /etc/security/limits.conf:"
        log_warn "  * hard nofile 524288"
        log_warn "  * soft nofile 524288"
        if [[ "$fd_limit" -lt 4096 ]]; then
            log_warn "Limit too low — disabling esync to avoid crashes."
            USE_ESYNC=0
        fi
    else
        log_ok "File descriptor limit OK (${fd_limit})"
    fi
}

detect_vulkan() {
    if command -v vulkaninfo &>/dev/null; then
        local vk_version
        vk_version=$(vulkaninfo --summary 2>/dev/null | grep "Vulkan Instance Version" | awk '{print $NF}' || echo "unknown")
        log_info "Vulkan instance version: $vk_version"

        # Check for a discrete or integrated GPU exposed via Vulkan
        if vulkaninfo --summary 2>/dev/null | grep -q "GPU id"; then
            log_ok "Vulkan-capable GPU detected"
            VULKAN_OK=1
        else
            log_warn "No Vulkan GPU detected — DXVK/VKD3D-Proton will not function"
            VULKAN_OK=0
        fi
    else
        log_warn "vulkaninfo not installed — cannot verify Vulkan support"
        VULKAN_OK=1   # optimistic: proceed anyway
    fi
}

detect_optional_tools() {
    if command -v mangohud &>/dev/null && [[ "$USE_MANGOHUD" -eq 1 ]]; then
        MANGOHUD_CMD="mangohud"
        log_ok "MangoHud found"
    else
        MANGOHUD_CMD=""
        [[ "$USE_MANGOHUD" -eq 1 ]] && log_warn "MangoHud not found (install for performance overlay)"
    fi

    if command -v gamemoderun &>/dev/null && [[ "$USE_GAMEMODE" -eq 1 ]]; then
        GAMEMODE_CMD="gamemoderun"
        log_ok "GameMode found"
    else
        GAMEMODE_CMD=""
        [[ "$USE_GAMEMODE" -eq 1 ]] && log_warn "GameMode not found (install for CPU/GPU governor tweaks)"
    fi
}

print_runtime_info() {
    log_section "OpenGame OS Wine Runtime Information"
    detect_wine_version
    detect_kernel_sync
    detect_vulkan
    detect_optional_tools
    echo ""
    log_info "Wine prefix   : $WINE_PREFIX"
    log_info "Prefix arch   : $WINE_ARCH"
    log_info "DXVK          : $([ "$USE_DXVK"    -eq 1 ] && echo enabled  || echo disabled)"
    log_info "VKD3D-Proton  : $([ "$USE_VKD3D"   -eq 1 ] && echo enabled  || echo disabled)"
    log_info "esync         : $([ "$USE_ESYNC"   -eq 1 ] && echo enabled  || echo disabled)"
    log_info "fsync         : $([ "$USE_FSYNC"   -eq 1 ] && echo enabled  || echo disabled)"
    log_info "MangoHud      : $([ -n "$MANGOHUD_CMD"   ] && echo enabled  || echo disabled)"
    log_info "GameMode      : $([ -n "$GAMEMODE_CMD"   ] && echo enabled  || echo disabled)"
}

# ---------------------------------------------------------------------------
# Wine prefix management
# ---------------------------------------------------------------------------
init_prefix() {
    log_section "Initialising Wine prefix: $WINE_PREFIX"

    if [[ "$DO_RESET" -eq 1 && -d "$WINE_PREFIX" ]]; then
        log_warn "Resetting prefix — deleting $WINE_PREFIX"
        rm -rf "$WINE_PREFIX"
    fi

    export WINEPREFIX="$WINE_PREFIX"
    export WINEARCH="$WINE_ARCH"

    # Silence wineboot GUI splash
    export WINEDLLOVERRIDES="mscoree,mshtml="
    export DISPLAY="${DISPLAY:-:0}"

    if [[ ! -d "$WINE_PREFIX/drive_c" ]]; then
        log_info "Creating new Wine prefix (arch=$WINE_ARCH)…"
        wineboot --init 2>/dev/null
        # Wait for wineserver to finish initialising
        wineserver --wait
        log_ok "Prefix created"
    else
        log_ok "Prefix already exists, updating…"
        wineboot --update 2>/dev/null
        wineserver --wait
    fi

    # Disable unnecessary Wine services that add latency
    log_info "Disabling unused Wine services (winemenubuilder, etc.)…"
    export WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d"

    # Enable CSMT (Command Stream Multi-Threading) via registry
    log_info "Enabling CSMT (Command Stream Multi-Threading)…"
    wine reg add "HKCU\\Software\\Wine\\Direct3D" /v csmt /t REG_DWORD /d 1 /f 2>/dev/null || true

    # Set Windows version to Windows 10 for maximum compatibility
    log_info "Setting emulated Windows version to Windows 10…"
    wine reg add "HKCU\\Software\\Wine" /v Version /t REG_SZ /d "win10" /f 2>/dev/null || true
    winetricks -q win10 2>/dev/null || true

    # Install common redistributables silently
    log_info "Installing Visual C++ Redistributables and runtime components…"
    winetricks -q --unattended \
        vcrun2019 \
        d3dx9 \
        d3dcompiler_47 \
        2>/dev/null || log_warn "Some winetricks components may have failed — continuing"

    wineserver --wait
    log_ok "Wine prefix initialised"
}

# ---------------------------------------------------------------------------
# DXVK installation
# ---------------------------------------------------------------------------
download_dxvk() {
    mkdir -p "$CACHE_DIR"
    local tarball="$CACHE_DIR/dxvk-${DXVK_VERSION}.tar.gz"

    if [[ ! -f "$tarball" ]]; then
        log_info "Downloading DXVK ${DXVK_VERSION}…"
        if command -v curl &>/dev/null; then
            curl -fsSL --retry 3 --retry-delay 2 -o "$tarball" "$DXVK_RELEASE_URL"
        elif command -v wget &>/dev/null; then
            wget -q --tries=3 -O "$tarball" "$DXVK_RELEASE_URL"
        else
            die "Neither curl nor wget found — cannot download DXVK."
        fi
        log_ok "Downloaded DXVK ${DXVK_VERSION}"
    else
        log_info "Using cached DXVK tarball: $tarball"
    fi

    DXVK_PATH="$CACHE_DIR/dxvk-${DXVK_VERSION}"
    if [[ ! -d "$DXVK_PATH" ]]; then
        log_info "Extracting DXVK…"
        tar -xzf "$tarball" -C "$CACHE_DIR"
        # Normalise directory name in case it differs across releases
        local extracted
        extracted=$(tar -tzf "$tarball" 2>/dev/null | head -1 | cut -d/ -f1)
        [[ "$extracted" != "dxvk-${DXVK_VERSION}" ]] && mv "$CACHE_DIR/$extracted" "$DXVK_PATH"
        log_ok "DXVK extracted to $DXVK_PATH"
    fi
}

install_dxvk() {
    log_section "Installing DXVK ${DXVK_VERSION}"

    [[ "$VULKAN_OK" -eq 0 ]] && { log_warn "Skipping DXVK — no Vulkan GPU"; return; }

    [[ -z "$DXVK_PATH" ]] && download_dxvk

    # Resolve to extracted directory if given as tarball
    if [[ -f "$DXVK_PATH" ]]; then
        local tmp_dir
        tmp_dir=$(mktemp -d)
        tar -xzf "$DXVK_PATH" -C "$tmp_dir"
        DXVK_PATH="$tmp_dir/$(ls "$tmp_dir" | head -1)"
    fi

    [[ ! -d "$DXVK_PATH" ]] && die "DXVK path is not a directory: $DXVK_PATH"

    local setup_script="$DXVK_PATH/setup_dxvk.sh"
    if [[ -x "$setup_script" ]]; then
        log_info "Running DXVK setup script…"
        WINEPREFIX="$WINE_PREFIX" WINEARCH="$WINE_ARCH" bash "$setup_script" install --symlink 2>/dev/null
    else
        # Manual DLL copy fallback
        log_info "Installing DXVK DLLs manually…"
        local sys32="$WINE_PREFIX/drive_c/windows/system32"
        local sys64="$WINE_PREFIX/drive_c/windows/syswow64"

        [[ "$WINE_ARCH" == "win64" ]] && install_dxvk_dlls "$DXVK_PATH/x64" "$sys32"
        install_dxvk_dlls "$DXVK_PATH/x32" "$sys64"

        # Register overrides in the Wine registry
        for dll in d3d9 d3d10core d3d11 dxgi; do
            wine reg add "HKCU\\Software\\Wine\\DllOverrides" /v "$dll" /t REG_SZ /d "native" /f 2>/dev/null || true
        done
    fi

    # Configure DXVK async pipeline compilation (reduces stutter)
    configure_dxvk_conf

    wineserver --wait
    log_ok "DXVK installed"
}

install_dxvk_dlls() {
    local src_dir="$1"
    local dst_dir="$2"
    mkdir -p "$dst_dir"
    for dll in d3d9.dll d3d10core.dll d3d11.dll dxgi.dll; do
        if [[ -f "$src_dir/$dll" ]]; then
            cp -f "$src_dir/$dll" "$dst_dir/$dll"
            log_info "  installed $dll → $dst_dir"
        fi
    done
}

configure_dxvk_conf() {
    local conf_dir="${XDG_CONFIG_HOME:-$HOME/.config}/dxvk"
    local conf_file="$conf_dir/dxvk.conf"
    mkdir -p "$conf_dir"

    # Only write if it doesn't already exist
    if [[ ! -f "$conf_file" ]]; then
        log_info "Writing DXVK global config to $conf_file"
        cat > "$conf_file" <<'DXVK_CONF'
# DXVK configuration — OpenGame OS defaults
# Reference: https://github.com/doitsujin/dxvk/blob/master/dxvk.conf

# Async pipeline compilation:
# Compiles shaders on background threads to reduce stutter.
# NOTE: may cause brief visual artifacts during first-time shader compilation.
dxvk.enableAsync = True

# State cache: persist compiled pipelines across game runs
dxvk.enableStateCache = True

# HUD: set to "fps" for a lightweight overlay, or "full" for everything
# Can also be controlled at runtime via DXVK_HUD env var
dxvk.hud = 0

# Frame rate limit (0 = unlimited, let the game or compositor handle it)
dxvk.maxFrameRate = 0

# Memory limits (0 = no limit, uses all available VRAM)
dxvk.maxDeviceMemory = 0

# Shader dump path (leave empty unless debugging)
# dxvk.shaderDumpPath = /tmp/dxvk-shaders

# Use adapter with most VRAM (useful on multi-GPU systems)
dxvk.useRawSsbo = Auto
DXVK_CONF
    else
        log_info "Existing DXVK config found at $conf_file — skipping overwrite"
    fi
}

# ---------------------------------------------------------------------------
# VKD3D-Proton installation
# ---------------------------------------------------------------------------
download_vkd3d() {
    mkdir -p "$CACHE_DIR"
    local tarball="$CACHE_DIR/vkd3d-proton-${VKD3D_VERSION}.tar.zst"

    if [[ ! -f "$tarball" ]]; then
        log_info "Downloading VKD3D-Proton ${VKD3D_VERSION}…"
        if command -v curl &>/dev/null; then
            curl -fsSL --retry 3 --retry-delay 2 -o "$tarball" "$VKD3D_RELEASE_URL"
        elif command -v wget &>/dev/null; then
            wget -q --tries=3 -O "$tarball" "$VKD3D_RELEASE_URL"
        else
            die "Neither curl nor wget found — cannot download VKD3D-Proton."
        fi
        log_ok "Downloaded VKD3D-Proton ${VKD3D_VERSION}"
    else
        log_info "Using cached VKD3D-Proton tarball: $tarball"
    fi

    VKD3D_PATH="$CACHE_DIR/vkd3d-proton-${VKD3D_VERSION}"
    if [[ ! -d "$VKD3D_PATH" ]]; then
        log_info "Extracting VKD3D-Proton…"
        if command -v zstd &>/dev/null; then
            tar -I zstd -xf "$tarball" -C "$CACHE_DIR"
        else
            die "zstd not found — required to extract VKD3D-Proton .tar.zst archive. Install zstd."
        fi
        local extracted
        extracted=$(tar -I zstd -tf "$tarball" 2>/dev/null | head -1 | cut -d/ -f1)
        [[ "$extracted" != "vkd3d-proton-${VKD3D_VERSION}" ]] && mv "$CACHE_DIR/$extracted" "$VKD3D_PATH"
        log_ok "VKD3D-Proton extracted to $VKD3D_PATH"
    fi
}

install_vkd3d() {
    log_section "Installing VKD3D-Proton ${VKD3D_VERSION}"

    [[ "$VULKAN_OK" -eq 0 ]] && { log_warn "Skipping VKD3D-Proton — no Vulkan GPU"; return; }

    [[ -z "$VKD3D_PATH" ]] && download_vkd3d

    if [[ -f "$VKD3D_PATH" ]]; then
        local tmp_dir
        tmp_dir=$(mktemp -d)
        tar -I zstd -xf "$VKD3D_PATH" -C "$tmp_dir"
        VKD3D_PATH="$tmp_dir/$(ls "$tmp_dir" | head -1)"
    fi

    [[ ! -d "$VKD3D_PATH" ]] && die "VKD3D-Proton path is not a directory: $VKD3D_PATH"

    local setup_script="$VKD3D_PATH/setup_vkd3d_proton.sh"
    if [[ -x "$setup_script" ]]; then
        log_info "Running VKD3D-Proton setup script…"
        WINEPREFIX="$WINE_PREFIX" WINEARCH="$WINE_ARCH" bash "$setup_script" install 2>/dev/null
    else
        log_info "Installing VKD3D-Proton DLLs manually…"
        local sys32="$WINE_PREFIX/drive_c/windows/system32"
        local sys64="$WINE_PREFIX/drive_c/windows/syswow64"

        [[ "$WINE_ARCH" == "win64" ]] && {
            mkdir -p "$sys32"
            cp -f "$VKD3D_PATH/x64/d3d12.dll"      "$sys32/d3d12.dll"      2>/dev/null || true
            cp -f "$VKD3D_PATH/x64/d3d12core.dll"  "$sys32/d3d12core.dll"  2>/dev/null || true
        }
        mkdir -p "$sys64"
        cp -f "$VKD3D_PATH/x86/d3d12.dll"      "$sys64/d3d12.dll"      2>/dev/null || true
        cp -f "$VKD3D_PATH/x86/d3d12core.dll"  "$sys64/d3d12core.dll"  2>/dev/null || true

        # Register DLL overrides
        for dll in d3d12 d3d12core; do
            wine reg add "HKCU\\Software\\Wine\\DllOverrides" /v "$dll" /t REG_SZ /d "native" /f 2>/dev/null || true
        done
    fi

    wineserver --wait
    log_ok "VKD3D-Proton installed"
}

# ---------------------------------------------------------------------------
# Build the environment for Wine execution
# ---------------------------------------------------------------------------
build_wine_env() {
    log_section "Configuring Wine environment"

    # --- Core Wine settings ---
    export WINEPREFIX="$WINE_PREFIX"
    export WINEARCH="$WINE_ARCH"

    # Suppress Wine debug noise (ERR+FIXME for crash diagnosis only)
    export WINEDEBUG="${WINEDEBUG:--all+err+fixme}"

    # Do not allow Wine to write .desktop files / update menus
    export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-mscoree,mshtml=;winemenubuilder.exe=d}"

    # --- Synchronisation primitives ---
    if [[ "$USE_FSYNC" -eq 1 && "${FSYNC_AVAILABLE:-0}" -eq 1 ]]; then
        export WINEFSYNC=1
        export WINEESYNC=0      # fsync supersedes esync
        log_ok "Synchronisation: fsync (futex_waitv)"
    elif [[ "$USE_ESYNC" -eq 1 ]]; then
        export WINEESYNC=1
        export WINEFSYNC=0
        log_ok "Synchronisation: esync (eventfd)"
    else
        export WINEESYNC=0
        export WINEFSYNC=0
        log_warn "Synchronisation: default (wineserver — slow)"
    fi

    # --- DXVK tuning ---
    if [[ "$USE_DXVK" -eq 1 ]]; then
        # State-cache directory (persist shader pipelines between sessions)
        local dxvk_state="${XDG_CACHE_HOME:-$HOME/.cache}/ogos/dxvk-state"
        mkdir -p "$dxvk_state"
        export DXVK_STATE_CACHE_PATH="$dxvk_state"
        export DXVK_STATE_CACHE=1

        # Log level: none | error | warn | info | debug
        export DXVK_LOG_LEVEL="${DXVK_LOG_LEVEL:-warn}"

        # Async shader compilation (matches dxvk.conf setting)
        export DXVK_ASYNC=1
    fi

    # --- VKD3D-Proton tuning ---
    if [[ "$USE_VKD3D" -eq 1 ]]; then
        # Pipeline library cache
        local vkd3d_cache="${XDG_CACHE_HOME:-$HOME/.cache}/ogos/vkd3d-state"
        mkdir -p "$vkd3d_cache"
        export VKD3D_SHADER_CACHE_PATH="$vkd3d_cache"

        # Feature flags: enable DXR (ray tracing) if available, mesh shaders
        export VKD3D_CONFIG="${VKD3D_CONFIG:-dxr,dxr11,nodxr_validation}"

        # Descriptor pool sizing (increase for DX12-heavy games)
        export VKD3D_DESCRIPTOR_QA_LOG=""    # disable QA log in production
        export VKD3D_VULKAN_DEVICE=0         # use first (primary) Vulkan device
    fi

    # --- Audio: prefer PipeWire/ALSA, avoid PulseAudio latency ---
    export WINEASIO_DRIVER="${WINEASIO_DRIVER:-}"

    # --- GPU selection (for PRIME / multi-GPU laptops) ---
    # Uncomment and set to your discrete GPU index if needed:
    # export DRI_PRIME=1                  # RADV/Mesa: use discrete AMD/Intel
    # export __NV_PRIME_RENDER_OFFLOAD=1  # NVIDIA: offload to dGPU
    # export __GLX_VENDOR_LIBRARY_NAME=nvidia

    # --- Reduce Mesa/RADV overhead ---
    export mesa_glthread=true
    export RADV_PERFTEST="${RADV_PERFTEST:-aco,ngg,sam}"   # ACO compiler + NGG + Smart Access Memory
    export ANV_QUEUE_THREAD_DISABLE=0

    # --- NVIDIA performance mode (if nvidia driver is loaded) ---
    if lsmod 2>/dev/null | grep -q "^nvidia "; then
        export __GL_SHADER_DISK_CACHE=1
        export __GL_SHADER_DISK_CACHE_PATH="${XDG_CACHE_HOME:-$HOME/.cache}/ogos/gl-shader-cache"
        mkdir -p "$__GL_SHADER_DISK_CACHE_PATH"
        export __GL_THREADED_OPTIMIZATIONS=1
    fi

    log_ok "Wine environment configured"
}

# ---------------------------------------------------------------------------
# Launch wrapper
# ---------------------------------------------------------------------------
launch_game() {
    local exe="$1"
    log_section "Launching: $exe"

    # Build the command prefix (gamemode, mangohud, wine)
    local cmd=()

    [[ -n "$GAMEMODE_CMD"  ]] && cmd+=("$GAMEMODE_CMD")
    [[ -n "$MANGOHUD_CMD"  ]] && cmd+=("$MANGOHUD_CMD")

    cmd+=("$WINE_CMD" "$exe")

    log_info "Command: ${cmd[*]}"
    echo ""

    exec "${cmd[@]}"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    parse_args "$@"

    echo -e "${C_BOLD}${C_BLUE}"
    echo "  ╔═══════════════════════════════════════════════╗"
    echo "  ║       OpenGame OS — Wine Setup & Launcher     ║"
    echo "  ╚═══════════════════════════════════════════════╝"
    echo -e "${C_RESET}"

    check_dependencies
    detect_wine_version
    detect_kernel_sync
    detect_vulkan
    detect_optional_tools

    if [[ "$DO_INFO" -eq 1 ]]; then
        print_runtime_info
        exit 0
    fi

    init_prefix

    [[ "$USE_DXVK"   -eq 1 ]] && install_dxvk
    [[ "$USE_VKD3D"  -eq 1 ]] && install_vkd3d

    build_wine_env

    if [[ -n "$GAME_EXE" ]]; then
        launch_game "$GAME_EXE"
    else
        log_section "Setup complete"
        log_ok "Wine prefix is ready at: $WINE_PREFIX"
        log_info "To launch a game:"
        log_info "  $0 --game /path/to/game.exe"
        log_info ""
        log_info "Or manually using the configured environment:"
        log_info "  WINEPREFIX=$WINE_PREFIX WINEESYNC=$WINEESYNC WINEFSYNC=$WINEFSYNC wine /path/to/game.exe"
    fi
}

main "$@"
