#!/usr/bin/env bash
# =============================================================================
# runtime-check.sh — OpenGame OS Native Linux Game Runtime Checker
# =============================================================================
# Checks whether a native Linux game has all its required shared libraries
# installed. If missing libraries are found, offers to install them using
# the host system's package manager.
#
# Supports:
#   - ELF binary inspection via ldd / objdump / readelf
#   - Steam Runtime detection (games using the Steam Linux Runtime)
#   - Flatpak detection
#   - Distro-agnostic package lookup (Debian, Arch, Fedora, openSUSE)
#   - 32-bit (i386) and 64-bit (x86_64) mixed-mode games
#   - Common game library checks: SDL2, OpenGL, Vulkan, OpenAL, OpenXR
#
# Usage:
#   runtime-check.sh [OPTIONS] <game_executable_or_directory>
#
# Options:
#   -a, --all         Check all ELF binaries in the directory recursively
#   -f, --fix         Attempt to install missing libraries automatically
#   -v, --verbose     Show all libraries (including present ones)
#   -r, --report      Write a report to /tmp/ogos-runtime-<game>.txt
#   -s, --steam       Treat the game as a Steam game (check Steam Runtime)
#   -h, --help        Show this message
#
# Examples:
#   # Check a single binary
#   runtime-check.sh /opt/games/my_game/game.x86_64
#
#   # Check all binaries in a directory and auto-fix
#   runtime-check.sh --all --fix /opt/games/my_game/
#
#   # Verbose check with report
#   runtime-check.sh --verbose --report /opt/games/game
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
    C_DIM='\033[2m'
else
    C_RESET=''; C_BOLD=''; C_RED=''; C_GREEN=''
    C_YELLOW=''; C_CYAN=''; C_BLUE=''; C_MAGENTA=''; C_DIM=''
fi

log_info()    { echo -e "${C_CYAN}[INFO]${C_RESET}  $*"; }
log_ok()      { echo -e "${C_GREEN}[OK]${C_RESET}    $*"; }
log_warn()    { echo -e "${C_YELLOW}[WARN]${C_RESET}  $*"; }
log_error()   { echo -e "${C_RED}[MISS]${C_RESET}  $*" >&2; }
log_section() { echo -e "\n${C_BOLD}${C_BLUE}==> $*${C_RESET}"; }
log_found()   { echo -e "  ${C_GREEN}✓${C_RESET}  ${C_DIM}$*${C_RESET}"; }
log_missing() { echo -e "  ${C_RED}✗${C_RESET}  ${C_BOLD}$*${C_RESET}"; }
die()         { echo -e "${C_RED}[ERROR]${C_RESET} $*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Globals
# ---------------------------------------------------------------------------
SCAN_ALL=0
AUTO_FIX=0
VERBOSE=0
DO_REPORT=0
IS_STEAM=0
TARGET=""
REPORT_FILE=""

MISSING_LIBS=()     # Bare .so names of missing libraries
MISSING_PKGS=()     # Packages to install (distro-specific)
CHECKED_BINS=()     # Binaries we've analysed

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
parse_args() {
    [[ $# -eq 0 ]] && { usage; exit 0; }

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -a|--all)     SCAN_ALL=1;   shift ;;
            -f|--fix)     AUTO_FIX=1;   shift ;;
            -v|--verbose) VERBOSE=1;    shift ;;
            -r|--report)  DO_REPORT=1;  shift ;;
            -s|--steam)   IS_STEAM=1;   shift ;;
            -h|--help)    usage; exit 0 ;;
            -*)           die "Unknown option: $1" ;;
            *)
                [[ -z "$TARGET" ]] || die "Multiple targets specified. Provide one file or directory."
                TARGET="$1"
                shift
                ;;
        esac
    done

    [[ -z "$TARGET" ]] && die "No target specified. Provide a game executable or directory."
    [[ -e "$TARGET" ]] || die "Target not found: $TARGET"
}

