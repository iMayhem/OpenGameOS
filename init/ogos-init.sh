#!/bin/bash
# =============================================================================
# OpenGame OS — Primary Init Script
# File: /init/ogos-init.sh
#
# Role: Early userspace initializer — run as PID 1 (or invoked by a minimal
#       initramfs stub) immediately after the kernel hands off control.
#
# Design philosophy:
#   • Minimal — only what a gaming session needs, nothing else.
#   • Fast — every mount, device permission, and cgroup operation is ordered
#     to shorten the critical path to the first frame on screen.
#   • Explicit — no silent failures; every fatal step is guarded.
#   • Gaming-first — GPU, audio, and input get elevated priority from the
#     very first millisecond of userspace.
#
# Boot time target: < 3 s from kernel start to Wayland compositor ready.
#
# Dependencies (must be on the initramfs or early rootfs):
#   bash, mount, mkdir, chmod, chown, mknod, ln, udevd (eudev/systemd-udevd),
#   modprobe, sysctl, cgroupfs-mount (or manual cgroup mounts).
# =============================================================================

set -euo pipefail

# ---------------------------------------------------------------------------
# 0. CONSTANTS & PATHS
# ---------------------------------------------------------------------------
readonly OGOS_VERSION="0.1.0"
readonly LOG_FILE="/var/log/ogos-init.log"
readonly REAL_INIT="/usr/lib/systemd/systemd"   # hand off to systemd after setup
readonly HOSTNAME_FILE="/etc/hostname"
readonly SYSCTL_CONF="/etc/ogos-sysctl.conf"

# Colour helpers (only when stdout is a tty — suppressed in log file)
if [ -t 1 ]; then
    RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
    CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; CYAN=''; BOLD=''; RESET=''
fi

# ---------------------------------------------------------------------------
# 1. LOGGING
# ---------------------------------------------------------------------------
# We log to both the kernel ring buffer (via /dev/kmsg once it is available)
# and to a plain file in /var/log once the rootfs is writable.

_ts() { date '+%Y-%m-%dT%H:%M:%S.%3N' 2>/dev/null || echo "T+0"; }

log_info()  { echo -e "${GREEN}[INIT]${RESET} $(_ts)  INFO  $*"; }
log_warn()  { echo -e "${YELLOW}[INIT]${RESET} $(_ts)  WARN  $*" >&2; }
log_error() { echo -e "${RED}[INIT]${RESET} $(_ts) ERROR  $*" >&2; }
log_step()  { echo -e "${CYAN}${BOLD}[INIT]${RESET} $(_ts) >>>>> $*"; }

kmsg() {
    # Write to kernel message buffer if available
    if [ -w /dev/kmsg ]; then
        echo "<6>ogos-init: $*" > /dev/kmsg
    fi
}

die() {
    log_error "FATAL: $*"
    kmsg "FATAL: $* — dropping to emergency shell"
    # Attempt to launch an emergency shell on tty1
    exec /bin/bash --login < /dev/tty1 > /dev/tty1 2>&1 || exec /bin/sh
}

# Redirect all output to log file once /var is mounted (see section 4).
# Until then, output goes to the current console (tty1 / serial).

# ---------------------------------------------------------------------------
# 2. VERY EARLY DEVICES — /dev/null, /dev/kmsg, /dev/console
#    These three must exist before anything else can safely run.
# ---------------------------------------------------------------------------
log_step "Stage 0 — Very early device nodes"

# The kernel usually provides a minimal devtmpfs; mount it if not already up.
if ! mountpoint -q /dev 2>/dev/null; then
    mount -t devtmpfs -o mode=0755,nosuid devtmpfs /dev \
        || die "Cannot mount devtmpfs on /dev"
    log_info "Mounted devtmpfs on /dev"
fi

# Ensure indispensable nodes exist even if devtmpfs is sparse.
[ -c /dev/null ]    || mknod -m 0666 /dev/null    c 1 3
[ -c /dev/zero ]    || mknod -m 0666 /dev/zero    c 1 5
[ -c /dev/random ]  || mknod -m 0666 /dev/random  c 1 8
[ -c /dev/urandom ] || mknod -m 0666 /dev/urandom c 1 9
[ -c /dev/kmsg ]    || mknod -m 0600 /dev/kmsg    c 1 11
[ -c /dev/tty ]     || mknod -m 0666 /dev/tty     c 5 0
[ -c /dev/console ] || mknod -m 0600 /dev/console c 5 1
[ -c /dev/tty1 ]    || mknod -m 0620 /dev/tty1    c 4 1

