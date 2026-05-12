#!/bin/bash
# =============================================================================
# OpenGame OS — Wayland Gaming Session Launcher
# File: /usr/lib/ogos/wayland-session.sh
#
# Starts the Wayland compositor and gaming shell. Called by:
#   ogos-game-session.service  (via ExecStart=)
#
# Session flow:
#   1. Validate environment (GPU, DRM, XDG dirs)
#   2. Configure Vulkan / OpenGL ICD selection
#   3. Set compositor environment variables
#   4. Start compositor (Gamescope by default; fallback to wlroots/sway)
#   5. Launch the game shell / launcher inside the compositor session
#   6. On exit: clean up state, log session stats
#
# Compositor choices (set OGOS_COMPOSITOR env var to override):
#   gamescope   — Valve's gaming compositor with built-in FSR, VRR, frame limit
#   sway        — tiling WM, useful for debugging or multi-window gaming setups
#   cage        — minimal single-application kiosk compositor (most locked-down)
#
# Exit codes:
#   0  — clean session exit (user quit)
#   1  — compositor crashed; systemd will restart this service
#   2  — environment validation failed (misconfigured system)
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# CONSTANTS
# ---------------------------------------------------------------------------
readonly SESSION_LOG="/var/log/ogos/wayland-session.log"
readonly CRASH_DIR="/var/log/ogos/crashes"
readonly COMPOSITOR="${OGOS_COMPOSITOR:-gamescope}"
readonly GAME_USER="${OGOS_GAME_USER:-gamer}"
readonly GAME_UID="${OGOS_GAME_UID:-1000}"
readonly VT_NUMBER="${OGOS_VT:-1}"          # Virtual Terminal to use
readonly DISPLAY_WIDTH="${OGOS_WIDTH:-1920}"
readonly DISPLAY_HEIGHT="${OGOS_HEIGHT:-1080}"
readonly DISPLAY_REFRESH="${OGOS_REFRESH:-60}"

# ---------------------------------------------------------------------------
# LOGGING
# ---------------------------------------------------------------------------
exec > >(tee -a "$SESSION_LOG") 2>&1

_ts() { date '+%Y-%m-%dT%H:%M:%S.%3N'; }
log()  { echo "[$(_ts)] [DISPLAY]  INFO  $*"; }
warn() { echo "[$(_ts)] [DISPLAY]  WARN  $*" >&2; }
die()  { echo "[$(_ts)] [DISPLAY] ERROR  $*" >&2; exit 2; }

log "==================================================================="
log "OpenGame OS Wayland session starting"
log "Compositor: ${COMPOSITOR}  |  User: ${GAME_USER}  |  VT: ${VT_NUMBER}"
log "Resolution: ${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}@${DISPLAY_REFRESH}Hz"
log "==================================================================="

# ---------------------------------------------------------------------------
# 1. ENVIRONMENT VALIDATION
# ---------------------------------------------------------------------------
log "Stage 1 — Environment validation"

# Confirm we are not accidentally running as root inside the session
# (compositor + games must run as the unprivileged game user)
if [ "$(id -u)" -eq 0 ]; then
    die "This script must not run as root. Use ogos-game-session.service (User=gamer)."
fi

# Check DRM device availability
DRM_CARD=""
for card in /dev/dri/card*; do
    if [ -r "$card" ]; then
        DRM_CARD="$card"
        break
    fi
done
if [ -z "$DRM_CARD" ]; then
    die "No readable DRM card device found in /dev/dri/. GPU permissions misconfigured?"
fi
log "DRM card: $DRM_CARD"

# Check render node
DRM_RENDER=""
for render in /dev/dri/renderD*; do
    if [ -r "$render" ]; then
        DRM_RENDER="$render"
        break
    fi
done
if [ -z "$DRM_RENDER" ]; then
    warn "No render node found — GPU compute / Vulkan may not work"
fi
log "DRM render: ${DRM_RENDER:-none}"

# Verify the compositor binary exists
COMPOSITOR_BIN=$(command -v "$COMPOSITOR" 2>/dev/null || true)
if [ -z "$COMPOSITOR_BIN" ]; then
    warn "Compositor '$COMPOSITOR' not found. Falling back to sway."
    COMPOSITOR_BIN=$(command -v sway 2>/dev/null || true)
    if [ -z "$COMPOSITOR_BIN" ]; then
        die "No usable compositor found (tried: ${COMPOSITOR}, sway)"
    fi
    COMPOSITOR="sway"
fi
log "Compositor binary: $COMPOSITOR_BIN"

# ---------------------------------------------------------------------------
# 2. XDG / SESSION ENVIRONMENT
# ---------------------------------------------------------------------------
log "Stage 2 — XDG and session environment"

