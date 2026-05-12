#!/usr/bin/env bash
# =============================================================================
# ogos-proton-setup.sh — OpenGame OS Proton-GE Setup & Manager
# =============================================================================
# Downloads, installs, and manages GloriousEggroll's Proton-GE builds for
# running Steam games with enhanced Wine/DXVK/VKD3D-Proton patches not yet
# merged into official Valve Proton.
#
# Proton-GE (GE-Proton) includes:
#   - Latest upstream Wine patches (media codecs, fsync, protonfix patches)
#   - Custom DXVK builds with extra async patches
#   - Custom VKD3D-Proton builds
#   - GStreamer codecs for in-game video playback (Bink, MPEG, WMV)
#   - game-specific fixes maintained by the community
#   - Bleeding-edge staging patches before Valve merges them
#
# Usage:
#   ogos-proton-setup.sh [COMMAND] [OPTIONS]
#
# Commands:
#   install [version]    Install a specific Proton-GE version (default: latest)
#   list-installed       List installed Proton-GE versions
#   list-available       List the N most recent available releases from GitHub
#   remove <version>     Remove a specific installed version
#   set-default <ver>    Set a version as the default for new Steam games
#   update               Install latest version if not already installed
#   verify <version>     Verify SHA512 checksum of an installed build
#   --help               Show this help message
#
# Examples:
#   ogos-proton-setup.sh install                 # install latest
#   ogos-proton-setup.sh install GE-Proton9-20   # install specific build
#   ogos-proton-setup.sh list-available          # show latest 10 releases
#   ogos-proton-setup.sh remove GE-Proton8-32    # uninstall a build
#   ogos-proton-setup.sh update                  # pull latest if not present
#
# Environment overrides:
#   PROTON_GE_INSTALL_DIR   Override install directory (default: Steam compat dir)
#   GITHUB_TOKEN            GitHub API token for higher rate limits (optional)
#   OGOS_PROTON_RELEASES    Number of releases to show in list-available (default: 10)
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# ---------------------------------------------------------------------------
# Colour output helpers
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

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
readonly GITHUB_API="https://api.github.com/repos/GloriousEggroll/proton-ge-custom"
readonly GITHUB_RELEASES_URL="${GITHUB_API}/releases"
readonly GE_PROTON_BASE_URL="https://github.com/GloriousEggroll/proton-ge-custom/releases/download"

# Number of GitHub releases to display in list-available
readonly RELEASES_SHOW="${OGOS_PROTON_RELEASES:-10}"

# ---------------------------------------------------------------------------
# Determine install directory
# ---------------------------------------------------------------------------
# Steam compatibility tools directory (where custom Proton versions live)
detect_install_dir() {
    # Honour explicit override
    if [[ -n "${PROTON_GE_INSTALL_DIR:-}" ]]; then
        INSTALL_DIR="$PROTON_GE_INSTALL_DIR"
        return
    fi

    # Primary: Flatpak Steam
    if [[ -d "$HOME/.var/app/com.valvesoftware.Steam/data/Steam/compatibilitytools.d" ]]; then
        INSTALL_DIR="$HOME/.var/app/com.valvesoftware.Steam/data/Steam/compatibilitytools.d"
        STEAM_TYPE="flatpak"
        return
    fi

    # Secondary: native Steam
    if [[ -d "$HOME/.steam/root/compatibilitytools.d" ]]; then
        INSTALL_DIR="$HOME/.steam/root/compatibilitytools.d"
        STEAM_TYPE="native"
        return
    fi

    # Tertiary: XDG-compliant Steam data dir
    local xdg_steam="${XDG_DATA_HOME:-$HOME/.local/share}/Steam/compatibilitytools.d"
    if [[ -d "$(dirname "$xdg_steam")" ]]; then
        INSTALL_DIR="$xdg_steam"
        STEAM_TYPE="xdg"
        return
    fi

    # Fallback: create under XDG data home
    INSTALL_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/Steam/compatibilitytools.d"
    STEAM_TYPE="fallback"
    log_warn "Steam installation not found — using fallback path: $INSTALL_DIR"
    log_warn "Ensure Steam is installed and has been run at least once."
}

# ---------------------------------------------------------------------------
# GitHub API helpers
# ---------------------------------------------------------------------------
gh_api_get() {
    local url="$1"
    local auth_header=""
    [[ -n "${GITHUB_TOKEN:-}" ]] && auth_header="-H \"Authorization: token ${GITHUB_TOKEN}\""

    if command -v curl &>/dev/null; then
        curl -fsSL \
            ${GITHUB_TOKEN:+-H "Authorization: token ${GITHUB_TOKEN}"} \
            -H "Accept: application/vnd.github.v3+json" \
            "$url"
    elif command -v wget &>/dev/null; then
        wget -qO- \
            ${GITHUB_TOKEN:+--header "Authorization: token ${GITHUB_TOKEN}"} \
            "$url"
    else
        die "curl or wget is required to communicate with the GitHub API."
    fi
}