kmsg "ogos-init ${OGOS_VERSION} starting"

# ---------------------------------------------------------------------------
# 3. VIRTUAL FILESYSTEMS
#    Order matters: proc → sys → (cgroups need sys) → tmpfs → run → devpts
# ---------------------------------------------------------------------------
log_step "Stage 1 — Virtual filesystems"

_mount_if_needed() {
    local fstype="$1" opts="$2" src="$3" tgt="$4"
    if mountpoint -q "$tgt" 2>/dev/null; then
        log_info "Already mounted: $tgt"
        return 0
    fi
    mkdir -p "$tgt"
    mount -t "$fstype" -o "$opts" "$src" "$tgt" \
        || die "Cannot mount $fstype on $tgt"
    log_info "Mounted $fstype → $tgt  (options: $opts)"
}

# proc — required by almost everything
_mount_if_needed proc "nosuid,noexec,nodev" proc /proc

# sys — required for udev, cgroups, GPU, etc.
_mount_if_needed sysfs "nosuid,noexec,nodev" sysfs /sys

# security / smack / apparmor FS (best-effort)
_mount_if_needed securityfs defaults securityfs /sys/kernel/security 2>/dev/null || true

# efivarfs — needed for boot variable management (best-effort on non-EFI)
_mount_if_needed efivarfs defaults efivarfs /sys/firmware/efi/efivars 2>/dev/null || true

# /run — volatile runtime data, must be tmpfs
# Size: 10% of RAM or 256 MiB, whichever is smaller — gaming OSes need headroom.
_mount_if_needed tmpfs "mode=0755,nosuid,nodev,size=256m" tmpfs /run

# /run/lock
mkdir -p /run/lock
chmod 1777 /run/lock

# devpts — for TTYs and pseudo-terminals
mkdir -p /dev/pts
_mount_if_needed devpts "gid=5,mode=0620,nosuid,noexec" devpts /dev/pts

# /dev/shm — POSIX shared memory; used heavily by PipeWire, Vulkan, game engines
mkdir -p /dev/shm
_mount_if_needed tmpfs "mode=1777,nosuid,nodev" tmpfs /dev/shm

# /tmp — tmpfs keeps it in RAM; fast scratch space for game caches / shader precomp
# Size: up to 1 GiB — shaders can be large.
_mount_if_needed tmpfs "mode=1777,nosuid,nodev,size=1024m" tmpfs /tmp

# /var/run → /run compatibility symlink
[ -L /var/run ] || ln -sfn /run /var/run

# /var/lock → /run/lock
[ -L /var/lock ] || ln -sfn /run/lock /var/lock

# ---------------------------------------------------------------------------
# 4. CGROUP v2 HIERARCHY
#    A unified cgroup v2 hierarchy is required for systemd, memory pressure
#    signals to the kernel, and per-game CPU/memory pinning.
# ---------------------------------------------------------------------------
log_step "Stage 2 — cgroup v2 hierarchy"

CGROOT="/sys/fs/cgroup"

if ! mountpoint -q "$CGROOT" 2>/dev/null; then
    mount -t cgroup2 -o nsdelegate,memory_recursiveprot cgroup2 "$CGROOT" \
        || die "Cannot mount cgroup2 on $CGROOT"
    log_info "Mounted cgroup2 on $CGROOT"
fi

# Enable the controllers we need: cpu, cpuset, memory, io, pids
# Only write controllers that the kernel actually supports.
CGROUP_CONTROLLERS_FILE="${CGROOT}/cgroup.controllers"
if [ -r "$CGROUP_CONTROLLERS_FILE" ]; then
    available=$(cat "$CGROUP_CONTROLLERS_FILE")
    desired="cpu cpuset memory io pids"
    subtree_file="${CGROOT}/cgroup.subtree_control"
    enable_str=""
    for ctrl in $desired; do
        if echo "$available" | grep -qw "$ctrl"; then
            enable_str="${enable_str} +${ctrl}"
        else
            log_warn "cgroup controller '$ctrl' not available in kernel"
        fi
    done
    if [ -n "$enable_str" ]; then
        # Trim leading space
        echo "${enable_str# }" > "$subtree_file" \
            && log_info "Enabled cgroup controllers:${enable_str}" \
            || log_warn "Could not enable some cgroup controllers (continuing)"
    fi