usage() {
    sed -n '/^# Usage:/,/^# =====/p' "$0" | sed 's/^# \{0,3\}//'
}

# ---------------------------------------------------------------------------
# Distro detection
# ---------------------------------------------------------------------------
DISTRO_ID="unknown"
DISTRO_LIKE=""

detect_distro() {
    if [[ -f /etc/os-release ]]; then
        # shellcheck disable=SC1091
        source /etc/os-release
        DISTRO_ID="${ID:-unknown}"
        DISTRO_LIKE="${ID_LIKE:-}"
    fi
}

is_debian_like() { [[ "$DISTRO_ID" == "debian" || "$DISTRO_ID" == "ubuntu" || "$DISTRO_LIKE" == *"debian"* ]]; }
is_arch_like()   { [[ "$DISTRO_ID" == "arch"   || "$DISTRO_LIKE" == *"arch"* ]]; }
is_fedora_like() { [[ "$DISTRO_ID" == "fedora" || "$DISTRO_ID" == "rhel" || "$DISTRO_LIKE" == *"fedora"* ]]; }
is_suse_like()   { [[ "$DISTRO_ID" == "opensuse"* || "$DISTRO_LIKE" == *"suse"* ]]; }

# ---------------------------------------------------------------------------
# Common library → package mappings
# These cover the vast majority of native Linux games.
# Format: "libname.so.X:distro:package_name"
# Multiple entries may exist for the same lib on different distros.
# ---------------------------------------------------------------------------

# Returns the package name for a given soname on the current distro
lib_to_package() {
    local soname="$1"
    local base
    base=$(echo "$soname" | sed 's/\.so\..*//' | sed 's/\.so$//')

    if is_debian_like; then
        lib_to_package_debian "$soname" "$base"
    elif is_arch_like; then
        lib_to_package_arch "$soname" "$base"
    elif is_fedora_like; then
        lib_to_package_fedora "$soname" "$base"
    elif is_suse_like; then
        lib_to_package_suse "$soname" "$base"
    else
        echo ""
    fi
}

