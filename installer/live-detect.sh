#!/usr/bin/env bash
# =============================================================================
#  OpenGame OS — Live Mode Detection
#  File: /opt/ogos-installer/live-detect.sh  (also at installer/live-detect.sh)
#
#  Detects whether the system is currently running from a live USB/ISO and
#  whether the installer was triggered via the GRUB "Install to Disk" entry.
#
#  Usage (source this file; do NOT execute it directly):
#    source /opt/ogos-installer/live-detect.sh
#
#  After sourcing, the following are available:
#    Variables:
#      OGOS_LIVE_MODE=1      — set if running in live mode
#      OGOS_INSTALLER_MODE=1 — set if ogos-installer flag was in kernel cmdline
#      OGOS_LIVE_DEVICE      — path to the live USB block device (e.g. /dev/sdb)
#      OGOS_SQUASHFS_PATH    — path to filesystem.squashfs on the live medium
#
#    Functions:
#      is_live_mode()         — returns 0 (true) if live, 1 (false) otherwise
#      is_installer_mode()    — returns 0 (true) if installer was triggered
#      get_live_device()      — prints the USB device path and returns 0, or
#                               returns 1 if not found
#      get_squashfs_path()    — prints the path to filesystem.squashfs and
#                               returns 0, or returns 1 if not found
#
#  Detection strategy (all three must pass to confirm live mode):
#    1. /proc/cmdline contains "boot=live"
#    2. /proc/cmdline contains "ogos-installer" (installer mode only)
#    3. /run/live or /media/cdrom is an active mount point
# =============================================================================

# Guard against being sourced more than once
[[ -n "${_OGOS_LIVE_DETECT_LOADED:-}" ]] && return 0
_OGOS_LIVE_DETECT_LOADED=1

# Strict mode — only set if we are being executed, not sourced.
# (Sourcing with set -e can break the caller's script.)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    set -euo pipefail
fi

# ---------------------------------------------------------------------------
# Internal helpers
# ---------------------------------------------------------------------------

# _cmdline_contains WORD
#   Returns 0 if the kernel command line contains the exact word WORD.
_cmdline_contains() {
    local word="$1"
    local cmdline
    cmdline=$(cat /proc/cmdline 2>/dev/null) || return 1
    # Use word-boundary matching via grep
    grep -qw -- "$word" <<< "$cmdline"
}

# _is_mounted PATH
#   Returns 0 if PATH is listed as a mount point in /proc/mounts.
_is_mounted() {
    grep -qs " $1 " /proc/mounts 2>/dev/null
}

# ---------------------------------------------------------------------------
# Primary detection
# ---------------------------------------------------------------------------

# Step 1 — kernel command line: boot=live
_LIVE_CMDLINE=0
if _cmdline_contains "boot=live"; then
    _LIVE_CMDLINE=1
fi

# Step 2 — kernel command line: ogos-installer
_INSTALLER_CMDLINE=0
if _cmdline_contains "ogos-installer"; then
    _INSTALLER_CMDLINE=1
fi

# Step 3 — live mount points
_LIVE_MOUNTED=0
for _mp in /run/live /run/live/medium /media/cdrom /cdrom /lib/live/mount/medium; do
    if _is_mounted "$_mp" || [[ -d "$_mp" && "$(ls -A "$_mp" 2>/dev/null)" ]]; then
        _LIVE_MOUNTED=1
        break
    fi
done
unset _mp

# ---------------------------------------------------------------------------
# Export environment variables
# ---------------------------------------------------------------------------

# OGOS_LIVE_MODE: set to 1 when boot=live is in cmdline AND live mount exists.
if [[ $_LIVE_CMDLINE -eq 1 && $_LIVE_MOUNTED -eq 1 ]]; then
    export OGOS_LIVE_MODE=1
else
    # Allow override: if /proc/cmdline is unavailable (e.g. running tests),
    # fall back to checking for the live directory structure.
    if [[ -d /run/live/medium/live || -d /lib/live/mount/medium ]]; then
        export OGOS_LIVE_MODE=1
    else
        export OGOS_LIVE_MODE=0
    fi
fi

# OGOS_INSTALLER_MODE: set to 1 when ogos-installer was in cmdline.
if [[ $_INSTALLER_CMDLINE -eq 1 ]]; then
    export OGOS_INSTALLER_MODE=1
else
    export OGOS_INSTALLER_MODE=0
fi

# ---------------------------------------------------------------------------
# Public functions
# ---------------------------------------------------------------------------

# is_live_mode
#   Returns 0 (true)  if the system is running in live mode.
#   Returns 1 (false) otherwise.
#
#   Example:
#     if is_live_mode; then
#         echo "We are live!"
#     fi
is_live_mode() {
    [[ "${OGOS_LIVE_MODE:-0}" -eq 1 ]]
}