get_latest_release_tag() {
    log_info "Querying GitHub for latest Proton-GE release…"
    local tag
    tag=$(gh_api_get "${GITHUB_RELEASES_URL}/latest" \
          | grep '"tag_name"' \
          | head -1 \
          | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/')
    [[ -z "$tag" ]] && die "Failed to retrieve latest release tag from GitHub. Check your internet connection or set GITHUB_TOKEN."
    echo "$tag"
}

get_release_list() {
    local count="${1:-$RELEASES_SHOW}"
    gh_api_get "${GITHUB_RELEASES_URL}?per_page=${count}" \
    | grep '"tag_name"' \
    | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/'
}

get_release_assets() {
    local tag="$1"
    gh_api_get "${GITHUB_RELEASES_URL}/tags/${tag}"
}

# ---------------------------------------------------------------------------
# Download helpers
# ---------------------------------------------------------------------------
download_file() {
    local url="$1"
    local dest="$2"
    local desc="${3:-file}"

    log_info "Downloading ${desc}…"
    log_step "URL : $url"
    log_step "Dest: $dest"

    if command -v curl &>/dev/null; then
        curl -fL \
            --retry 3 \
            --retry-delay 3 \
            --retry-all-errors \
            --progress-bar \
            -o "$dest" \
            "$url"
    elif command -v wget &>/dev/null; then
        wget \
            --tries=3 \
            --waitretry=3 \
            --show-progress \
            -q \
            -O "$dest" \
            "$url"
    else
        die "curl or wget required for downloading."
    fi
}

# ---------------------------------------------------------------------------
# Checksum verification
# ---------------------------------------------------------------------------
verify_sha512() {
    local archive="$1"
    local checksum_file="$2"

    if ! command -v sha512sum &>/dev/null; then
        log_warn "sha512sum not found — skipping checksum verification"
        return 0
    fi

    log_info "Verifying SHA512 checksum…"
    # The .sha512sum file distributed by GE contains a line like:
    #   <hash>  GE-ProtonX-Y.tar.gz
    # We need to check only the archive, so extract the expected hash:
    local expected_hash
    expected_hash=$(awk '{print $1}' "$checksum_file")
    local actual_hash
    actual_hash=$(sha512sum "$archive" | awk '{print $1}')

    if [[ "$expected_hash" == "$actual_hash" ]]; then
        log_ok "Checksum verified"
        return 0
    else
        log_error "Checksum mismatch!"
        log_error "  Expected: $expected_hash"
        log_error "  Actual  : $actual_hash"
        return 1
    fi
}

# ---------------------------------------------------------------------------
# Install a specific Proton-GE version
# ---------------------------------------------------------------------------
cmd_install() {
    local version="${1:-}"
    local cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/ogos/proton-ge"
    mkdir -p "$cache_dir" "$INSTALL_DIR"

    # If no version given, fetch latest
    if [[ -z "$version" ]]; then
        version=$(get_latest_release_tag)
        log_ok "Latest release: $version"
    fi

    # Normalise tag (strip leading 'v' if someone passes v9.20 instead of GE-Proton9-20)
    version="${version#v}"

    local install_path="$INSTALL_DIR/$version"
    if [[ -d "$install_path" ]]; then
        log_ok "$version is already installed at: $install_path"
        log_info "Use 'remove' first if you want to reinstall."
        return 0
    fi

    log_section "Installing Proton-GE $version"
    log_info "Install target: $install_path"

    # Build asset URLs
    # Release assets follow the pattern:
    #   GE-ProtonX-Y.tar.gz
    #   GE-ProtonX-Y.tar.gz.sha512sum
    local archive_name="${version}.tar.gz"
    local checksum_name="${version}.tar.gz.sha512sum"
    local archive_url="${GE_PROTON_BASE_URL}/${version}/${archive_name}"
    local checksum_url="${GE_PROTON_BASE_URL}/${version}/${checksum_name}"
    local archive_path="$cache_dir/$archive_name"
    local checksum_path="$cache_dir/$checksum_name"

    # Download archive (skip if already cached)
    if [[ ! -f "$archive_path" ]]; then
        download_file "$archive_url" "$archive_path" "Proton-GE archive ($archive_name)"
    else
        log_info "Using cached archive: $archive_path"
    fi

    # Download checksum
    if [[ ! -f "$checksum_path" ]]; then
        download_file "$checksum_url" "$checksum_path" "SHA512 checksum"
    fi

    # Verify integrity
    if ! verify_sha512 "$archive_path" "$checksum_path"; then
        rm -f "$archive_path" "$checksum_path"
        die "Integrity check failed — corrupted download. Cached files removed; please retry."
    fi

    # Extract
    log_info "Extracting archive to $INSTALL_DIR…"
    tar -xf "$archive_path" -C "$INSTALL_DIR"

    # Confirm the directory exists after extraction
    if [[ ! -d "$install_path" ]]; then
        # The tarball might extract to a slightly different name; find it
        local extracted_dir
        extracted_dir=$(tar -tf "$archive_path" 2>/dev/null | head -1 | cut -d/ -f1)
        if [[ -d "$INSTALL_DIR/$extracted_dir" && "$extracted_dir" != "$version" ]]; then
            mv "$INSTALL_DIR/$extracted_dir" "$install_path"
            log_info "Renamed extracted dir: $extracted_dir → $version"
        else
            die "Extraction succeeded but expected directory not found: $install_path"
        fi
    fi

    log_ok "Proton-GE $version installed to: $install_path"

    # Write Steam compatibility tool descriptor if not present
    ensure_toolmanifest "$install_path" "$version"

    log_section "Post-install instructions"
    echo ""
    echo -e "  ${C_BOLD}To use ${version} in Steam:${C_RESET}"
    echo ""
    echo "  1. Restart Steam (if it is currently running)."
    echo "  2. Right-click a game in your library → Properties."
    echo "  3. Go to 'Compatibility' tab."
    echo "  4. Check 'Force the use of a specific Steam Play compatibility tool'."
    echo "  5. Select '${version}' from the dropdown."
    echo ""
    echo -e "  ${C_BOLD}Or set it as the default for all Steam Play games:${C_RESET}"
    echo "  Steam → Settings → Steam Play → Run other titles with: ${version}"
    echo ""
}

# ---------------------------------------------------------------------------
# Ensure toolmanifest.vdf exists (required by Steam to show the tool)
# ---------------------------------------------------------------------------
ensure_toolmanifest() {
    local dir="$1"
    local version="$2"
    local manifest="$dir/toolmanifest.vdf"

    if [[ ! -f "$manifest" ]]; then
        log_info "Writing toolmanifest.vdf…"
        cat > "$manifest" <<VDF
"manifest"
{
    "commandline" "/proton %verb%"
    "use_sessions" "1"
}
VDF
    fi

    # Also write a compatibilitytool.vdf if missing
    local compat_manifest="$dir/compatibilitytool.vdf"
    if [[ ! -f "$compat_manifest" ]]; then
        log_info "Writing compatibilitytool.vdf…"
        cat > "$compat_manifest" <<VDF
"compatibilitytools"
{
    "compat_tools"
    {
        "${version}"
        {
            "install_path"    "."
            "display_name"    "${version}"
            "from_oslist"     "Windows"
            "to_oslist"       "Linux"
        }
    }
}
VDF
    fi
}

# ---------------------------------------------------------------------------
# List installed versions
# ---------------------------------------------------------------------------
cmd_list_installed() {
    log_section "Installed Proton-GE Versions"
    log_info "Install directory: $INSTALL_DIR"
    echo ""

    if [[ ! -d "$INSTALL_DIR" ]]; then
        log_warn "Install directory does not exist: $INSTALL_DIR"
        return 0
    fi

    local found=0
    while IFS= read -r -d '' entry; do
        local name
        name=$(basename "$entry")
        # Only show directories that look like GE-Proton releases
        if [[ "$name" == GE-Proton* || "$name" == Proton* ]]; then
            local size
            size=$(du -sh "$entry" 2>/dev/null | cut -f1)
            echo -e "  ${C_GREEN}✓${C_RESET}  ${C_BOLD}${name}${C_RESET}  (${size})"
            found=1
        fi
    done < <(find "$INSTALL_DIR" -maxdepth 1 -mindepth 1 -type d -print0 | sort -z)

    if [[ "$found" -eq 0 ]]; then
        log_warn "No Proton-GE versions installed."
        log_info "Run: ogos-proton-setup.sh install"
    fi
    echo ""
}

# ---------------------------------------------------------------------------
# List available releases from GitHub
# ---------------------------------------------------------------------------
cmd_list_available() {
    log_section "Latest Proton-GE Releases (GitHub)"
    log_info "Fetching up to ${RELEASES_SHOW} most recent releases…"
    echo ""

    local i=1
    while IFS= read -r tag; do
        [[ -z "$tag" ]] && continue
        local installed=""
        [[ -d "$INSTALL_DIR/$tag" ]] && installed="${C_GREEN}  [installed]${C_RESET}"
        printf "  ${C_BOLD}%2d.${C_RESET}  %-30s%b\n" "$i" "$tag" "$installed"
        (( i++ )) || true
    done < <(get_release_list "$RELEASES_SHOW")

    echo ""
    log_info "To install: ogos-proton-setup.sh install <tag>"
}

# ---------------------------------------------------------------------------
# Remove an installed version
# ---------------------------------------------------------------------------
cmd_remove() {
    local version="${1:-}"
    [[ -z "$version" ]] && die "Usage: ogos-proton-setup.sh remove <version>"

    local install_path="$INSTALL_DIR/$version"
    if [[ ! -d "$install_path" ]]; then
        die "Version not installed: $version (looked in $INSTALL_DIR)"
    fi

    log_warn "Removing Proton-GE $version from $install_path"
    read -r -p "Are you sure? [y/N] " confirm
    case "$confirm" in
        [yY]|[yY][eE][sS]) ;;
        *) log_info "Cancelled."; return 0 ;;
    esac

    rm -rf "$install_path"
    log_ok "Removed $version"
}