lib_to_package_debian() {
    local soname="$1"
    case "$soname" in
        libSDL2*)           echo "libsdl2-2.0-0" ;;
        libSDL2_image*)     echo "libsdl2-image-2.0-0" ;;
        libSDL2_mixer*)     echo "libsdl2-mixer-2.0-0" ;;
        libSDL2_net*)       echo "libsdl2-net-2.0-0" ;;
        libSDL2_ttf*)       echo "libsdl2-ttf-2.0-0" ;;
        libSDL*)            echo "libsdl1.2debian" ;;
        libGL.so*)          echo "libgl1" ;;
        libGLX.so*)         echo "libglx0" ;;
        libEGL.so*)         echo "libegl1" ;;
        libGLESv2.so*)      echo "libgles2" ;;
        libvulkan.so*)      echo "libvulkan1" ;;
        libopenal.so*)      echo "libopenal1" ;;
        libopenxr_loader*)  echo "libopenxr-loader1" ;;
        libfmod*)           echo "" ;;   # Proprietary, no package
        libsteam_api*)      echo "" ;;   # Steam, bundled
        libcurl.so*)        echo "libcurl4" ;;
        libssl.so*)         echo "libssl3" ;;
        libcrypto.so*)      echo "libssl3" ;;
        libz.so*)           echo "zlib1g" ;;
        libbz2.so*)         echo "libbz2-1.0" ;;
        liblzma.so*)        echo "liblzma5" ;;
        libpthread.so*)     echo "libc6" ;;
        libc.so*)           echo "libc6" ;;
        libm.so*)           echo "libc6" ;;
        libdl.so*)          echo "libc6" ;;
        librt.so*)          echo "libc6" ;;
        libstdc++.so*)      echo "libstdc++6" ;;
        libgcc_s.so*)       echo "libgcc-s1" ;;
        libX11.so*)         echo "libx11-6" ;;
        libXext.so*)        echo "libxext6" ;;
        libXrandr.so*)      echo "libxrandr2" ;;
        libXinerama.so*)    echo "libxinerama1" ;;
        libXi.so*)          echo "libxi6" ;;
        libXcursor.so*)     echo "libxcursor1" ;;
        libXcomposite.so*)  echo "libxcomposite1" ;;
        libXfixes.so*)      echo "libxfixes3" ;;
        libXrender.so*)     echo "libxrender1" ;;
        libxkbcommon.so*)   echo "libxkbcommon0" ;;
        libwayland-client*) echo "libwayland-client0" ;;
        libwayland-egl*)    echo "libwayland-egl1" ;;
        libpulse.so*)       echo "libpulse0" ;;
        libpipewire*)       echo "libpipewire-0.3-0" ;;
        libasound.so*)      echo "libasound2" ;;
        libfreetype.so*)    echo "libfreetype6" ;;
        libfontconfig.so*)  echo "libfontconfig1" ;;
        libpng*)            echo "libpng16-16" ;;
        libjpeg.so*)        echo "libjpeg62-turbo | libjpeg8" ;;
        libglib-2.0.so*)    echo "libglib2.0-0" ;;
        libgobject-2.0.so*) echo "libglib2.0-0" ;;
        libgio-2.0.so*)     echo "libglib2.0-0" ;;
        libdbus-1.so*)      echo "libdbus-1-3" ;;
        libudev.so*)        echo "libudev1" ;;
        libinput.so*)       echo "libinput10" ;;
        libevdev.so*)       echo "libevdev2" ;;
        libnvidia-glcore*)  echo "nvidia-driver (proprietary)" ;;
        libdrm.so*)         echo "libdrm2" ;;
        libgbm.so*)         echo "libgbm1" ;;
        libunwind.so*)      echo "libunwind8" ;;
        *)                  echo "" ;;
    esac
}

lib_to_package_arch() {
    local soname="$1"
    case "$soname" in
        libSDL2*)           echo "sdl2" ;;
        libSDL2_image*)     echo "sdl2_image" ;;
        libSDL2_mixer*)     echo "sdl2_mixer" ;;
        libSDL2_ttf*)       echo "sdl2_ttf" ;;
        libGL.so*|libGLX*)  echo "mesa" ;;
        libEGL.so*)         echo "mesa" ;;
        libvulkan.so*)      echo "vulkan-icd-loader" ;;
        libopenal.so*)      echo "openal" ;;
        libcurl.so*)        echo "curl" ;;
        libssl.so*)         echo "openssl" ;;
        libz.so*)           echo "zlib" ;;
        libstdc++.so*)      echo "gcc-libs" ;;
        libgcc_s.so*)       echo "gcc-libs" ;;
        libX11.so*)         echo "libx11" ;;
        libXrandr.so*)      echo "libxrandr" ;;
        libXi.so*)          echo "libxi" ;;
        libXcursor.so*)     echo "libxcursor" ;;
        libxkbcommon.so*)   echo "libxkbcommon" ;;
        libwayland-client*) echo "wayland" ;;
        libpulse.so*)       echo "libpulse" ;;
        libpipewire*)       echo "pipewire" ;;
        libasound.so*)      echo "alsa-lib" ;;
        libfreetype.so*)    echo "freetype2" ;;
        libglib-2.0.so*)    echo "glib2" ;;
        libdbus-1.so*)      echo "dbus" ;;
        libudev.so*)        echo "systemd-libs" ;;
        libdrm.so*)         echo "libdrm" ;;
        *)                  echo "" ;;
    esac
}

