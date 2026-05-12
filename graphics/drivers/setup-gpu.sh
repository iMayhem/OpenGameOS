#!/usr/bin/env bash
# setup-gpu.sh — OpenGame OS GPU Detection and Configuration
# ===========================================================
# Detects the installed GPU(s), loads the correct kernel modules,
# configures Vulkan ICD environment variables, sets the GPU power
# profile to "performance", and exports all necessary environment
# variables for the gaming session.
#
# Usage:
#   source /etc/opengame-os/setup-gpu.sh    (preferred: modifies current shell)
#   . /etc/opengame-os/setup-gpu.sh         (POSIX equivalent)
#
# Or called directly (env vars are exported, then the compositor is
# launched as a child process):
#   /usr/lib/opengame-os/setup-gpu.sh ogos-compositor -- game_command
#
# This script is also sourced by the systemd session environment generator
# at /usr/lib/systemd/user-environment-generators/60-opengame-gpu.sh
#
# Exit codes:
#   0  — success
#   1  — no supported GPU found
#   2  — required tool missing
#   3  — kernel module load failure
#
# SPDX-License-Identifier: MIT
# Copyright (c) 2024 OpenGame OS Project

set -euo pipefail

# ============================================================
# Logging helpers
# ============================================================

readonly LOG_TAG="[ogos-gpu]"

log_info()  { echo "${LOG_TAG} INFO  $*" >&2; }
log_warn()  { echo "${LOG_TAG} WARN  $*" >&2; }
log_err()   { echo "${LOG_TAG} ERROR $*" >&2; }
log_debug() {
    if [[ "${OGOS_GPU_DEBUG:-0}" == "1" ]]; then
        echo "${LOG_TAG} DEBUG $*" >&2
    fi
}

# ============================================================
# PCI vendor IDs
# ============================================================

readonly PCI_VENDOR_AMD=0x1002
readonly PCI_VENDOR_NVIDIA=0x10de
readonly PCI_VENDOR_INTEL=0x8086

# ============================================================
# Paths
# ============================================================

readonly VULKAN_ICD_DIR="/usr/share/vulkan/icd.d"
readonly VULKAN_ICD_OVERRIDE_DIR="/etc/vulkan/icd.d"
readonly DRM_SYSFS="/sys/class/drm"
readonly GPU_SYSFS="/sys/class/drm/card0"

# Standard ICD manifest file names
readonly ICD_AMD_RADV_64="/usr/share/vulkan/icd.d/radeon_icd.x86_64.json"
readonly ICD_AMD_RADV_32="/usr/share/vulkan/icd.d/radeon_icd.i686.json"
readonly ICD_AMD_AMDVLK_64="/usr/share/vulkan/icd.d/amd_icd64.json"
readonly ICD_NVIDIA_64="/usr/share/vulkan/icd.d/nvidia_icd.json"
readonly ICD_NVIDIA_32="/usr/share/vulkan/icd.d/nvidia_icd32.json"
readonly ICD_INTEL_64="/usr/share/vulkan/icd.d/intel_icd.x86_64.json"
readonly ICD_INTEL_32="/usr/share/vulkan/icd.d/intel_icd.i686.json"

# ============================================================
# State variables (populated by detect_gpus)
# ============================================================

PRIMARY_GPU_VENDOR=""       # "amd", "nvidia", "intel"
PRIMARY_GPU_DEVICE_ID=""    # PCI device ID (e.g., 0x73bf)
PRIMARY_GPU_DRM_CARD=""     # e.g., "card1" for the dGPU
PRIMARY_GPU_RENDER_NODE=""  # e.g., "/dev/dri/renderD128"
SECONDARY_GPU_VENDOR=""     # iGPU when dGPU is primary
HAS_HYBRID_GPU=false
TOTAL_VRAM_MB=0

# ============================================================
# Utility: read a hexadecimal sysfs attribute
# ============================================================

# read_sysfs_hex <path> — reads a hex value, strips "0x" prefix
read_sysfs_hex() {
    local path="$1"
    if [[ -r "$path" ]]; then
        local val
        val=$(cat "$path" | tr -d '[:space:]')
        # Normalize to lowercase 0x-prefixed
        echo "${val,,}"
    else
        echo ""
    fi
}

# ============================================================
# GPU detection via DRM sysfs
# ============================================================