fi

# Create top-level slices mirroring systemd's layout so that when systemd
# takes over it finds the hierarchy ready.
for slice in system.slice user.slice machine.slice game.slice; do
    mkdir -p "${CGROOT}/${slice}"
done

# game.slice — all game processes land here; CPU weight boosted later by
# ogos-game-session.service but we pre-create it so the path exists.
if [ -f "${CGROOT}/game.slice/cpu.weight" ]; then
    echo "200" > "${CGROOT}/game.slice/cpu.weight" 2>/dev/null || true
fi

log_info "cgroup hierarchy ready"

# ---------------------------------------------------------------------------
# 5. KERNEL PARAMETERS (sysctl)
#    Applied before any service starts so drivers pick up the new values.
# ---------------------------------------------------------------------------
log_step "Stage 3 — Kernel parameters (sysctl)"

apply_sysctl() {
    local key="$1" value="$2"
    local path="/proc/sys/${key//\.//}"
    if [ -w "$path" ]; then
        echo "$value" > "$path" && log_info "sysctl ${key}=${value}" \
            || log_warn "sysctl ${key}: write failed (skipping)"
    else
        log_warn "sysctl ${key}: not writable (kernel may not support it)"
    fi
}

# --- Memory ---
# Use madvise for transparent huge pages: better for large game heap allocations
# without the unpredictable latency of 'always' mode.
apply_sysctl kernel.shmmax                  "$(( 1024 * 1024 * 1024 ))"  # 1 GiB
apply_sysctl kernel.shmall                  "$(( 4 * 1024 * 1024 ))"      # pages
apply_sysctl vm.swappiness                  "10"
apply_sysctl vm.dirty_ratio                 "10"
apply_sysctl vm.dirty_background_ratio      "5"
apply_sysctl vm.vfs_cache_pressure          "50"
apply_sysctl vm.overcommit_memory           "1"
apply_sysctl vm.overcommit_ratio            "80"
apply_sysctl vm.compaction_proactiveness    "0"   # avoid latency spikes
apply_sysctl kernel.numa_balancing          "0"   # manual NUMA pinning is better

# Transparent Huge Pages
if [ -w /sys/kernel/mm/transparent_hugepage/enabled ]; then
    echo madvise > /sys/kernel/mm/transparent_hugepage/enabled
    log_info "THP: madvise"
fi
if [ -w /sys/kernel/mm/transparent_hugepage/defrag ]; then
    echo defer+madvise > /sys/kernel/mm/transparent_hugepage/defrag
    log_info "THP defrag: defer+madvise"
fi

# --- CPU / Scheduler ---
apply_sysctl kernel.sched_autogroup_enabled "1"
apply_sysctl kernel.sched_child_runs_first  "0"
apply_sysctl kernel.pid_max                 "4194304"
# Prefer keeping game threads on their current CPU (reduces cache misses)
apply_sysctl kernel.sched_migration_cost_ns "500000"
apply_sysctl kernel.sched_min_granularity_ns "2000000"
apply_sysctl kernel.sched_wakeup_granularity_ns "3000000"

# --- Real-time / scheduling ---
# Allow game processes (in the 'game' group) to use RT scheduling up to 95%
apply_sysctl kernel.sched_rt_runtime_us     "950000"
apply_sysctl kernel.sched_rt_period_us      "1000000"

# --- Network (gaming-tuned) ---
apply_sysctl net.core.rmem_max              "26214400"
apply_sysctl net.core.wmem_max              "26214400"
apply_sysctl net.core.rmem_default          "1048576"
apply_sysctl net.core.wmem_default          "1048576"
apply_sysctl net.core.netdev_max_backlog    "16384"
apply_sysctl net.core.somaxconn             "8192"
apply_sysctl net.ipv4.tcp_fastopen         "3"
apply_sysctl net.ipv4.tcp_mtu_probing      "1"
apply_sysctl net.ipv4.tcp_congestion_control "bbr" 2>/dev/null || \
    apply_sysctl net.ipv4.tcp_congestion_control "cubic"
apply_sysctl net.ipv4.tcp_notsent_lowat    "131072"
apply_sysctl net.ipv4.tcp_low_latency      "1" 2>/dev/null || true
apply_sysctl net.ipv4.udp_rmem_min         "65536"
apply_sysctl net.ipv4.udp_wmem_min         "65536"

