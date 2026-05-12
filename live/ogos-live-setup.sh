#!/usr/bin/env bash
# =============================================================================
#  OpenGame OS — Live Mode Setup Script
#  File: /opt/ogos-services/live/ogos-live-setup.sh
#
#  Runs exactly once on first boot when the system is started in live mode
#  (i.e. "boot=live" is present in /proc/cmdline). Triggered by the
#  ogos-live.service systemd unit.
#
#  Responsibilities:
#    1.  Detect that we are actually in live mode (bail out otherwise)
#    2.  Set CPU governor to "performance" on every present CPU core
#    3.  Write the ASCII welcome banner to /tmp/ogos-live-welcome.txt
#    4.  Create the gamer user's home skeleton (XDG dirs, .bashrc, etc.)
#    5.  Write a live-mode.json config for the launcher to read
#    6.  If "ogos-installer" is on the cmdline, launch the graphical
#        installer in the background (on display :0); otherwise the
#        gaming launcher starts as normal via ogos-game-session.service
#
#  Environment:
#    This script runs as root, triggered by systemd. It uses sudo -u
#    for operations that must be owned by the live user.
#
#  Exit codes:
#    0 — success (or not in live mode — clean no-op)
#    1 — unexpected fatal error
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

# ---------------------------------------------------------------------------
# Logging helpers
# ---------------------------------------------------------------------------
readonly LOG_TAG="ogos-live-setup"

log_info()  { echo "[INFO]  ${LOG_TAG}: $*"; }
log_warn()  { echo "[WARN]  ${LOG_TAG}: $*" >&2; }
log_error() { echo "[ERROR] ${LOG_TAG}: $*" >&2; }
log_step()  { echo ""; echo ">>> ${LOG_TAG}: $*"; }

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
LIVE_USER="gamer"
LIVE_HOME="/home/${LIVE_USER}"
CMDLINE="$(cat /proc/cmdline)"
SETUP_STAMP="/var/lib/ogos-live/.setup-done"

# ---------------------------------------------------------------------------
# Helpers: parse kernel cmdline
# ---------------------------------------------------------------------------
is_live()        { [[ "${CMDLINE}" == *"boot=live"* ]]; }
is_installer()   { [[ "${CMDLINE}" == *"ogos-installer"* ]]; }
is_recovery()    { [[ "${CMDLINE}" == *"live-recovery"* ]]; }
has_persistence(){ [[ "${CMDLINE}" == *"persistence"* ]]; }

# ---------------------------------------------------------------------------
# Guard: only run in live mode
# ---------------------------------------------------------------------------
if ! is_live; then
    log_info "boot=live not found in /proc/cmdline — not a live boot. Exiting cleanly."
    exit 0
fi

log_info "Live mode detected. Starting OpenGame OS live environment setup."
log_info "Kernel cmdline: ${CMDLINE}"

# ---------------------------------------------------------------------------
# Guard: run only once (idempotency)
# ---------------------------------------------------------------------------
if [[ -f "${SETUP_STAMP}" ]]; then
    log_info "Setup stamp found at ${SETUP_STAMP} — already configured. Exiting."
    exit 0
fi

# ---------------------------------------------------------------------------
# Stage 1: CPU performance governor
# ---------------------------------------------------------------------------
log_step "Stage 1: Configuring CPU governor"

if is_recovery; then
    log_info "Live recovery mode detected — skipping CPU governor change to preserve stability."
else
    CPU_COUNT=0
    CPU_FAILED=0

    for gov_path in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        # The glob may not expand if cpufreq is not available (e.g., VMs, containers)
        [[ -e "${gov_path}" ]] || continue
        if echo "performance" > "${gov_path}" 2>/dev/null; then
            (( CPU_COUNT++ )) || true
        else
            log_warn "Could not set governor for ${gov_path} (driver may not support it)"
            (( CPU_FAILED++ )) || true
        fi
    done

    if [[ ${CPU_COUNT} -gt 0 ]]; then
        log_info "Set 'performance' governor on ${CPU_COUNT} CPU core(s)."
    else
        log_warn "No cpufreq nodes found — CPU frequency scaling not available on this platform."
    fi

    if [[ ${CPU_FAILED} -gt 0 ]]; then
        log_warn "${CPU_FAILED} core(s) could not be set to performance mode."
    fi