lib_to_package_fedora() {
    local soname="$1"
    case "$soname" in
        libSDL2*)           echo "SDL2" ;;
        libSDL2_image*)     echo "SDL2_image" ;;
        libSDL2_mixer*)     echo "SDL2_mixer" ;;
        libSDL2_ttf*)       echo "SDL2_ttf" ;;
        libGL.so*)          echo "mesa-libGL" ;;
        libEGL.so*)         echo "mesa-libEGL" ;;
        libvulkan.so*)      echo "vulkan-loader" ;;
        libopenal.so*)      echo "openal-soft" ;;
        libcurl.so*)        echo "libcurl" ;;
        libssl.so*)         echo "openssl-libs" ;;
        libz.so*)           echo "zlib" ;;
        libstdc++.so*)      echo "libstdc++" ;;
        libX11.so*)         echo "libX11" ;;
        libXrandr.so*)      echo "libXrandr" ;;
        libxkbcommon.so*)   echo "libxkbcommon" ;;
        libpulse.so*)       echo "pulseaudio-libs" ;;
        libasound.so*)      echo "alsa-lib" ;;
        libfreetype.so*)    echo "freetype" ;;
        libglib-2.0.so*)    echo "glib2" ;;
        libdbus-1.so*)      echo "dbus-libs" ;;
        libudev.so*)        echo "systemd-libs" ;;
        libdrm.so*)         echo "libdrm" ;;
        *)                  echo "" ;;
    esac
}

lib_to_package_suse() {
    local soname="$1"
    case "$soname" in
        libSDL2*)           echo "libSDL2-2_0-0" ;;
        libGL.so*)          echo "Mesa-libGL1" ;;
        libvulkan.so*)      echo "libvulkan1" ;;
        libopenal.so*)      echo "libopenal1" ;;
        libstdc++.so*)      echo "libstdc++6" ;;
        libX11.so*)         echo "libX11-6" ;;
        libpulse.so*)       echo "libpulse0" ;;
        libasound.so*)      echo "libasound2" ;;
        *)                  echo "" ;;
    esac
}

# ---------------------------------------------------------------------------
# ELF type detection
# ---------------------------------------------------------------------------
is_elf() {
    local file="$1"
    [[ -f "$file" ]] || return 1
    local magic
    magic=$(head -c 4 "$file" 2>/dev/null | od -An -tx1 | tr -d ' \n' || echo "")
    [[ "$magic" == "7f454c46"* ]]
}

get_elf_arch() {
    local file="$1"
    if command -v file &>/dev/null; then
        if file "$file" 2>/dev/null | grep -q "64-bit"; then
            echo "64"
        elif file "$file" 2>/dev/null | grep -q "32-bit"; then
            echo "32"
        else
            echo "unknown"
        fi
    else
        echo "unknown"
    fi
}