detect_gpus() {
    log_info "scanning DRM devices..."

    local dgpu_card=""
    local igpu_card=""
    local dgpu_vendor=""
    local igpu_vendor=""

    # Enumerate all DRM cards
    for card_path in "${DRM_SYSFS}"/card[0-9]*; do
        [[ -d "$card_path" ]] || continue
        local card
        card=$(basename "$card_path")

        # Skip virtual connectors
        [[ -d "${card_path}/device" ]] || continue

        local vendor_file="${card_path}/device/vendor"
        local device_file="${card_path}/device/device"

        [[ -r "$vendor_file" ]] || continue

        local vendor
        vendor=$(read_sysfs_hex "$vendor_file")
        local device
        device=$(read_sysfs_hex "$device_file")

        log_debug "  ${card}: vendor=${vendor} device=${device}"

        # Map vendor ID to human name
        local vendor_name=""
        case "$vendor" in
            "0x1002") vendor_name="amd"    ;;
            "0x10de") vendor_name="nvidia" ;;
            "0x8086") vendor_name="intel"  ;;
            *)
                log_warn "  ${card}: unknown vendor ${vendor}, skipping"
                continue
                ;;
        esac

        # Detect iGPU vs dGPU by checking /sys/class/drm/cardN/device/boot_vga
        # boot_vga=1 means this is the primary (BIOS) display adapter.
        local boot_vga=0
        local boot_vga_file="${card_path}/device/boot_vga"
        if [[ -r "$boot_vga_file" ]]; then
            boot_vga=$(cat "$boot_vga_file")
        fi

        # Also check if this is an integrated GPU by looking for the
        # "integrated_graphics" attribute or by vendor/device pattern.
        # For Intel, all GPUs are technically iGPUs in most systems.
        # For AMD with hybrid, the Radeon is the dGPU.
        # For NVIDIA Optimus, the NVIDIA is the dGPU.

        if [[ "$vendor_name" == "intel" ]]; then
            # Intel is always iGPU unless it's an Arc dGPU
            # Arc GPUs have device IDs starting at 0x56a0 (Alchemist)
            case "$device" in
                0x56*|0x57*)
                    # Intel Arc — treat as dGPU
                    if [[ -z "$dgpu_card" ]]; then
                        dgpu_card="$card"
                        dgpu_vendor="intel_arc"
                        log_info "  ${card}: Intel Arc dGPU (${device})"
                    fi
                    ;;
                *)
                    # Integrated Intel
                    if [[ -z "$igpu_card" ]]; then
                        igpu_card="$card"
                        igpu_vendor="intel"
                        log_info "  ${card}: Intel iGPU (${device})"
                    fi
                    ;;
            esac
        elif [[ "$vendor_name" == "amd" && "$boot_vga" == "1" ]]; then
            # AMD boot VGA — could be APU iGPU or the primary dGPU
            if [[ -z "$igpu_card" ]]; then
                igpu_card="$card"
                igpu_vendor="amd"
                log_info "  ${card}: AMD iGPU/primary (${device})"
            fi
        elif [[ "$vendor_name" == "amd" ]]; then
            if [[ -z "$dgpu_card" ]]; then
                dgpu_card="$card"
                dgpu_vendor="amd"
                log_info "  ${card}: AMD dGPU (${device})"
            fi
        elif [[ "$vendor_name" == "nvidia" ]]; then
            if [[ -z "$dgpu_card" ]]; then
                dgpu_card="$card"
                dgpu_vendor="nvidia"
                log_info "  ${card}: NVIDIA GPU (${device})"
            fi
        fi
    done

    # Determine primary GPU (prefer dGPU over iGPU for gaming)
    if [[ -n "$dgpu_card" ]]; then
        PRIMARY_GPU_VENDOR="$dgpu_vendor"
        PRIMARY_GPU_DRM_CARD="$dgpu_card"
        local dev_file="${DRM_SYSFS}/${dgpu_card}/device/device"
        PRIMARY_GPU_DEVICE_ID=$(read_sysfs_hex "$dev_file")

        if [[ -n "$igpu_card" ]]; then
            SECONDARY_GPU_VENDOR="$igpu_vendor"
            HAS_HYBRID_GPU=true
            log_info "hybrid GPU system: dGPU=${dgpu_vendor}(${dgpu_card}) iGPU=${igpu_vendor}(${igpu_card})"
        fi
    elif [[ -n "$igpu_card" ]]; then
        PRIMARY_GPU_VENDOR="$igpu_vendor"
        PRIMARY_GPU_DRM_CARD="$igpu_card"
        local dev_file="${DRM_SYSFS}/${igpu_card}/device/device"
        PRIMARY_GPU_DEVICE_ID=$(read_sysfs_hex "$dev_file")
        log_info "single GPU system: ${igpu_vendor}(${igpu_card})"
    else
        log_err "no supported GPU found in ${DRM_SYSFS}"
        return 1
    fi

    # Determine render node for the primary GPU
    # /dev/dri/renderD128 corresponds to card0, renderD129 to card1, etc.
    local card_num
    card_num=$(echo "$PRIMARY_GPU_DRM_CARD" | tr -d 'card')
    PRIMARY_GPU_RENDER_NODE="/dev/dri/renderD$((128 + card_num))"
    if [[ ! -c "$PRIMARY_GPU_RENDER_NODE" ]]; then
        # Fallback: scan for the render node belonging to this card
        for rnode in /dev/dri/renderD*; do
            [[ -c "$rnode" ]] || continue
            PRIMARY_GPU_RENDER_NODE="$rnode"
            break
        done
    fi

    # Get VRAM size from sysfs if available (amdgpu, nvidia, i915)
    local vram_file="${DRM_SYSFS}/${PRIMARY_GPU_DRM_CARD}/device/mem_info_vram_total"
    if [[ -r "$vram_file" ]]; then
        local vram_bytes
        vram_bytes=$(cat "$vram_file")
        TOTAL_VRAM_MB=$(( vram_bytes / 1024 / 1024 ))
        log_info "primary GPU VRAM: ${TOTAL_VRAM_MB} MiB"
    fi

    log_info "primary GPU: vendor=${PRIMARY_GPU_VENDOR} card=${PRIMARY_GPU_DRM_CARD} render=${PRIMARY_GPU_RENDER_NODE}"
    return 0
}