fi

# Also raise the process scheduler to be more interactive-friendly.
# SCHED_OTHER with negative nice for the live session parent group.
if command -v renice &>/dev/null; then
    renice -n -5 -p $$ 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# Stage 2: Write welcome banner to /tmp
# ---------------------------------------------------------------------------
log_step "Stage 2: Writing welcome message"

cat > /tmp/ogos-live-welcome.txt << 'WELCOME_EOF'
╔══════════════════════════════════════════════════════════════╗
║           Welcome to OpenGame OS Live Mode!                  ║
╠══════════════════════════════════════════════════════════════╣
║                                                              ║
║   You are running OpenGame OS directly from USB.             ║
║   Nothing is being written to your hard drive.               ║
║                                                              ║
║   ▶  Try games, test hardware, explore the OS.               ║
║   ▶  Press  F4  or click "Install to Disk" to install.       ║
║   ▶  Your session data is stored in RAM only.                ║
║                                                              ║
║   Controller Support : Plug-and-play (Xbox, PS, Switch Pro)  ║
║   GPU Drivers        : Mesa / NVIDIA / AMD loaded            ║
║   Audio              : PipeWire ready                        ║
║                                                              ║
╠══════════════════════════════════════════════════════════════╣
║  Tip: Run  ogos-install  in a terminal to start setup.       ║
╚══════════════════════════════════════════════════════════════╝
WELCOME_EOF

chmod 644 /tmp/ogos-live-welcome.txt
log_info "Welcome message written to /tmp/ogos-live-welcome.txt"

# Also print it to the system journal so it appears in early boot logs
cat /tmp/ogos-live-welcome.txt | while IFS= read -r line; do
    log_info "${line}"
done

# ---------------------------------------------------------------------------
# Stage 3: Set up gamer user home directory
# ---------------------------------------------------------------------------
log_step "Stage 3: Setting up gamer user home environment"

# Ensure the live user exists (debootstrap/live-build should have created it,
# but be defensive in case this runs in a non-standard image)
if ! id "${LIVE_USER}" &>/dev/null; then
    log_warn "User '${LIVE_USER}' does not exist — creating now."
    useradd \
        --create-home \
        --shell /bin/bash \
        --comment "OpenGame OS Live User" \
        --groups sudo,video,input,audio,plugdev,netdev \
        "${LIVE_USER}"
fi

# --- XDG base directories ---------------------------------------------------
sudo -u "${LIVE_USER}" mkdir -p \
    "${LIVE_HOME}/.opengameos" \
    "${LIVE_HOME}/.config" \
    "${LIVE_HOME}/.config/ogos" \
    "${LIVE_HOME}/.local" \
    "${LIVE_HOME}/.local/share" \
    "${LIVE_HOME}/.local/share/applications" \
    "${LIVE_HOME}/.local/bin" \
    "${LIVE_HOME}/.cache" \
    "${LIVE_HOME}/Games" \
    "${LIVE_HOME}/Downloads" \
    "${LIVE_HOME}/Screenshots"

# --- .bashrc with a nice gaming-themed prompt --------------------------------
# Only write if the file is the default skeleton or absent
if [[ ! -f "${LIVE_HOME}/.bashrc" ]] || grep -q "# ogos-live-bashrc" "${LIVE_HOME}/.bashrc" 2>/dev/null || [[ "$(wc -c < "${LIVE_HOME}/.bashrc")" -lt 64 ]]; then
    cat > "${LIVE_HOME}/.bashrc" << 'BASHRC_EOF'
# ogos-live-bashrc — OpenGame OS live mode shell config
# This file is auto-generated on first live boot.