# XDG Base Directory specification
export XDG_RUNTIME_DIR="/run/user/${GAME_UID}"
export XDG_CONFIG_HOME="/home/${GAME_USER}/.config"
export XDG_DATA_HOME="/home/${GAME_USER}/.local/share"
export XDG_CACHE_HOME="/home/${GAME_USER}/.cache"
export XDG_STATE_HOME="/home/${GAME_USER}/.local/state"

# Wayland display socket — will be created by the compositor
export WAYLAND_DISPLAY="wayland-1"
export WAYLAND_DEBUG=""         # set to "1" for protocol debugging

# Disable XWayland debug output in production
export XWAYLAND_DEBUG=""

# SDL: prefer Wayland backend (SDL2 >= 2.0.20 supports this natively)
export SDL_VIDEODRIVER="wayland"
export SDL_AUDIODRIVER="pipewire"

# Qt Wayland backend
export QT_QPA_PLATFORM="wayland;xcb"   # fallback to xcb/XWayland if needed
export QT_WAYLAND_DISABLE_WINDOWDECORATION="1"
export QT_AUTO_SCREEN_SCALE_FACTOR="1"

# GTK Wayland backend
export GDK_BACKEND="wayland,x11"
export GTK_USE_PORTAL="1"

# Clutter (used by older GNOME apps)
export CLUTTER_BACKEND="wayland"

# EGL / Mesa — use Wayland EGL for zero-copy rendering
export EGL_PLATFORM="wayland"

# ---------------------------------------------------------------------------
# 3. GPU / VULKAN / OPENGL CONFIGURATION
# ---------------------------------------------------------------------------
log "Stage 3 — GPU / Vulkan / OpenGL environment"

# Detect the active GPU vendor by checking loaded kernel modules
GPU_VENDOR="unknown"
if lsmod 2>/dev/null | grep -q "^amdgpu"; then
    GPU_VENDOR="amd"
elif lsmod 2>/dev/null | grep -q "^nvidia"; then
    GPU_VENDOR="nvidia"
elif lsmod 2>/dev/null | grep -q "^i915\|^xe"; then
    GPU_VENDOR="intel"
fi
log "Detected GPU vendor: $GPU_VENDOR"
export OGOS_GPU_VENDOR="$GPU_VENDOR"

case "$GPU_VENDOR" in
    amd)
        # RADV (Mesa's Vulkan driver) — best AMD Vulkan driver for gaming
        export AMD_VULKAN_ICD="RADV"
        export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/radeon_icd.x86_64.json:/usr/share/vulkan/icd.d/radeon_icd.i686.json"
        # Mesa RADV performance flags
        export RADV_PERFTEST="gpl,ngg,sam"   # GPL = Graphics Pipeline Library, NGG, SAM
        export RADV_DEBUG=""                  # clear debug flags in production
        # ACO shader compiler (default in Mesa >= 20.2; explicit for older builds)
        export RADV_ACO="1"
        # Disable RADV's LLVM fallback — ACO is faster for games
        export RADV_FORCE_FAMILY=""
        # DRI prime for hybrid AMD systems (iGPU + dGPU)
        # Uncomment to force discrete GPU:
        # export DRI_PRIME="1"
        log "AMD RADV Vulkan driver selected"
        ;;

    nvidia)
        # NVIDIA proprietary Vulkan driver
        export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/nvidia_icd.json"
        # Prefer NVIDIA's own EGL for zero-copy Wayland compositing
        export __EGL_VENDOR_LIBRARY_FILENAMES="/usr/share/glvnd/egl_vendor.d/10_nvidia.json"
        # NVIDIA-specific: disable Vsync in the driver (compositor handles it)
        export __GL_SYNC_TO_VBLANK="0"
        # NVK (Mesa open-source NVIDIA Vulkan) — uncomment to test:
        # export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/nouveau_icd.x86_64.json"
        log "NVIDIA proprietary Vulkan driver selected"
        ;;

    intel)
        # ANV (Intel's Mesa Vulkan driver)
        export VK_ICD_FILENAMES="/usr/share/vulkan/icd.d/intel_icd.x86_64.json:/usr/share/vulkan/icd.d/intel_icd.i686.json"
        # Intel media driver for VA-API (video decode)
        export LIBVA_DRIVER_NAME="iHD"
        log "Intel ANV Vulkan driver selected"
        ;;

    *)
        warn "Unknown GPU vendor — using system-default Vulkan ICD"
        ;;
esac

# Vulkan layer control — disable validation layers in production (significant perf cost)
export VK_INSTANCE_LAYERS=""
export VK_DEVICE_LAYERS=""
# Uncomment for debugging:
# export VK_INSTANCE_LAYERS="VK_LAYER_KHRONOS_validation"
# export VK_LOADER_DEBUG="error,warn"