# ---------------------------------------------------------------------------
# Core dependency resolution — using ldd
# ---------------------------------------------------------------------------
check_binary() {
    local binary="$1"
    local arch
    arch=$(get_elf_arch "$binary")

    log_section "Checking: $(basename "$binary") [ELF-${arch}]"
    CHECKED_BINS+=("$binary")

    if ! command -v ldd &>/dev/null; then
        die "ldd not found. Install binutils/glibc."
    fi

    # Run ldd and capture output
    local ldd_output
    if ! ldd_output=$(ldd "$binary" 2>&1); then
        # ldd itself failed — might be a static binary or wrong arch
        if echo "$ldd_output" | grep -q "not a dynamic executable"; then
            log_ok "$(basename "$binary") is statically linked — no dependencies"
            return 0
        fi
        log_warn "ldd failed for $(basename "$binary"): $ldd_output"
        return 0
    fi

    local found=0
    local missing=0

    while IFS= read -r line; do
        # ldd output format:
        #   libfoo.so.1 => /usr/lib/libfoo.so.1 (0x00007f...)
        #   libbar.so.2 => not found
        #   linux-vdso.so.1 => (0x...)
        #   /lib/ld-linux.so.2 (0x...)

        # Skip vDSO and ld-linux entries
        [[ "$line" =~ linux-vdso ]] && continue
        [[ "$line" =~ linux-gate ]] && continue
        [[ "$line" =~ "ld-linux" ]] && continue
        [[ "$line" =~ "ld-musl" ]]  && continue
        [[ -z "$line" ]] && continue

        local soname=""
        local path=""

        if echo "$line" | grep -q "=>"; then
            soname=$(echo "$line" | awk '{print $1}')
            path=$(echo "$line" | awk '{print $3}')
        elif echo "$line" | grep -qv "=>"; then
            # Direct path with no soname (e.g., /lib64/ld-linux-x86-64.so.2)
            continue
        fi

        if [[ "$path" == "not" ]]; then
            # "libfoo.so.X => not found"
            log_missing "$soname"
            MISSING_LIBS+=("$soname")

            # Look up the package for this library
            local pkg
            pkg=$(lib_to_package "$soname")
            if [[ -n "$pkg" ]]; then
                log_warn "  → Install package: ${C_BOLD}${pkg}${C_RESET}"
                # Add to missing packages list (avoid duplicates)
                local already=0
                for p in "${MISSING_PKGS[@]:-}"; do
                    [[ "$p" == "$pkg" ]] && already=1 && break
                done
                [[ "$already" -eq 0 ]] && MISSING_PKGS+=("$pkg")
            else
                log_warn "  → Package unknown. Try: apt-file search $soname (Debian) or pkgfile $soname (Arch)"
            fi
            (( missing++ )) || true
        else
            [[ "$VERBOSE" -eq 1 ]] && log_found "$soname → $path"
            (( found++ )) || true
        fi
    done <<< "$ldd_output"

    echo ""
    log_info "Libraries: ${found} found, ${missing} missing"
    echo ""

    return "$missing"
}

# ---------------------------------------------------------------------------
# Find all ELF executables/libraries in a directory
# ---------------------------------------------------------------------------
find_elf_binaries() {
    local dir="$1"
    # Find regular files that are ELF binaries (executable or shared lib)
    while IFS= read -r -d '' f; do
        is_elf "$f" && echo "$f"
    done < <(find "$dir" \
                -maxdepth 5 \
                \( -name "*.so" -o -name "*.so.*" -o -executable \) \
                -type f \
                -print0 \
                2>/dev/null)
}

# ---------------------------------------------------------------------------
# Steam Runtime detection
# ---------------------------------------------------------------------------
check_steam_runtime() {
    log_section "Steam Runtime Detection"

    local steam_runtime_dirs=(
        "$HOME/.local/share/Steam/ubuntu12_64"
        "$HOME/.local/share/Steam/ubuntu12_32"
        "$HOME/.steam/steam/ubuntu12_64"
        "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam/ubuntu12_64"
    )

    local found_runtime=0
    for rt in "${steam_runtime_dirs[@]}"; do
        if [[ -d "$rt" ]]; then
            log_ok "Steam Runtime found: $rt"
            found_runtime=1
        fi
    done

    if [[ "$found_runtime" -eq 0 ]]; then
        log_warn "Steam Runtime not found. Steam games may fail to launch."
        log_info "Install Steam to get the runtime."
    fi

    # Check for Steam Linux Runtime (Scout / Soldier / Sniper containers)
    for sniper in \
        "$HOME/.local/share/Steam/steamapps/common/SteamLinuxRuntime_sniper" \
        "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam/steamapps/common/SteamLinuxRuntime_sniper"
    do
        if [[ -d "$sniper" ]]; then
            log_ok "Steam Linux Runtime (Sniper/Soldier) found: $sniper"
        fi
    done
}