# Source global definitions if present
[[ -f /etc/bashrc ]] && . /etc/bashrc
[[ -f /etc/bash.bashrc ]] && . /etc/bash.bashrc

# --- History ---------------------------------------------------------------
HISTSIZE=1000
HISTFILESIZE=2000
HISTCONTROL=ignoreboth:erasedups
shopt -s histappend

# --- Shell options ---------------------------------------------------------
shopt -s checkwinsize
shopt -s globstar 2>/dev/null || true

# --- Colour support --------------------------------------------------------
if [[ -x /usr/bin/tput ]] && tput setaf 1 &>/dev/null; then
    HAS_COLOR=true
else
    HAS_COLOR=false
fi

# --- Prompt ----------------------------------------------------------------
# Format:  🎮 gamer@ogos-live [~/Games] $
if [[ "${HAS_COLOR}" == true ]]; then
    _C_RESET='\[\033[0m\]'
    _C_USER='\[\033[1;32m\]'   # bold green  — username
    _C_HOST='\[\033[1;36m\]'   # bold cyan   — hostname
    _C_PATH='\[\033[1;34m\]'   # bold blue   — path
    _C_GIT='\[\033[1;33m\]'    # bold yellow — git branch
    _C_LIVE='\[\033[1;35m\]'   # bold magenta — LIVE badge
    PS1="${_C_LIVE}[LIVE]${_C_RESET} ${_C_USER}\u${_C_RESET}@${_C_HOST}\h${_C_RESET} ${_C_PATH}\w${_C_RESET}\$ "
else
    PS1='[LIVE] \u@\h \w\$ '
fi

# --- Useful aliases ---------------------------------------------------------
alias ls='ls --color=auto'
alias ll='ls -alF --color=auto'
alias la='ls -A --color=auto'
alias l='ls -CF --color=auto'
alias grep='grep --color=auto'
alias df='df -h'
alias du='du -h'
alias free='free -h'

# OpenGame OS specific shortcuts
alias ogos-install='sudo python3 /opt/ogos-installer/graphical-installer.py'
alias ogos-status='systemctl status ogos-*.service'
alias ogos-logs='journalctl -u ogos-live-setup -u ogos-game-session --no-pager -n 60'
alias games='cd ~/Games && ls -la'
alias controllers='ls /dev/input/by-id/ | grep -i -E "joystick|gamepad|controller"'
alias gpu-info='glxinfo 2>/dev/null | grep -E "OpenGL vendor|OpenGL renderer|OpenGL version" || echo "glxinfo not available"'

# Show welcome message again on demand
alias welcome='cat /tmp/ogos-live-welcome.txt'

# Quick install shortcut
alias install-ogos='sudo /opt/ogos-installer/cli-installer.sh'

# --- PATH additions ---------------------------------------------------------
[[ -d "${HOME}/.local/bin" ]] && export PATH="${HOME}/.local/bin:${PATH}"
[[ -d "/opt/ogos-services" ]] && export PATH="/opt/ogos-services:${PATH}"

# --- Environment ------------------------------------------------------------
export EDITOR=nano
export VISUAL=nano
export PAGER=less
export LESS='-R --quit-if-one-screen'

# XDG base dir spec
export XDG_DATA_HOME="${HOME}/.local/share"
export XDG_CONFIG_HOME="${HOME}/.config"
export XDG_CACHE_HOME="${HOME}/.cache"
export XDG_STATE_HOME="${HOME}/.local/state"

# Live mode flag — the launcher reads this to show the "Install" button
export OGOS_LIVE_MODE=1

# --- Greeting ---------------------------------------------------------------
if [[ -f /tmp/ogos-live-welcome.txt ]] && [[ "${SHLVL}" -eq 1 ]]; then
    echo ""
    cat /tmp/ogos-live-welcome.txt
    echo ""
    echo "  Type 'welcome' to see this message again."
    echo "  Type 'ogos-install' to launch the graphical installer."
    echo ""
fi
BASHRC_EOF

    chown "${LIVE_USER}:${LIVE_USER}" "${LIVE_HOME}/.bashrc"
    log_info ".bashrc written."