# Mesa global flags
export MESA_NO_ERROR="1"         # disable GL error checking (small perf gain)
export MESA_GLSL_CACHE_DISABLE="0"  # keep shader cache ENABLED
export MESA_SHADER_CACHE_DIR="${XDG_CACHE_HOME}/mesa_shader_cache"
mkdir -p "$MESA_SHADER_CACHE_DIR"

# DXVK / VKD3D-Proton (DirectX → Vulkan translation layers used by Proton/Steam)
export DXVK_LOG_LEVEL="none"         # suppress DXVK log spam in production
export DXVK_STATE_CACHE="1"
export DXVK_STATE_CACHE_PATH="${XDG_CACHE_HOME}/dxvk"
export VKD3D_DEBUG="none"
export VKD3D_SHADER_DEBUG="none"
export VKD3D_FEATURE_LEVEL="12_2"   # request DX12 Ultimate feature level
mkdir -p "$DXVK_STATE_CACHE_PATH"

# Proton / Steam compatibility
export STEAM_RUNTIME_PREFER_HOST_LIBRARIES="1"
export PROTON_ENABLE_NGX_UPDATER="0"     # disable NVIDIA NGX update checks
export PROTON_NO_FSYNC="0"               # enable fsync for better multi-threaded perf
export PROTON_FSYNC_SPINCOUNT="8"

# ---------------------------------------------------------------------------
# 4. RUNTIME DIRECTORY PREPARATION
# ---------------------------------------------------------------------------
log "Stage 4 — Runtime directory preparation"

mkdir -p \
    "${XDG_RUNTIME_DIR}/wayland" \
    "${XDG_CACHE_HOME}/mesa_shader_cache" \
    "${XDG_STATE_HOME}/ogos" \
    "${CRASH_DIR}"

# Clean stale compositor sockets from a previous crash
rm -f "${XDG_RUNTIME_DIR}/${WAYLAND_DISPLAY}" \
      "${XDG_RUNTIME_DIR}/${WAYLAND_DISPLAY}.lock"

# Write session metadata (used by game overlay, system monitor, etc.)
SESSION_START=$(date +%s)
SESSION_ID=$(cat /proc/sys/kernel/random/uuid 2>/dev/null || date +%s%N)
cat > "${XDG_RUNTIME_DIR}/ogos-session.json" <<EOF
{
  "session_id":   "${SESSION_ID}",
  "start_time":   ${SESSION_START},
  "compositor":   "${COMPOSITOR}",
  "gpu_vendor":   "${GPU_VENDOR}",
  "resolution":   "${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}",
  "refresh_hz":   ${DISPLAY_REFRESH},
  "game_user":    "${GAME_USER}",
  "game_uid":     ${GAME_UID},
  "vt":           ${VT_NUMBER}
}
EOF
log "Session ID: $SESSION_ID"

# ---------------------------------------------------------------------------
# 5. BUILD COMPOSITOR COMMAND LINE
# ---------------------------------------------------------------------------
log "Stage 5 — Building compositor command line"

COMPOSITOR_ARGS=()
GAME_SHELL_CMD="/usr/lib/ogos/game-shell"  # The game launcher UI

case "$COMPOSITOR" in
    # -------------------------------------------------------------------------
    gamescope)
    # -------------------------------------------------------------------------
    # Gamescope is Valve's micro-compositor purpose-built for gaming:
    #   - Handles VRR (Variable Refresh Rate / FreeSync / G-Sync)
    #   - AMD FidelityFX Super Resolution (FSR) upscaling
    #   - Frame limiter with precise pacing
    #   - HDR pass-through (gamescope >= 3.14)
    #   - Manages VT switching automatically
        COMPOSITOR_ARGS=(
            --width  "$DISPLAY_WIDTH"
            --height "$DISPLAY_HEIGHT"
            --refresh "$DISPLAY_REFRESH"
            --output-width  "$DISPLAY_WIDTH"
            --output-height "$DISPLAY_HEIGHT"

            # Full-screen / KMS direct scanout (bypasses compositor overhead)
            --fullscreen
            --borderless

            # HDR support (requires HDR-capable display and driver)
            # --hdr-enabled

            # VRR / FreeSync — enable if display supports it
            --adaptive-sync

            # FSR upscaling (1 = Quality, 2 = Balanced, 3 = Performance, 4 = Ultra)
            # Disabled by default — enable per-game via Steam launch options
            # --fsr-sharpness 5

            # Frame pacing — limits frame submission to avoid GPU queue buildup
            --frame-limit "0"   # 0 = no limit (rely on Vsync / VRR)

            # Mangoapp integration (FPS overlay)
            --mangoapp

            # XWayland for legacy (non-native-Wayland) games
            --xwayland-count 1

            # Nested mode: embed inside an existing Wayland session (for dev)
            # --nested

            # VT number for direct KMS/DRM access
            --drm-device "$DRM_CARD"

            # Disable grab (allow Alt+Tab to the system)
            # --grab

            # Wayland socket name
            --wayland-socket "$WAYLAND_DISPLAY"

            # Command to launch inside gamescope
            "--" "$GAME_SHELL_CMD"
        )
        ;;

    # -------------------------------------------------------------------------
    sway)
    # -------------------------------------------------------------------------
    # Sway is a tiling Wayland compositor compatible with i3 config syntax.
    # Useful for multi-window gaming setups, streaming dashboards, etc.
        SWAY_CONFIG="/etc/ogos/sway.conf"
        if [ ! -f "$SWAY_CONFIG" ]; then
            # Generate a minimal inline config
            SWAY_CONFIG_INLINE=$(mktemp /tmp/ogos-sway.XXXXXX.conf)
            cat > "$SWAY_CONFIG_INLINE" <<SWAYEOF