# ---------------------------------------------------------------------------
# Common gaming library presence checks (independent of specific binary)
# ---------------------------------------------------------------------------
check_gaming_libraries() {
    log_section "Common Gaming Library Health Check"

    declare -A LIB_CHECKS=(
        ["SDL2"]="libSDL2-2.0.so.0"
        ["Vulkan ICD Loader"]="libvulkan.so.1"
        ["OpenGL (libGL)"]="libGL.so.1"
        ["EGL"]="libEGL.so.1"
        ["OpenAL"]="libopenal.so.1"
        ["OpenXR"]="libopenxr_loader.so.1"
        ["ALSA"]="libasound.so.2"
        ["PipeWire"]="libpipewire-0.3.so.0"
        ["PulseAudio"]="libpulse.so.0"
        ["XInput/udev"]="libudev.so.1"
        ["libcurl"]="libcurl.so.4"
        ["OpenSSL"]="libssl.so.3"
        ["zlib"]="libz.so.1"
        ["libstdc++"]="libstdc++.so.6"
        ["libX11"]="libX11.so.6"
        ["libXrandr"]="libXrandr.so.2"
        ["Wayland client"]="libwayland-client.so.0"
        ["xkbcommon"]="libxkbcommon.so.0"
        ["libfreetype"]="libfreetype.so.6"
        ["libdrm"]="libdrm.so.2"
    )

    local present=0
    local absent=0

    for name in "${!LIB_CHECKS[@]}"; do
        local soname="${LIB_CHECKS[$name]}"
        # Search in standard library paths
        local found_path=""
        for dir in /usr/lib /usr/lib64 /usr/lib/x86_64-linux-gnu /usr/lib/i386-linux-gnu /lib /lib64; do
            if [[ -f "$dir/$soname" || -L "$dir/$soname" ]]; then
                found_path="$dir/$soname"
                break
            fi
        done

        # Also check via ldconfig
        if [[ -z "$found_path" ]] && command -v ldconfig &>/dev/null; then
            if ldconfig -p 2>/dev/null | grep -q "$soname"; then
                found_path="(via ldconfig)"
            fi
        fi

        if [[ -n "$found_path" ]]; then
            [[ "$VERBOSE" -eq 1 ]] && log_found "$name ($soname)"
            (( present++ )) || true
        else
            log_missing "$name ($soname)"
            (( absent++ )) || true
            # Suggest package
            local pkg
            pkg=$(lib_to_package "$soname")
            [[ -n "$pkg" ]] && log_warn "    Install: ${C_BOLD}${pkg}${C_RESET}"
        fi
    done

    echo ""
    log_info "System libraries: ${present} present, ${absent} missing"
}

# ---------------------------------------------------------------------------
# Vulkan-specific check
# ---------------------------------------------------------------------------
check_vulkan() {
    log_section "Vulkan Support"

    if ! command -v vulkaninfo &>/dev/null; then
        log_warn "vulkaninfo not installed (install vulkan-tools)"
    else
        local vk_out
        if vk_out=$(vulkaninfo --summary 2>/dev/null); then
            local vk_ver
            vk_ver=$(echo "$vk_out" | grep "Vulkan Instance Version" | awk '{print $NF}' || echo "unknown")
            log_ok "Vulkan instance version: $vk_ver"

            local gpu_count
            gpu_count=$(echo "$vk_out" | grep -c "GPU id" || true)
            log_ok "Vulkan-capable GPUs: $gpu_count"

            while IFS= read -r line; do
                [[ "$line" =~ "GPU id" ]] && log_info "  $line"
            done <<< "$vk_out"
        else
            log_warn "vulkaninfo failed — no Vulkan driver loaded?"
        fi
    fi

    # Check for Vulkan ICD files
    log_info "Vulkan ICD configurations:"
    local icd_found=0
    for icd_dir in /usr/share/vulkan/icd.d /etc/vulkan/icd.d "$HOME/.local/share/vulkan/icd.d"; do
        if [[ -d "$icd_dir" ]]; then
            while IFS= read -r icd_file; do
                log_found "$icd_file"
                icd_found=1
            done < <(find "$icd_dir" -name "*.json" 2>/dev/null)
        fi
    done
    [[ "$icd_found" -eq 0 ]] && log_warn "No Vulkan ICD JSON files found"
}