# ============================================================
# Kernel module loading
# ============================================================

load_kernel_modules() {
    local vendor="$1"

    log_info "loading kernel modules for: ${vendor}"

    case "$vendor" in
        amd|amd_arc)
            # amdgpu: modern AMD GCN+ and RDNA GPU driver
            # Replaces radeon (legacy GCN 1/2) for anything GCN3+
            if ! lsmod | grep -q "^amdgpu"; then
                log_info "loading amdgpu..."
                modprobe amdgpu \
                    amdgpu_dc=1 \
                    amdgpu_vm_size=256 \
                    amdgpu_mes=1 \
                    || { log_err "failed to load amdgpu"; return 3; }
            fi
            # Enable DRM atomic modesetting (required for VRR, HDR, direct scanout)
            if [[ -f /sys/module/amdgpu/parameters/dc ]]; then
                echo 1 > /sys/module/amdgpu/parameters/dc 2>/dev/null || true
            fi
            log_info "amdgpu loaded"
            ;;

        nvidia)
            # NVIDIA open kernel modules (>= 525.xx, Turing+ GPUs)
            # Falls back to proprietary if open modules not installed
            if ! lsmod | grep -q "^nvidia "; then
                if modinfo nvidia-open &>/dev/null; then
                    log_info "loading nvidia-open..."
                    modprobe nvidia-open NVreg_OpenRmEnableUnsupportedGpus=1 \
                        || modprobe nvidia NVreg_ModesettingDriver=1 \
                        || { log_err "failed to load NVIDIA kernel module"; return 3; }
                else
                    log_info "loading nvidia (proprietary)..."
                    modprobe nvidia NVreg_ModesettingDriver=1 \
                        NVreg_EnableGpuFirmware=1 \
                        || { log_err "failed to load nvidia module"; return 3; }
                fi
            fi
            # nvidia-modeset: required for Wayland/DRM modesetting
            if ! lsmod | grep -q "^nvidia_modeset"; then
                modprobe nvidia-modeset || { log_err "failed to load nvidia-modeset"; return 3; }
            fi
            # nvidia-drm: required for GBM / DRM/KMS Wayland
            if ! lsmod | grep -q "^nvidia_drm"; then
                modprobe nvidia-drm modeset=1 fbdev=1 \
                    || { log_err "failed to load nvidia-drm"; return 3; }
            fi
            # nvidia-uvm: CUDA/compute support (needed for DLSS)
            if ! lsmod | grep -q "^nvidia_uvm"; then
                modprobe nvidia-uvm || log_warn "nvidia-uvm not available (DLSS may not work)"
            fi
            log_info "NVIDIA modules loaded"
            ;;

        intel|intel_arc)
            # i915: Intel GPU driver (Gen8 through Meteor Lake)
            # xe: new Intel GPU driver for Lunar Lake+ and future
            if ! lsmod | grep -q "^i915\b" && ! lsmod | grep -q "^xe\b"; then
                if modinfo xe &>/dev/null && [[ "$PRIMARY_GPU_DEVICE_ID" == 0x7d* ]]; then
                    # Lunar Lake / future — use xe driver
                    log_info "loading xe (Intel Xe driver)..."
                    modprobe xe || { log_err "failed to load xe"; return 3; }
                else
                    log_info "loading i915..."
                    modprobe i915 \
                        enable_guc=3 \
                        enable_fbc=1 \
                        enable_dc=2 \
                        || { log_err "failed to load i915"; return 3; }
                fi
            fi
            log_info "Intel GPU module loaded"
            ;;

        *)
            log_warn "unknown GPU vendor '${vendor}'; skipping module load"
            ;;
    esac
}