fi

# --- .profile ---------------------------------------------------------------
if [[ ! -f "${LIVE_HOME}/.profile" ]]; then
    cat > "${LIVE_HOME}/.profile" << 'PROFILE_EOF'
# OpenGame OS live mode .profile
[[ -f ~/.bashrc ]] && . ~/.bashrc

# Add snap binaries if available
[[ -d /snap/bin ]] && export PATH="/snap/bin:${PATH}"
PROFILE_EOF
    chown "${LIVE_USER}:${LIVE_USER}" "${LIVE_HOME}/.profile"
fi

# --- .config/ogos/settings.json  (default launcher prefs for live mode) ----
if [[ ! -f "${LIVE_HOME}/.config/ogos/settings.json" ]]; then
    cat > "${LIVE_HOME}/.config/ogos/settings.json" << 'SETTINGS_EOF'
{
  "_comment": "Auto-generated defaults for OpenGame OS live mode. Edit as desired.",
  "display": {
    "resolution": "auto",
    "refresh_rate": "auto",
    "vsync": true,
    "hdr": false
  },
  "audio": {
    "backend": "pipewire",
    "output_device": "auto",
    "volume": 75
  },
  "gaming": {
    "performance_overlay": false,
    "steam_runtime": "auto",
    "controller_rumble": true
  },
  "live": {
    "show_install_prompt": true,
    "install_button_visible": true
  }
}
SETTINGS_EOF
    chown "${LIVE_USER}:${LIVE_USER}" "${LIVE_HOME}/.config/ogos/settings.json"
    log_info "Default launcher settings written."
fi

# ---------------------------------------------------------------------------
# Stage 4: Write live-mode.json for the launcher
# ---------------------------------------------------------------------------
log_step "Stage 4: Writing live-mode config for launcher"

# Determine source device (the USB stick we booted from)
SOURCE_DEVICE="unknown"
if SOURCE_DEVICE_TRY="$(findmnt -n -o SOURCE /run/live/medium 2>/dev/null)"; then
    SOURCE_DEVICE="${SOURCE_DEVICE_TRY}"
elif SOURCE_DEVICE_TRY="$(findmnt -n -o SOURCE /lib/live/mount/medium 2>/dev/null)"; then
    SOURCE_DEVICE="${SOURCE_DEVICE_TRY}"
fi

# Persistence state
PERSISTENCE_ACTIVE="false"
has_persistence && PERSISTENCE_ACTIVE="true"

# Recovery mode state
RECOVERY_ACTIVE="false"
is_recovery && RECOVERY_ACTIVE="true"

mkdir -p "${LIVE_HOME}/.opengameos"

cat > "${LIVE_HOME}/.opengameos/live-mode.json" << LIVEJSON_EOF
{
  "_comment": "Written by ogos-live-setup.sh on first boot. Do not edit manually.",
  "live_mode": true,
  "persistence": ${PERSISTENCE_ACTIVE},
  "recovery_mode": ${RECOVERY_ACTIVE},
  "installer_mode": $(is_installer && echo "true" || echo "false"),
  "source_device": "${SOURCE_DEVICE}",
  "setup_timestamp": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "kernel_cmdline": "$(echo "${CMDLINE}" | sed 's/"/\\"/g')",
  "ogos_version": "$(cat /etc/ogos-release 2>/dev/null || echo 'unknown')"
}
LIVEJSON_EOF

chown "${LIVE_USER}:${LIVE_USER}" "${LIVE_HOME}/.opengameos/live-mode.json"
chmod 644 "${LIVE_HOME}/.opengameos/live-mode.json"
log_info "live-mode.json written:"
cat "${LIVE_HOME}/.opengameos/live-mode.json" | while IFS= read -r line; do
    log_info "  ${line}"
done

# ---------------------------------------------------------------------------
# Stage 5: Optional — launch graphical installer
# ---------------------------------------------------------------------------
log_step "Stage 5: Checking for installer mode"

