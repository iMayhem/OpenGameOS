#!/usr/bin/env bash
# OpenGame OS — Privileged Helper Installer
# Installs ogos-system-helper and its policy/sudoers files.
#
# Usage (run as root, or with sudo):
#   sudo bash install-helper.sh [--uninstall]
#
# What it does:
#   1. Copies ogos-system-helper  → /usr/local/bin/
#   2. Copies ogos.rules          → /usr/share/polkit-1/rules.d/10-ogos.rules
#   3. Validates and copies ogos.sudoers → /etc/sudoers.d/ogos
#   4. Creates the "ogos" system group (if absent)
#   5. Adds the invoking user (SUDO_USER or current user) to the ogos group

set -euo pipefail

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

HELPER_SRC="$SCRIPT_DIR/ogos-system-helper"
HELPER_DST="/usr/local/bin/ogos-system-helper"

RULES_SRC="$SCRIPT_DIR/ogos.rules"
RULES_DST="/usr/share/polkit-1/rules.d/10-ogos.rules"

SUDOERS_SRC="$SCRIPT_DIR/ogos.sudoers"
SUDOERS_DST="/etc/sudoers.d/ogos"

OGOS_GROUP="ogos"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info()  { echo "[INFO]  $*"; }
warn()  { echo "[WARN]  $*" >&2; }
die()   { echo "[ERROR] $*" >&2; exit 1; }

require_root() {
    [[ "$(id -u)" -eq 0 ]] || die "This script must be run as root (use sudo)."
}

# ---------------------------------------------------------------------------
# Uninstall path
# ---------------------------------------------------------------------------
if [[ "${1:-}" == "--uninstall" ]]; then
    require_root
    info "Removing OpenGame OS helper files…"
    rm -f "$HELPER_DST"
    rm -f "$RULES_DST"
    rm -f "$SUDOERS_DST"
    info "Done. The 'ogos' group and its members are left unchanged."
    exit 0
fi

# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------
require_root

# Verify source files exist
[[ -f "$HELPER_SRC" ]]  || die "Source file not found: $HELPER_SRC"
[[ -f "$RULES_SRC" ]]   || die "Source file not found: $RULES_SRC"
[[ -f "$SUDOERS_SRC" ]] || die "Source file not found: $SUDOERS_SRC"

# 1. Install the helper binary
info "Installing helper: $HELPER_DST"
install -m 0755 -o root -g root "$HELPER_SRC" "$HELPER_DST"

# 2. Install polkit rules (only if polkit rules dir exists)
POLKIT_DIR="/usr/share/polkit-1/rules.d"
if [[ -d "$POLKIT_DIR" ]]; then
    info "Installing polkit rules: $RULES_DST"
    install -m 0644 -o root -g root "$RULES_SRC" "$RULES_DST"
else
    warn "polkit rules.d not found ($POLKIT_DIR) — skipping polkit rule."
    warn "pkexec-based privilege escalation will NOT work without polkit."
fi

# 3. Validate and install sudoers drop-in
info "Validating sudoers file with visudo…"
# Write to a temp file, validate, then move into place
TMP_SUDOERS="$(mktemp /tmp/ogos-sudoers.XXXXXX)"
cp "$SUDOERS_SRC" "$TMP_SUDOERS"
chmod 0440 "$TMP_SUDOERS"

if visudo -c -f "$TMP_SUDOERS"; then
    install -m 0440 -o root -g root "$TMP_SUDOERS" "$SUDOERS_DST"
    info "Installed sudoers drop-in: $SUDOERS_DST"
else
    rm -f "$TMP_SUDOERS"
    die "visudo validation failed — sudoers file NOT installed."
fi
rm -f "$TMP_SUDOERS"

# 4. Create ogos group if it does not exist
if ! getent group "$OGOS_GROUP" &>/dev/null; then
    info "Creating system group: $OGOS_GROUP"
    groupadd --system "$OGOS_GROUP"
else
    info "Group '$OGOS_GROUP' already exists — skipping."
fi

# 5. Add the calling user to the ogos group
#    SUDO_USER is set when the script is invoked with `sudo`; fall back to
#    the current user if running directly as root in a container / CI.
TARGET_USER="${SUDO_USER:-}"
if [[ -z "$TARGET_USER" ]]; then
    # Try loginctl / logname as a fallback
    TARGET_USER="$(logname 2>/dev/null || true)"
fi

if [[ -n "$TARGET_USER" && "$TARGET_USER" != "root" ]]; then
    if id -nG "$TARGET_USER" | tr ' ' '\n' | grep -qx "$OGOS_GROUP"; then
        info "User '$TARGET_USER' is already in group '$OGOS_GROUP' — skipping."
    else
        info "Adding '$TARGET_USER' to group '$OGOS_GROUP'…"
        usermod -aG "$OGOS_GROUP" "$TARGET_USER"
        warn "Group membership change takes effect on NEXT LOGIN (or run: newgrp ogos)."
    fi
else
    warn "Could not determine target user — skipping group membership step."
    warn "Manually add your user: sudo usermod -aG ogos <username>"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo ""
echo "======================================================"
echo " OpenGame OS privileged helper installed successfully."
echo "======================================================"
echo " Binary:   $HELPER_DST"
[[ -f "$RULES_DST"   ]] && echo " Polkit:   $RULES_DST"
[[ -f "$SUDOERS_DST" ]] && echo " Sudoers:  $SUDOERS_DST"
echo " Group:    $OGOS_GROUP"
echo ""
echo " Test it (as a normal user in the ogos group):"
echo "   pkexec $HELPER_DST cpu-governor performance"
echo "   sudo   $HELPER_DST gpu-profile auto"
echo "======================================================"