# ============================================================
# Set GPU power profile to "performance"
# ============================================================

set_gpu_performance_mode() {
    local vendor="$1"
    local card="$2"

    log_info "setting GPU power profile: performance (vendor=${vendor}, card=${card})"

    case "$vendor" in
        amd|amd_arc)
            # AMD has two power management interfaces:
            # 1. power_dpm_force_performance_level (legacy, still works)
            # 2. amdgpu-clocks (newer, via pp_power_profile_mode)

            local perf_level="${DRM_SYSFS}/${card}/device/power_dpm_force_performance_level"
            local pp_power_profile="${DRM_SYSFS}/${card}/device/pp_power_profile_mode"

            if [[ -w "$perf_level" ]]; then
                echo "high" > "$perf_level" 2>/dev/null && \
                    log_info "  set power_dpm_force_performance_level=high" || \
                    log_warn "  failed to set power_dpm_force_performance_level"
            fi

            # Try to set the "3D Full Screen" profile (profile ID 5 on most AMD GPUs)
            # Profile IDs (may vary by GPU):
            #   0 = BOOTUP_DEFAULT
            #   1 = 3D_FULL_SCREEN
            #   2 = POWER_SAVING
            #   3 = VIDEO
            #   4 = VR
            #   5 = COMPUTE
            #   6 = CUSTOM
            if [[ -w "$pp_power_profile" ]]; then
                # Profile 1 = 3D_FULL_SCREEN on most AMD GPUs
                echo "1" > "$pp_power_profile" 2>/dev/null && \
                    log_info "  set pp_power_profile_mode=1 (3D_FULL_SCREEN)" || \
                    log_warn "  failed to set pp_power_profile_mode"
            fi

            # Enable AMDGPU's "performance" clock policy via sysfs
            local dpm_state="${DRM_SYSFS}/${card}/device/power_dpm_state"
            if [[ -w "$dpm_state" ]]; then
                echo "performance" > "$dpm_state" 2>/dev/null || true
            fi

            # Disable runtime PM for the GPU (prevents power gating during gaming)
            local runtime_pm="${DRM_SYSFS}/${card}/device/power/control"
            if [[ -w "$runtime_pm" ]]; then
                echo "on" > "$runtime_pm" 2>/dev/null && \
                    log_info "  disabled GPU runtime PM (power/control=on)" || \
                    log_warn "  failed to set GPU runtime PM"
            fi

            # Set GPU frequency scaling: lock to max stable frequency
            # This uses the sysfs OD (OverDrive) interface on RDNA2+ if available.
            local pp_od="${DRM_SYSFS}/${card}/device/pp_od_clk_voltage"
            if [[ -r "$pp_od" ]]; then
                log_debug "  OD interface available: ${pp_od}"
                # We don't overclock here; just ensure high sustained clocks.
                # commit: echo "c" > pp_od_clk_voltage  (commit any pending OD changes)
                echo "c" > "$pp_od" 2>/dev/null || true
            fi
            ;;

        nvidia)
            # NVIDIA power management via nvidia-smi
            if command -v nvidia-smi &>/dev/null; then
                # Set persistence mode: keep GPU initialized between game sessions.
                # Avoids the 200ms+ initialization delay on first GPU access.
                nvidia-smi --persistence-mode=1 2>/dev/null && \
                    log_info "  NVIDIA persistence mode enabled" || \
                    log_warn "  failed to enable NVIDIA persistence mode"

                # Set power limit to TDP maximum (undoes any power saving reduction).
                # Query the max TDP first.
                local max_tdp
                max_tdp=$(nvidia-smi --query-gpu=power.max_limit \
                          --format=csv,noheader,nounits 2>/dev/null | head -1 | tr -d ' ')
                if [[ -n "$max_tdp" && "$max_tdp" != "[N/A]" ]]; then
                    nvidia-smi --power-limit="${max_tdp}" 2>/dev/null && \
                        log_info "  NVIDIA power limit: ${max_tdp}W (max TDP)" || \
                        log_warn "  failed to set NVIDIA power limit"
                fi

                # Set GPU performance level: prefer maximum clocks.
                # nvidia-smi: 0=auto, 2=max (on consumer GPUs, may be unsupported)
                nvidia-smi --auto-boost-default=0 2>/dev/null || true
            else
                log_warn "nvidia-smi not found; cannot set NVIDIA performance mode"
                log_warn "install nvidia-utils to enable GPU power management"
            fi

            # NVIDIA runtime PM: set to "0" (always active, no auto-suspend)
            local nvidia_rt_pm="/sys/bus/pci/devices"
            for pci_dev in /sys/bus/pci/devices/*/driver/module/drivers/pci:nvidia; do
                [[ -e "$pci_dev" ]] || continue
                local dev_path
                dev_path=$(dirname "$(dirname "$(dirname "$pci_dev")")")
                local pm_ctrl="${dev_path}/power/control"
                if [[ -w "$pm_ctrl" ]]; then
                    echo "on" > "$pm_ctrl" 2>/dev/null || true
                fi
            done
            ;;

        intel|intel_arc)
            # Intel GPU power management via i915 sysfs
            local intel_card_path="${DRM_SYSFS}/${card}/device"

            # Enable RC6 power states for efficiency between frames
            # (RC6 reduces power when GPU is idle; re-enables quickly)
            # RC6 is good for gaming — it saves power in loading screens.
            # Note: rc6_enable is read-only on most kernels; set via module param.

            # Set GT power cap to maximum
            local gt_max_freq="${intel_card_path}/drm/${card}/gt_max_freq_mhz"
            local gt_rp0_freq="${intel_card_path}/drm/${card}/gt_RP0_freq_mhz"
            if [[ -r "$gt_rp0_freq" && -w "$gt_max_freq" ]]; then
                local rp0_mhz
                rp0_mhz=$(cat "$gt_rp0_freq")
                echo "$rp0_mhz" > "$gt_max_freq" 2>/dev/null && \
                    log_info "  Intel GT max freq: ${rp0_mhz} MHz" || \
                    log_warn "  failed to set Intel GT max freq"
            fi

            # Disable GPU runtime suspend during gaming
            local runtime_pm="${intel_card_path}/power/control"
            if [[ -w "$runtime_pm" ]]; then
                echo "on" > "$runtime_pm" 2>/dev/null || true
            fi
            ;;
    esac

    log_info "GPU performance mode configured"
}

# ============================================================
# Set CPU power profile for gaming
# ============================================================

set_cpu_performance_mode() {
    log_info "setting CPU power profile: performance"

    # Method 1: cpupower (kernel cpufreq governors)
    if command -v cpupower &>/dev/null; then
        cpupower frequency-set --governor performance 2>/dev/null && \
            log_info "  cpupower: governor=performance" || \
            log_warn "  cpupower governor set failed"
    fi

    # Method 2: Direct cpufreq sysfs (works without cpupower)
    for gov_file in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [[ -w "$gov_file" ]] && echo "performance" > "$gov_file" 2>/dev/null || true
    done
    log_info "  cpufreq governors set to performance"

    # Method 3: AMD P-State (preferred on Zen 3/4 with amd_pstate_epp driver)
    local epp_file="/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference"
    if [[ -w "$epp_file" ]]; then
        for epp in /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference; do
            [[ -w "$epp" ]] && echo "performance" > "$epp" 2>/dev/null || true
        done
        log_info "  amd_pstate_epp: energy_performance_preference=performance"
    fi

    # Method 4: Intel Hardware P-State (HWP) via HWP_REQ
    # For Intel Tiger Lake+ with intel_pstate driver
    local hwp_pref="/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference"
    # (same path as AMD EPP above, already handled)

    # Disable CPU frequency boost throttling (turbo boost stays on)
    local boost_file="/sys/devices/system/cpu/cpufreq/boost"
    if [[ -w "$boost_file" ]]; then
        echo 1 > "$boost_file" 2>/dev/null && \
            log_info "  CPU boost (Turbo): enabled" || true
    fi

    # AMD: disable CPB (Core Performance Boost) throttle
    local cpb_file="/sys/devices/system/cpu/cpu0/cpufreq/boost"
    if [[ -w "$cpb_file" ]]; then
        echo 1 > "$cpb_file" 2>/dev/null || true
    fi
}

# ============================================================
# Configure Vulkan ICD environment variables
# ============================================================

configure_vulkan_icd() {
    local vendor="$1"

    log_info "configuring Vulkan ICD for: ${vendor}"

    local icd_64=""
    local icd_32=""

    case "$vendor" in
        amd|amd_arc)
            # Prefer RADV (Mesa open-source) over AMDVLK for gaming.
            # RADV has better DXVK performance and more up-to-date features.
            if [[ -f "$ICD_AMD_RADV_64" ]]; then
                icd_64="$ICD_AMD_RADV_64"
                icd_32="$ICD_AMD_RADV_32"
                log_info "  using RADV (Mesa Vulkan for AMD)"
            elif [[ -f "$ICD_AMD_AMDVLK_64" ]]; then
                icd_64="$ICD_AMD_AMDVLK_64"
                log_info "  RADV not found; falling back to AMDVLK"
            else
                log_err "  no AMD Vulkan ICD found! Install mesa-vulkan-drivers."
                return 1
            fi
            # RADV performance tuning
            export RADV_PERFTEST="nggc,rt,sam,ngg_streamout"
            export AMD_VULKAN_ICD="RADV"
            ;;

        nvidia)
            if [[ -f "$ICD_NVIDIA_64" ]]; then
                icd_64="$ICD_NVIDIA_64"
                icd_32="$ICD_NVIDIA_32"
                log_info "  using NVIDIA proprietary Vulkan ICD"
            else
                log_err "  NVIDIA Vulkan ICD not found! Install the NVIDIA driver."
                return 1
            fi
            # NVIDIA Wayland/GBM environment
            export GBM_BACKEND="nvidia-drm"
            export __GLX_VENDOR_LIBRARY_NAME="nvidia"
            export __GL_GSYNC_ALLOWED="1"
            export __GL_VRR_ALLOWED="1"
            export NVD_BACKEND="direct"
            export LIBVA_DRIVER_NAME="nvidia"
            ;;

        intel|intel_arc)
            if [[ -f "$ICD_INTEL_64" ]]; then
                icd_64="$ICD_INTEL_64"
                icd_32="$ICD_INTEL_32"
                log_info "  using ANV (Mesa Vulkan for Intel)"
            else
                log_err "  Intel Vulkan ICD not found! Install mesa-vulkan-drivers."
                return 1
            fi
            export LIBVA_DRIVER_NAME="iHD"
            ;;

        *)
            log_err "unknown GPU vendor '${vendor}' for Vulkan ICD config"
            return 1
            ;;
    esac

    # Build the VK_ICD_FILENAMES value.
    # For hybrid systems: dGPU ICD first, iGPU ICD second.
    # The Vulkan loader enumerates physical devices in list order.
    local icd_filenames=""
    if [[ -n "$icd_64" ]]; then
        icd_filenames="$icd_64"
    fi
    # Include 32-bit ICD for Proton/Wine 32-bit game support
    if [[ -n "$icd_32" && -f "$icd_32" ]]; then
        icd_filenames="${icd_filenames}:${icd_32}"
    fi

    if [[ -n "$icd_filenames" ]]; then
        export VK_ICD_FILENAMES="$icd_filenames"
        log_info "  VK_ICD_FILENAMES=${VK_ICD_FILENAMES}"
    fi

    # Create /etc/vulkan/icd.d/ symlink for system-wide override
    if [[ -d "$VULKAN_ICD_OVERRIDE_DIR" ]] && [[ -n "$icd_64" ]]; then
        local override_link="${VULKAN_ICD_OVERRIDE_DIR}/active_icd.json"
        ln -sf "$icd_64" "$override_link" 2>/dev/null && \
            log_debug "  created ICD symlink: ${override_link} -> ${icd_64}" || \
            log_debug "  could not create ICD symlink (non-root?)"
    fi
}

# ============================================================
# Configure Mesa / OpenGL environment
# ============================================================

configure_mesa_env() {
    local vendor="$1"

    log_info "configuring Mesa/OpenGL environment"

    # Threaded OpenGL dispatch — reduces CPU overhead for GL games
    export mesa_glthread="true"
    export MESA_GL_VERSION_OVERRIDE=""

    # Shader cache configuration
    local shader_cache_dir="/var/cache/opengame-os/mesa-shader-cache"
    if [[ -d "$shader_cache_dir" ]] || mkdir -p "$shader_cache_dir" 2>/dev/null; then
        export MESA_SHADER_CACHE_DIR="$shader_cache_dir"
    else
        # Fall back to user cache
        export MESA_SHADER_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/mesa_shader_cache"
    fi
    export MESA_SHADER_CACHE_MAX_SIZE="8G"
    log_info "  Mesa shader cache: ${MESA_SHADER_CACHE_DIR} (max ${MESA_SHADER_CACHE_MAX_SIZE})"

    # Force S3TC support advertisement
    export MESA_EXTENSION_OVERRIDE="+GL_EXT_texture_compression_s3tc"

    # Disable Mesa's built-in vsync (let the compositor / game manage it)
    export vblank_mode="0"

    case "$vendor" in
        amd|amd_arc)
            # radeonsi / RADV specific
            export RADV_DEBUG=""
            # ACO compiler (default since Mesa 20.2; ensure it's not overridden)
            export ACO_DEBUG=""
            ;;
        nvidia)
            # NVD (NVIDIA's Mesa driver for video decode) backend
            export NVD_BACKEND="direct"
            ;;
        intel|intel_arc)
            export INTEL_DEBUG=""
            ;;
    esac

    # Zink (OpenGL over Vulkan) — used when MESA_LOADER_DRIVER_OVERRIDE=zink
    # Pre-configure it but don't force it on
    export ZINK_DEBUG=""
}

# ============================================================
# Configure DXVK / VKD3D-Proton environment
# ============================================================

configure_dxvk_env() {
    local vendor="$1"

    log_info "configuring DXVK/VKD3D-Proton environment"

    # DXVK state cache (pipeline pre-compilation cache)
    local dxvk_cache_dir="/var/cache/opengame-os/dxvk"
    if mkdir -p "$dxvk_cache_dir" 2>/dev/null; then
        export DXVK_STATE_CACHE_PATH="$dxvk_cache_dir"
    else
        export DXVK_STATE_CACHE_PATH="${XDG_CACHE_HOME:-$HOME/.cache}/dxvk"
        mkdir -p "$DXVK_STATE_CACHE_PATH" || true
    fi
    log_info "  DXVK state cache: ${DXVK_STATE_CACHE_PATH}"

    # DXVK logging (none in production)
    export DXVK_LOG_LEVEL="none"
    export DXVK_LOG_PATH=""

    # DXVK HUD (disabled by default; enable via per-game config or MangoHud)
    export DXVK_HUD=""

    # VKD3D-Proton configuration (Direct3D 12 → Vulkan)
    local vkd3d_opts="dxr"
    case "$vendor" in
        amd|amd_arc)
            # SAM (Smart Access Memory) / BAR: use host-visible VRAM for uploads
            vkd3d_opts="${vkd3d_opts},upload_hvv_memory,dxr11,nodec"
            ;;
        nvidia)
            # NVIDIA: enable DXR, disable problematic async path
            vkd3d_opts="${vkd3d_opts},dxr11"
            export DXVK_ASYNC="0"  # Disable async on NVIDIA (causes artifacts)
            ;;
        intel|intel_arc)
            vkd3d_opts="${vkd3d_opts},dxr11"
            ;;
    esac
    export VKD3D_CONFIG="$vkd3d_opts"
    log_info "  VKD3D_CONFIG=${VKD3D_CONFIG}"

    # VKD3D shader cache
    local vkd3d_cache_dir="/var/cache/opengame-os/vkd3d"
    mkdir -p "$vkd3d_cache_dir" 2>/dev/null || true
    export VKD3D_SHADER_CACHE_PATH="$vkd3d_cache_dir"
}

# ============================================================
# Configure Wayland environment
# ============================================================

configure_wayland_env() {
    log_info "configuring Wayland environment"

    # Force Wayland backend for SDL2, Qt, GTK apps
    export SDL_VIDEODRIVER="wayland"
    export QT_QPA_PLATFORM="wayland;xcb"  # fallback to XCB if Wayland fails
    export GDK_BACKEND="wayland,x11"
    export CLUTTER_BACKEND="wayland"
    export ELM_DISPLAY="wl"

    # Electron apps (e.g., Steam overlay, Discord)
    export ELECTRON_OZONE_PLATFORM_HINT="wayland"

    # XWayland: enable if Xwayland is available (for X11 game fallback)
    if command -v Xwayland &>/dev/null; then
        export XWAYLAND_AVAILABLE="1"
        log_info "  Xwayland available for X11 game fallback"
    fi

    # XDG runtime directory
    if [[ -z "${XDG_RUNTIME_DIR:-}" ]]; then
        export XDG_RUNTIME_DIR="/run/user/$(id -u)"
        mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null || true
        chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true
        log_info "  XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR}"
    fi
}

# ============================================================
# Configure MangoHud (FPS overlay)
# ============================================================

configure_mangohud() {
    log_info "configuring MangoHud"

    if command -v mangohud &>/dev/null; then
        export MANGOHUD=1
        export MANGOHUD_CONFIG="fps,frametime,gpu_temp,gpu_load,vram,cpu_temp,cpu_load,engine_version"
        # Toggle key: Right Shift + F12
        export MANGOHUD_TOGGLE="Shift_R+F12"
        log_info "  MangoHud enabled (toggle: Shift_R+F12)"
    else
        log_warn "MangoHud not found; FPS overlay disabled"
        export MANGOHUD=0
    fi
}

# ============================================================
# Set real-time scheduling hints for the compositor
# ============================================================

configure_realtime_hints() {
    log_info "configuring real-time scheduling hints"

    # Request SCHED_RR for the compositor process if rlimits allow.
    # This ensures the compositor always gets CPU time before background tasks.
    if command -v chrt &>/dev/null; then
        # We can't set this for ourselves; this is a hint for the systemd unit.
        # The systemd service sets CPUSchedulingPolicy=rr and CPUSchedulingPriority=90
        log_info "  real-time scheduling managed by systemd unit"
    fi

    # Set the process's nice value to -10 (high priority, below real-time)
    # This affects all child processes (the compositor and game)
    if [[ "${OGOS_SET_NICE:-1}" == "1" ]]; then
        renice -n -5 $$ 2>/dev/null && \
            log_info "  renice -5 applied to setup process" || \
            log_debug "  renice failed (not root)"
    fi

    # Kernel: increase scheduling granularity for better latency
    # /proc/sys/kernel/sched_latency_ns defaults to 24000000 (24ms)
    # For gaming, 8ms gives better responsiveness
    if [[ -w /proc/sys/kernel/sched_latency_ns ]]; then
        echo 8000000 > /proc/sys/kernel/sched_latency_ns 2>/dev/null || true
    fi
    if [[ -w /proc/sys/kernel/sched_min_granularity_ns ]]; then
        echo 1000000 > /proc/sys/kernel/sched_min_granularity_ns 2>/dev/null || true
    fi
    if [[ -w /proc/sys/kernel/sched_wakeup_granularity_ns ]]; then
        echo 3000000 > /proc/sys/kernel/sched_wakeup_granularity_ns 2>/dev/null || true
    fi

    # Transparent hugepages: use "madvise" mode for games
    # Games that explicitly request huge pages (via madvise(MADV_HUGEPAGE)) benefit.
    # "always" wastes memory; "never" wastes TLB entries on large allocations.
    if [[ -w /sys/kernel/mm/transparent_hugepage/enabled ]]; then
        echo madvise > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
    fi
    if [[ -w /sys/kernel/mm/transparent_hugepage/defrag ]]; then
        echo madvise > /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null || true
    fi
}

# ============================================================
# Print a summary of configured environment
# ============================================================

print_env_summary() {
    log_info "============================================"
    log_info "OpenGame OS GPU Configuration Summary"
    log_info "============================================"
    log_info "Primary GPU:          ${PRIMARY_GPU_VENDOR} (${PRIMARY_GPU_DEVICE_ID})"
    log_info "DRM card:             ${PRIMARY_GPU_DRM_CARD}"
    log_info "Render node:          ${PRIMARY_GPU_RENDER_NODE}"
    log_info "VRAM:                 ${TOTAL_VRAM_MB} MiB"
    [[ "$HAS_HYBRID_GPU" == "true" ]] && \
        log_info "Secondary GPU:        ${SECONDARY_GPU_VENDOR} (hybrid)"
    log_info "VK_ICD_FILENAMES:     ${VK_ICD_FILENAMES:-<not set>}"
    log_info "RADV_PERFTEST:        ${RADV_PERFTEST:-<not set>}"
    log_info "VKD3D_CONFIG:         ${VKD3D_CONFIG:-<not set>}"
    log_info "Mesa shader cache:    ${MESA_SHADER_CACHE_DIR:-<not set>}"
    log_info "DXVK cache:           ${DXVK_STATE_CACHE_PATH:-<not set>}"
    log_info "SDL_VIDEODRIVER:      ${SDL_VIDEODRIVER:-<not set>}"
    log_info "MangoHud:             ${MANGOHUD:-0}"
    log_info "============================================"
}

# ============================================================
# Main
# ============================================================

main() {
    log_info "OpenGame OS GPU setup starting..."

    # Step 1: Detect GPUs
    detect_gpus || exit 1

    # Step 2: Load kernel modules
    load_kernel_modules "$PRIMARY_GPU_VENDOR" || exit 3

    # Step 3: Set GPU to performance mode
    set_gpu_performance_mode "$PRIMARY_GPU_VENDOR" "$PRIMARY_GPU_DRM_CARD"

    # Step 4: Set CPU to performance mode
    set_cpu_performance_mode

    # Step 5: Configure Vulkan ICD
    configure_vulkan_icd "$PRIMARY_GPU_VENDOR" || exit 1

    # Step 6: Configure Mesa/OpenGL environment
    configure_mesa_env "$PRIMARY_GPU_VENDOR"

    # Step 7: Configure DXVK/VKD3D-Proton
    configure_dxvk_env "$PRIMARY_GPU_VENDOR"

    # Step 8: Configure Wayland environment
    configure_wayland_env

    # Step 9: Configure MangoHud
    configure_mangohud

    # Step 10: Configure real-time scheduling hints
    configure_realtime_hints

    # Print summary
    print_env_summary

    log_info "GPU setup complete."

    # If arguments were given, exec them (compositor + game command)
    if [[ $# -gt 0 ]]; then
        log_info "exec: $*"
        exec "$@"
    fi
}

# Run main if the script is executed directly (not sourced)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
# If sourced, run main with no arguments (just sets up environment)
if [[ "${BASH_SOURCE[0]}" != "${0}" ]]; then
    main
fi