if is_installer; then
    log_info "ogos-installer detected on cmdline — launching graphical installer."

    INSTALLER_BIN="/opt/ogos-installer/graphical-installer.py"

    if [[ ! -f "${INSTALLER_BIN}" ]]; then
        log_error "Installer binary not found at ${INSTALLER_BIN}."
        log_error "Falling back to normal live mode (gaming launcher will start)."
    else
        # Wait for the display to be available (give DM up to 30 seconds)
        DISPLAY_WAIT=0
        until sudo -u "${LIVE_USER}" DISPLAY=:0 xdpyinfo &>/dev/null 2>&1; do
            if [[ ${DISPLAY_WAIT} -ge 30 ]]; then
                log_warn "Display :0 not available after 30 seconds — launching installer anyway."
                break
            fi
            log_info "Waiting for display :0 ... (${DISPLAY_WAIT}s)"
            sleep 1
            (( DISPLAY_WAIT++ )) || true
        done

        # Launch the installer as the live user, detached from this script
        sudo -u "${LIVE_USER}" \
            DISPLAY=:0 \
            XAUTHORITY="${LIVE_HOME}/.Xauthority" \
            OGOS_LIVE_MODE=1 \
            python3 "${INSTALLER_BIN}" \
            </dev/null >/var/log/ogos-installer.log 2>&1 &

        INSTALLER_PID=$!
        log_info "Graphical installer started (PID ${INSTALLER_PID})."
        log_info "Installer log: /var/log/ogos-installer.log"
    fi
else
    log_info "Normal live mode — gaming launcher will start via ogos-game-session.service."
fi

# ---------------------------------------------------------------------------
# Stage 6: Miscellaneous live-mode tweaks
# ---------------------------------------------------------------------------
log_step "Stage 6: Applying live mode tweaks"

# Disable screen blanking / DPMS — live users shouldn't have the screen go dark
# while exploring or waiting for the installer to boot.
if command -v xset &>/dev/null; then
    sudo -u "${LIVE_USER}" DISPLAY=:0 xset s off 2>/dev/null || true
    sudo -u "${LIVE_USER}" DISPLAY=:0 xset -dpms 2>/dev/null || true
    log_info "Screen blanking disabled."
fi

# Increase inotify limits — Steam and game engines watch many files
if [[ -f /proc/sys/fs/inotify/max_user_watches ]]; then
    echo 524288 > /proc/sys/fs/inotify/max_user_watches 2>/dev/null || true
fi
if [[ -f /proc/sys/fs/inotify/max_user_instances ]]; then
    echo 1024 > /proc/sys/fs/inotify/max_user_instances 2>/dev/null || true
fi
log_info "inotify limits raised."

# vm.swappiness = 10 — in live mode all we have is RAM + maybe zram,
# avoid swapping unless truly necessary
echo 10 > /proc/sys/vm/swappiness 2>/dev/null || true
log_info "vm.swappiness set to 10."

# Increase the async I/O request limit for game asset streaming
echo 1048576 > /proc/sys/fs/aio-max-nr 2>/dev/null || true

# Write network performance hints (for online gaming / game downloads)
echo 4194304 > /proc/sys/net/core/rmem_max 2>/dev/null || true
echo 4194304 > /proc/sys/net/core/wmem_max 2>/dev/null || true
log_info "Network socket buffers tuned."

# ---------------------------------------------------------------------------
# Stage 7: Record setup completion
# ---------------------------------------------------------------------------
log_step "Stage 7: Finalising"

mkdir -p "$(dirname "${SETUP_STAMP}")"
cat > "${SETUP_STAMP}" << STAMP_EOF
# OpenGame OS live mode setup completed
timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
live_user=${LIVE_USER}
installer_mode=$(is_installer && echo "true" || echo "false")
persistence=$(has_persistence && echo "true" || echo "false")
STAMP_EOF

log_info "Setup complete. Stamp written to ${SETUP_STAMP}."
log_info "OpenGame OS live environment is ready."
exit 0