# --- IRQ coalescing / latency ---
apply_sysctl kernel.timer_migration        "0"   # keep timer interrupts local

# --- Security (minimal, gaming OS) ---
apply_sysctl kernel.dmesg_restrict         "0"   # allow users to read dmesg
apply_sysctl kernel.kptr_restrict          "1"
apply_sysctl kernel.perf_event_paranoid    "1"   # needed for GPU perf counters
apply_sysctl fs.inotify.max_user_watches   "524288"
apply_sysctl fs.inotify.max_user_instances "512"
apply_sysctl fs.file-max                   "2097152"

# Load from optional per-machine overrides last (may not exist on first boot)
if [ -r "$SYSCTL_CONF" ]; then
    log_info "Loading machine-specific sysctl from $SYSCTL_CONF"
    while IFS='=' read -r key value; do
        # Skip comments and blanks
        [[ "$key" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${key// /}" ]] && continue
        apply_sysctl "${key// /}" "${value// /}"
    done < "$SYSCTL_CONF"
fi

# ---------------------------------------------------------------------------
# 6. KERNEL MODULES
#    Load in dependency order. Failures are non-fatal (hardware varies).
# ---------------------------------------------------------------------------
log_step "Stage 4 — Kernel modules"

load_module() {
    local mod="$1"; shift
    modprobe "$mod" "$@" 2>/dev/null \
        && log_info "Module loaded: $mod $*" \
        || log_warn "Module not loaded: $mod (may not be needed on this hardware)"
}

# Core
load_module loop           max_loop=16
load_module dm_mod
load_module overlay

# Input
load_module uinput
load_module joydev
load_module evdev

# USB HID (gamepads, keyboards, mice)
load_module hid_generic
load_module usbhid
load_module hid_xpadneo       # Xbox controllers (community driver, best-effort)
load_module xpad              # Xbox controllers (kernel built-in)
load_module hid_sony          # PlayStation DualShock / DualSense
load_module hid_nintendo      # Nintendo Pro Controller / Joy-Con
load_module hid_steam         # Steam Controller

# Bluetooth (for wireless gamepads)
load_module bluetooth
load_module btusb
load_module btbcm             # Broadcom BT (common in laptops)
load_module btintel           # Intel BT

# GPU — try Mesa-supported families in order of market share
# NVIDIA (nouveau — open-source; nvidia module loaded by proprietary installer)
load_module nouveau           2>/dev/null || true
# AMD
load_module amdgpu
load_module radeon            2>/dev/null || true   # older hardware
# Intel
load_module i915
load_module xe                2>/dev/null || true   # Arc / Meteor Lake

# DRM infrastructure
load_module drm
load_module drm_kms_helper

# Sound (ALSA core — PipeWire sits on top)
load_module snd_hda_intel     2>/dev/null || true
load_module snd_hda_codec_realtek 2>/dev/null || true
load_module snd_usb_audio     2>/dev/null || true

# Network
load_module tcp_bbr           2>/dev/null || true

log_info "Module loading phase complete"

# ---------------------------------------------------------------------------
# 7. HOSTNAME
# ---------------------------------------------------------------------------
log_step "Stage 5 — Hostname"

if [ -r "$HOSTNAME_FILE" ]; then
    HOSTNAME=$(tr -d '[:space:]' < "$HOSTNAME_FILE")
else
    HOSTNAME="opengame"
fi
hostname "$HOSTNAME"
echo "$HOSTNAME" > /proc/sys/kernel/hostname
log_info "Hostname: $HOSTNAME"

# ---------------------------------------------------------------------------
# 8. UDEV — Device Manager
#    Start eudev / systemd-udevd to populate /dev with real device nodes
#    and apply our rules from /etc/udev/rules.d/.
# ---------------------------------------------------------------------------
log_step "Stage 6 — udev"

UDEVD_BIN=""
for candidate in /usr/lib/systemd/systemd-udevd \
                 /usr/lib/udev/udevd \
                 /sbin/udevd \
                 /usr/sbin/udevd; do
    if [ -x "$candidate" ]; then
        UDEVD_BIN="$candidate"
        break
    fi
done

if [ -z "$UDEVD_BIN" ]; then
    die "No udevd binary found — cannot manage devices"
fi

# Start udevd as a daemon
"$UDEVD_BIN" --daemon --resolve-names=never
log_info "udevd started: $UDEVD_BIN"

# Trigger coldplug: replay kernel uevents for all already-existing devices.
# We do this in parallel then wait, to shorten the critical path.
udevadm trigger --type=subsystems --action=add &
udevadm trigger --type=devices    --action=add &
wait

# Wait for the udev queue to drain (10 s timeout — fail loudly if exceeded)
udevadm settle --timeout=10 \
    && log_info "udev coldplug complete" \
    || log_warn "udev settle timed out — some devices may not be ready"

# ---------------------------------------------------------------------------
# 9. GPU DEVICE PERMISSIONS
#    By the time udev has settled the DRM devices should be present.
#    We enforce permissions here as a belt-and-suspenders measure alongside
#    the udev rules in services/input/gamepad.conf.
# ---------------------------------------------------------------------------
log_step "Stage 7 — GPU device permissions"

set_gpu_perms() {
    local dev="$1"
    if [ -e "$dev" ]; then
        # group 'video' (GID 44 by default on most distros) owns GPU nodes
        chown root:video "$dev" 2>/dev/null || true
        chmod 0660       "$dev" 2>/dev/null || true
        log_info "GPU perm: $dev → root:video 660"
    fi
}

# DRM render nodes (used by Vulkan, Mesa, direct rendering)
for node in /dev/dri/renderD*; do
    set_gpu_perms "$node"
done

# DRM card nodes (used by compositor / modesetting)
for node in /dev/dri/card*; do
    set_gpu_perms "$node"
done

# NVIDIA-specific character devices (present only with proprietary driver)
for node in /dev/nvidia* /dev/nvidiactl /dev/nvidia-uvm /dev/nvidia-modeset; do
    if [ -e "$node" ]; then
        chown root:video "$node" 2>/dev/null || true
        chmod 0660       "$node" 2>/dev/null || true
        log_info "NVIDIA perm: $node → root:video 660"
    fi
done

# ---------------------------------------------------------------------------
# 10. INPUT DEVICE PERMISSIONS
#     Group 'input' (GID 104 typically) gets read access to event nodes so
#     that the game session user can read gamepad/mouse/keyboard events
#     without running as root.
# ---------------------------------------------------------------------------
log_step "Stage 8 — Input device permissions"

set_input_perms() {
    local dev="$1"
    if [ -e "$dev" ]; then
        chown root:input "$dev" 2>/dev/null || true
        chmod 0660       "$dev" 2>/dev/null || true
    fi
}

for node in /dev/input/event*; do set_input_perms "$node"; done
for node in /dev/input/js*;    do set_input_perms "$node"; done
for node in /dev/input/mouse*; do set_input_perms "$node"; done

# uinput — needed for virtual gamepad / remapping tools (e.g. AntiMicroX)
if [ -e /dev/uinput ]; then
    chown root:input /dev/uinput 2>/dev/null || true
    chmod 0660       /dev/uinput 2>/dev/null || true
    log_info "uinput permissions set"
fi

log_info "Input device permissions set"

# ---------------------------------------------------------------------------
# 11. RUNTIME DIRECTORIES & TMPFS MOUNTS
#     Create the layout expected by the game session and system services
#     before any of them start.
# ---------------------------------------------------------------------------
log_step "Stage 9 — Runtime directories"

# Standard dirs
mkdir -p \
    /run/ogos \
    /run/udev \
    /run/dbus \
    /run/user \
    /run/pipewire \
    /run/wireplumber \
    /run/NetworkManager \
    /var/log/ogos \
    /var/lib/ogos \
    /var/cache/ogos/shaders

chmod 0755 /run/ogos /run/user

# Per-user runtime dir for the default gaming user (UID 1000)
# systemd-logind normally does this; we do it early as a fallback.
GAME_UID=1000
GAME_GID=1000
mkdir -p "/run/user/${GAME_UID}"
chown "${GAME_UID}:${GAME_GID}" "/run/user/${GAME_UID}"
chmod 0700 "/run/user/${GAME_UID}"

# tmpfs for shader precompilation cache — lives in RAM, persisted to disk
# by the cache-sync service after session end.
if ! mountpoint -q /var/cache/ogos/shaders; then
    mount -t tmpfs -o "mode=0755,uid=${GAME_UID},gid=${GAME_GID},size=512m" \
        tmpfs /var/cache/ogos/shaders \
        && log_info "Shader cache tmpfs mounted (512 MiB)" \
        || log_warn "Could not mount shader cache tmpfs — using disk"
fi

# ---------------------------------------------------------------------------
# 12. CPU GOVERNOR & IRQ AFFINITY
#     Set performance governor on all CPUs. IRQ affinity is tuned to keep
#     game-critical interrupts (GPU, NVMe) away from CPU0 which handles
#     timer and housekeeping IRQs.
# ---------------------------------------------------------------------------
log_step "Stage 10 — CPU governor & IRQ affinity"

# CPU frequency governor
for cpu_gov in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
    if [ -w "$cpu_gov" ]; then
        echo "performance" > "$cpu_gov" 2>/dev/null || true
    fi
done
log_info "CPU governor: performance"

# Energy performance preference (for hybrid CPUs / EPB)
for epp in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do
    if [ -w "$epp" ]; then
        echo "performance" > "$epp" 2>/dev/null || true
    fi
done

# Disable CPU idle states deeper than C1 on CPU0 to reduce wakeup latency
# for the timer interrupt. Other CPUs can deep-sleep between game frames.
if [ -w /sys/devices/system/cpu/cpu0/cpuidle/state2/disable ]; then
    echo "1" > /sys/devices/system/cpu/cpu0/cpuidle/state2/disable 2>/dev/null || true
    log_info "CPU0 C2+ idle disabled (low-latency timer)"
fi

# IRQ affinity: move IRQ 0 (timer), 8 (RTC) to CPU0; everything else spreads.
# We only nudge — the kernel may override this.
if [ -w /proc/irq/0/smp_affinity ]; then
    echo "1" > /proc/irq/0/smp_affinity 2>/dev/null || true
fi

# GPU IRQ — find it via /proc/interrupts and pin it to CPU1+ if possible.
GPU_IRQ=$(grep -iE "amdgpu|i915|nouveau|nvidia" /proc/interrupts 2>/dev/null \
            | head -1 | awk -F: '{print $1}' | tr -d ' ')
if [ -n "$GPU_IRQ" ] && [ -w "/proc/irq/${GPU_IRQ}/smp_affinity_list" ]; then
    echo "1-7" > "/proc/irq/${GPU_IRQ}/smp_affinity_list" 2>/dev/null || true
    log_info "GPU IRQ ${GPU_IRQ} affinity: CPUs 1-7"
fi

# ---------------------------------------------------------------------------
# 13. WRITE LOG TO FILE
#     Now that /var is (hopefully) on the mounted rootfs, redirect logging.
# ---------------------------------------------------------------------------
mkdir -p "$(dirname "$LOG_FILE")"
exec > >(tee -a "$LOG_FILE") 2>&1

log_info "Log redirected to $LOG_FILE"

# ---------------------------------------------------------------------------
# 14. DBUS SYSTEM BUS (early stub)
#     Some drivers and udev helpers expect dbus to be reachable. Start a
#     minimal system bus that systemd will adopt later.
# ---------------------------------------------------------------------------
log_step "Stage 11 — D-Bus system bus"

if command -v dbus-daemon &>/dev/null; then
    dbus-daemon --system --fork \
        && log_info "D-Bus system bus started" \
        || log_warn "D-Bus failed to start — some features may be unavailable"
else
    log_warn "dbus-daemon not found — skipping early D-Bus start"
fi

# ---------------------------------------------------------------------------
# 15. HAND OFF TO SYSTEMD
#     All the heavy lifting (service ordering, socket activation, getty,
#     login session) is done by systemd once the environment is sane.
#     We exec() into it so systemd *becomes* PID 1.
# ---------------------------------------------------------------------------
log_step "Stage 12 — Handing off to systemd (${REAL_INIT})"

if [ ! -x "$REAL_INIT" ]; then
    die "systemd not found at ${REAL_INIT} — cannot continue"
fi

# Sync and flush before exec
sync

# Export a marker so systemd units can detect we ran
export OGOS_INIT_DONE=1
export OGOS_INIT_VERSION="$OGOS_VERSION"

log_info "Exec'ing into systemd — goodbye from ogos-init"

exec "$REAL_INIT" --system
# If exec fails we land here
die "exec into systemd failed"