# ---------------------------------------------------------------------------
# Update: install latest if not already present
# ---------------------------------------------------------------------------
cmd_update() {
    local latest
    latest=$(get_latest_release_tag)
    local install_path="$INSTALL_DIR/$latest"

    if [[ -d "$install_path" ]]; then
        log_ok "Already up-to-date: $latest"
        return 0
    fi

    log_info "New version available: $latest"
    cmd_install "$latest"
}

# ---------------------------------------------------------------------------
# Verify installed build checksum
# ---------------------------------------------------------------------------
cmd_verify() {
    local version="${1:-}"
    [[ -z "$version" ]] && die "Usage: ogos-proton-setup.sh verify <version>"

    local cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/ogos/proton-ge"
    local archive_path="$cache_dir/${version}.tar.gz"
    local checksum_path="$cache_dir/${version}.tar.gz.sha512sum"

    if [[ ! -f "$archive_path" ]]; then
        die "Cached archive not found: $archive_path — re-download to verify."
    fi

    if [[ ! -f "$checksum_path" ]]; then
        log_info "Downloading checksum for verification…"
        download_file \
            "${GE_PROTON_BASE_URL}/${version}/${version}.tar.gz.sha512sum" \
            "$checksum_path" \
            "SHA512 checksum"
    fi

    verify_sha512 "$archive_path" "$checksum_path" && log_ok "$version: integrity OK" || exit 1
}