# OpenGame OS minimal Sway config
output * bg #000000 solid_color
output * mode ${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}@${DISPLAY_REFRESH}Hz
input type:gamepad {
    events enabled
}
exec ${GAME_SHELL_CMD}
exec_always "[ \$(swaymsg -t get_tree | grep -c app_id) -eq 0 ] && swaymsg exit"
SWAYEOF
            SWAY_CONFIG="$SWAY_CONFIG_INLINE"
        fi
        COMPOSITOR_ARGS=(
            --config "$SWAY_CONFIG"
            --unsupported-gpu  # allow running on hardware without full DRM atomic
        )
        ;;

    # -------------------------------------------------------------------------
    cage)
    # -------------------------------------------------------------------------
    # Cage is a kiosk compositor — runs exactly one application, full-screen.
    # Maximum simplicity; good for dedicated arcade-style setups.
        COMPOSITOR_ARGS=(
            -s              # allow VT switching
            -d              # display scale (1 = no scaling)
            "$GAME_SHELL_CMD"
        )
        ;;

    *)
        die "Unknown compositor: $COMPOSITOR"
        ;;
esac

log "Compositor args: ${COMPOSITOR_ARGS[*]}"

# ---------------------------------------------------------------------------
# 6. CRASH HANDLING SETUP
# ---------------------------------------------------------------------------
log "Stage 6 — Crash handler"

CRASH_LOG="${CRASH_DIR}/session-${SESSION_ID}.log"

cleanup() {
    local exit_code=$?
    local end_time
    end_time=$(date +%s)
    local duration=$(( end_time - SESSION_START ))

    log "==================================================================="
    log "Session ended. Duration: ${duration}s  |  Exit code: ${exit_code}"
    log "==================================================================="

    # Remove runtime session metadata
    rm -f "${XDG_RUNTIME_DIR}/ogos-session.json"

    # Clean up temporary sway config if we created one
    [[ -v SWAY_CONFIG_INLINE && -f "${SWAY_CONFIG_INLINE:-}" ]] && rm -f "$SWAY_CONFIG_INLINE"

    # Flush Mesa shader cache to disk (tmpfs → persistent storage)
    if command -v rsync &>/dev/null; then
        rsync -a --delete "${MESA_SHADER_CACHE_DIR}/" \
              "/var/lib/ogos/mesa_shader_cache/" 2>/dev/null || true
    fi

    # If we crashed (exit code != 0), preserve the crash log
    if [ "$exit_code" -ne 0 ]; then
        cp "$SESSION_LOG" "$CRASH_LOG" 2>/dev/null || true
        warn "Compositor exited with code ${exit_code}. Crash log: $CRASH_LOG"
    fi

    exit "$exit_code"
}

trap cleanup EXIT

# ---------------------------------------------------------------------------
# 7. LAUNCH COMPOSITOR
# ---------------------------------------------------------------------------
log "Stage 7 — Launching compositor: $COMPOSITOR_BIN"

# Record the launch time for startup measurement
COMPOSITOR_LAUNCH_TIME=$(date +%s%N)

"$COMPOSITOR_BIN" "${COMPOSITOR_ARGS[@]}"
COMPOSITOR_EXIT=$?

# Calculate session duration
COMPOSITOR_END_TIME=$(date +%s%N)
SESSION_DURATION_MS=$(( (COMPOSITOR_END_TIME - COMPOSITOR_LAUNCH_TIME) / 1000000 ))
log "Compositor ran for ${SESSION_DURATION_MS} ms, exited with code ${COMPOSITOR_EXIT}"

exit "$COMPOSITOR_EXIT"