# is_installer_mode
#   Returns 0 (true)  if the GRUB "Install to Disk" entry was used.
#   Returns 1 (false) otherwise.
#
#   Example:
#     if is_installer_mode; then
#         launch_graphical_installer
#     fi
is_installer_mode() {
    [[ "${OGOS_INSTALLER_MODE:-0}" -eq 1 ]]
}

# get_live_device
#   Prints the block device path for the live USB (e.g. /dev/sdb).
#   Returns 0 on success, 1 if the device cannot be determined.
#
#   Strategy:
#     1. Check /proc/mounts for the live medium mount point.
#     2. Strip any partition number to get the base device.
#     3. Fall back to searching for removable block devices.
#
#   Example:
#     device=$(get_live_device) && echo "Live USB: $device"
get_live_device() {
    local dev=""

    # Candidate mount points where live-boot mounts the USB medium
    local mount_points=(
        /run/live/medium
        /lib/live/mount/medium
        /cdrom
        /media/cdrom
    )

    for mp in "${mount_points[@]}"; do
        if _is_mounted "$mp"; then
            # Extract the device column from /proc/mounts
            dev=$(awk -v mp="$mp" '$2 == mp {print $1; exit}' /proc/mounts)
            [[ -n "$dev" ]] && break
        fi
    done

    # If still not found, try findmnt (more reliable on modern systems)
    if [[ -z "$dev" ]] && command -v findmnt &>/dev/null; then
        for mp in "${mount_points[@]}"; do
            dev=$(findmnt -n -o SOURCE "$mp" 2>/dev/null) && break
        done
    fi

    if [[ -z "$dev" ]]; then
        # Last resort: find a removable block device with a live filesystem
        for blkdev in /sys/block/sd* /sys/block/vd* /sys/block/nvme*; do
            [[ -e "$blkdev/removable" ]] || continue
            local removable
            removable=$(cat "$blkdev/removable" 2>/dev/null)
            if [[ "$removable" == "1" ]]; then
                dev="/dev/$(basename "$blkdev")"
                break
            fi
        done
    fi

    if [[ -z "$dev" ]]; then
        echo "ERROR: Could not determine live device." >&2
        return 1
    fi

    # Strip partition number to get the base block device
    # e.g. /dev/sdb1 → /dev/sdb, /dev/nvme0n1p1 → /dev/nvme0n1
    if [[ "$dev" =~ ^(/dev/[a-z]+)([0-9]+)$ ]]; then
        dev="${BASH_REMATCH[1]}"
    elif [[ "$dev" =~ ^(/dev/nvme[0-9]+n[0-9]+)p[0-9]+$ ]]; then
        dev="${BASH_REMATCH[1]}"
    fi

    # Export for other scripts to use without calling this function again
    export OGOS_LIVE_DEVICE="$dev"
    echo "$dev"
    return 0
}

# get_squashfs_path
#   Prints the full path to filesystem.squashfs on the live medium.
#   Returns 0 on success, 1 if the file cannot be found.
#
#   Searches common locations used by live-boot and Debian live systems.
#
#   Example:
#     squashfs=$(get_squashfs_path) && unsquashfs -d /target "$squashfs"
get_squashfs_path() {
    local search_dirs=(
        /run/live/medium/live
        /lib/live/mount/medium/live
        /cdrom/live
        /media/cdrom/live
        /run/live/medium/casper      # Ubuntu casper layout
        /lib/live/mount/medium/casper
    )

    for dir in "${search_dirs[@]}"; do
        if [[ -f "$dir/filesystem.squashfs" ]]; then
            export OGOS_SQUASHFS_PATH="$dir/filesystem.squashfs"
            echo "$dir/filesystem.squashfs"
            return 0
        fi
    done

    # Wider search as a fallback (slower but thorough)
    local found
    found=$(find /run/live /lib/live /cdrom /media -name "filesystem.squashfs" \
                 -maxdepth 6 2>/dev/null | head -1)

    if [[ -n "$found" ]]; then
        export OGOS_SQUASHFS_PATH="$found"
        echo "$found"
        return 0
    fi

    echo "ERROR: filesystem.squashfs not found on live medium." >&2
    return 1
}

# ---------------------------------------------------------------------------
# Informational output when executed directly (not sourced)
# ---------------------------------------------------------------------------
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    echo "=== OpenGame OS Live Detection ==="
    echo ""

    if is_live_mode; then
        echo "  Live mode    : YES"
    else
        echo "  Live mode    : NO"
    fi

    if is_installer_mode; then
        echo "  Installer    : YES (ogos-installer flag detected)"
    else
        echo "  Installer    : NO"
    fi

    echo ""
    echo "  OGOS_LIVE_MODE      = ${OGOS_LIVE_MODE}"
    echo "  OGOS_INSTALLER_MODE = ${OGOS_INSTALLER_MODE}"
    echo ""

    if is_live_mode; then
        echo -n "  Live device  : "
        get_live_device || true

        echo -n "  squashfs     : "
        get_squashfs_path || true
    fi

    echo ""
fi