# ---------------------------------------------------------------------------
# Print system / Steam info
# ---------------------------------------------------------------------------
print_system_info() {
    log_section "System & Steam Information"
    log_info "Steam type    : ${STEAM_TYPE:-unknown}"
    log_info "Install dir   : $INSTALL_DIR"

    # Detect Steam version
    local steam_bin
    if command -v steam &>/dev/null; then
        steam_bin=$(command -v steam)
        log_info "Steam binary  : $steam_bin"
    elif [[ -f "/usr/bin/steam" ]]; then
        log_info "Steam binary  : /usr/bin/steam"
    else
        log_warn "Steam binary not found in PATH"
    fi

    # Report Vulkan
    if command -v vulkaninfo &>/dev/null; then
        local vk_gpu
        vk_gpu=$(vulkaninfo --summary 2>/dev/null | grep "GPU id" | head -1 | sed 's/.*: //' || echo "unknown")
        log_info "Vulkan GPU    : $vk_gpu"
    fi

    # Report kernel
    log_info "Kernel        : $(uname -r)"

    # Report disk space
    local free_space
    free_space=$(df -h "$INSTALL_DIR" 2>/dev/null | awk 'NR==2{print $4}' || echo "unknown")
    log_info "Free space    : $free_space (in $INSTALL_DIR)"
}

# ---------------------------------------------------------------------------
# Usage
# ---------------------------------------------------------------------------
usage() {
    sed -n '/^# Usage:/,/^# ===/p' "$0" | sed 's/^# \{0,3\}//'
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main() {
    echo -e "${C_BOLD}${C_BLUE}"
    echo "  ╔══════════════════════════════════════════════════╗"
    echo "  ║    OpenGame OS — Proton-GE Setup & Manager      ║"
    echo "  ╚══════════════════════════════════════════════════╝"
    echo -e "${C_RESET}"

    local command="${1:-}"

    # Detect install directory before running any command
    detect_install_dir

    case "$command" in
        install)
            shift
            print_system_info
            cmd_install "${1:-}"
            ;;
        list-installed)
            cmd_list_installed
            ;;
        list-available)
            cmd_list_available
            ;;
        remove)
            shift
            cmd_remove "${1:-}"
            ;;
        update)
            print_system_info
            cmd_update
            ;;
        verify)
            shift
            cmd_verify "${1:-}"
            ;;
        --help|-h|help)
            usage
            ;;
        "")
            # No command: show info and run update
            print_system_info
            cmd_list_installed
            echo ""
            log_info "Run 'ogos-proton-setup.sh --help' for usage."
            ;;
        *)
            die "Unknown command: $command. Run with --help for usage."
            ;;
    esac
}

main "$@"