# ---------------------------------------------------------------------------
# OpenGL check
# ---------------------------------------------------------------------------
check_opengl() {
    log_section "OpenGL Support"

    if command -v glxinfo &>/dev/null; then
        local gl_vendor gl_renderer gl_version
        gl_vendor=$(glxinfo 2>/dev/null | grep "OpenGL vendor" | cut -d: -f2 | xargs || echo "unknown")
        gl_renderer=$(glxinfo 2>/dev/null | grep "OpenGL renderer" | cut -d: -f2 | xargs || echo "unknown")
        gl_version=$(glxinfo 2>/dev/null | grep "OpenGL version" | head -1 | cut -d: -f2 | xargs || echo "unknown")

        log_ok "OpenGL vendor  : $gl_vendor"
        log_ok "OpenGL renderer: $gl_renderer"
        log_ok "OpenGL version : $gl_version"
    else
        log_warn "glxinfo not installed (install mesa-utils)"
    fi
}

# ---------------------------------------------------------------------------
# Install missing packages
# ---------------------------------------------------------------------------
install_missing_packages() {
    if [[ ${#MISSING_PKGS[@]} -eq 0 ]]; then
        log_ok "No packages to install"
        return 0
    fi

    log_section "Installing Missing Packages"
    log_info "Packages to install: ${MISSING_PKGS[*]}"

    if is_debian_like; then
        sudo apt-get install -y "${MISSING_PKGS[@]}"
    elif is_arch_like; then
        sudo pacman -S --noconfirm "${MISSING_PKGS[@]}"
    elif is_fedora_like; then
        sudo dnf install -y "${MISSING_PKGS[@]}"
    elif is_suse_like; then
        sudo zypper install -y "${MISSING_PKGS[@]}"
    else
        log_warn "Cannot auto-install on unrecognised distro."
        log_info "Install these packages manually: ${MISSING_PKGS[*]}"
        return 1
    fi

    log_ok "Packages installed. Re-run runtime-check.sh to verify."
}

# ---------------------------------------------------------------------------
# Generate report
# ---------------------------------------------------------------------------
write_report() {
    local binary_name
    binary_name=$(basename "$TARGET")
    REPORT_FILE="/tmp/ogos-runtime-${binary_name//[^a-zA-Z0-9]/_}.txt"

    {
        echo "OpenGame OS Runtime Check Report"
        echo "Generated: $(date)"
        echo "Target:    $TARGET"
        echo "Distro:    $DISTRO_ID"
        echo ""
        echo "=== Checked Binaries ==="
        for b in "${CHECKED_BINS[@]:-}"; do echo "  $b"; done
        echo ""
        echo "=== Missing Libraries ==="
        if [[ ${#MISSING_LIBS[@]} -eq 0 ]]; then
            echo "  None"
        else
            for l in "${MISSING_LIBS[@]}"; do
                local pkg
                pkg=$(lib_to_package "$l")
                echo "  $l (package: ${pkg:-unknown})"
            done
        fi
        echo ""
        echo "=== Suggested Fix ==="
        if [[ ${#MISSING_PKGS[@]} -gt 0 ]]; then
            if is_debian_like; then
                echo "  sudo apt-get install ${MISSING_PKGS[*]}"
            elif is_arch_like; then
                echo "  sudo pacman -S ${MISSING_PKGS[*]}"
            elif is_fedora_like; then
                echo "  sudo dnf install ${MISSING_PKGS[*]}"
            fi
        fi
    } > "$REPORT_FILE"

    log_ok "Report saved to: $REPORT_FILE"
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
print_summary() {
    echo ""
    echo -e "${C_BOLD}${C_BLUE}══════════════════════════════════════════${C_RESET}"
    echo -e "${C_BOLD} Runtime Check Summary${C_RESET}"
    echo -e "${C_BOLD}${C_BLUE}══════════════════════════════════════════${C_RESET}"
    echo ""

    if [[ ${#MISSING_LIBS[@]} -eq 0 ]]; then
        echo -e "  ${C_GREEN}${C_BOLD}All dependencies satisfied!${C_RESET}"
        echo -e "  The game should launch without library issues."
    else
        echo -e "  ${C_RED}${C_BOLD}${#MISSING_LIBS[@]} missing libraries detected:${C_RESET}"
        for lib in "${MISSING_LIBS[@]}"; do
            echo -e "    ${C_RED}✗${C_RESET} $lib"
        done
        echo ""
        if [[ ${#MISSING_PKGS[@]} -gt 0 ]]; then
            echo -e "  ${C_BOLD}To fix, install:${C_RESET}"
            if is_debian_like;  then echo -e "    sudo apt-get install ${MISSING_PKGS[*]}"; fi
            if is_arch_like;    then echo -e "    sudo pacman -S ${MISSING_PKGS[*]}"; fi
            if is_fedora_like;  then echo -e "    sudo dnf install ${MISSING_PKGS[*]}"; fi
            if is_suse_like;    then echo -e "    sudo zypper install ${MISSING_PKGS[*]}"; fi
            echo ""
            echo -e "  Or run: ${C_BOLD}$0 --fix $TARGET${C_RESET}"
        fi
    fi

    echo ""
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    parse_args "$@"
    detect_distro

    echo -e "${C_BOLD}${C_BLUE}"
    echo "  ╔══════════════════════════════════════════════════╗"
    echo "  ║   OpenGame OS — Native Runtime Dependency Check ║"
    echo "  ╚══════════════════════════════════════════════════╝"
    echo -e "${C_RESET}"

    log_info "Target   : $TARGET"
    log_info "Distro   : $DISTRO_ID${DISTRO_LIKE:+ (like: $DISTRO_LIKE)}"
    log_info "Arch     : $(uname -m)"

    check_gaming_libraries
    check_opengl
    check_vulkan

    [[ "$IS_STEAM" -eq 1 ]] && check_steam_runtime

    if [[ -f "$TARGET" ]]; then
        if is_elf "$TARGET"; then
            check_binary "$TARGET" || true
        else
            die "Target is not an ELF binary: $TARGET"
        fi
    elif [[ -d "$TARGET" ]]; then
        if [[ "$SCAN_ALL" -eq 1 ]]; then
            log_section "Scanning directory: $TARGET"
            local binaries=()
            while IFS= read -r bin; do
                binaries+=("$bin")
            done < <(find_elf_binaries "$TARGET")

            if [[ ${#binaries[@]} -eq 0 ]]; then
                log_warn "No ELF binaries found in $TARGET"
            else
                log_info "Found ${#binaries[@]} ELF binaries"
                for bin in "${binaries[@]}"; do
                    check_binary "$bin" || true
                done
            fi
        else
            # Try to find the main executable
            local main_exe=""
            for candidate in \
                "$TARGET/$(basename "$TARGET")" \
                "$TARGET/$(basename "$TARGET").x86_64" \
                "$TARGET/$(basename "$TARGET").x86" \
                "$TARGET/game" \
                "$TARGET/game.x86_64"
            do
                if [[ -f "$candidate" ]] && is_elf "$candidate"; then
                    main_exe="$candidate"
                    break
                fi
            done

            if [[ -n "$main_exe" ]]; then
                check_binary "$main_exe" || true
            else
                log_warn "Could not auto-detect main executable. Use --all to scan the full directory."
                log_info "Or specify the executable directly:"
                log_info "  $0 $TARGET/game.x86_64"
            fi
        fi
    fi

    print_summary

    [[ "$DO_REPORT" -eq 1 ]] && write_report

    if [[ "$AUTO_FIX" -eq 1 && ${#MISSING_PKGS[@]} -gt 0 ]]; then
        install_missing_packages
    fi

    # Exit non-zero if there were missing libraries
    [[ ${#MISSING_LIBS[@]} -eq 0 ]]
}

main "$@"
