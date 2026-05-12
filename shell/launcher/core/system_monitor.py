"""
OpenGame OS — System Monitor

Reads hardware stats from /proc and /sys in a background thread.
All callers read a pre-built snapshot dict — no blocking.

Stats collected:
  cpu_usage_pct       — overall CPU usage 0-100
  cpu_per_core_pct    — list of per-core usage
  cpu_temp_c          — CPU package temperature in °C
  cpu_freq_mhz        — current CPU frequency
  ram_total_mb        — total RAM
  ram_used_mb         — used RAM (total - free - buffers - cached)
  ram_available_mb    — available RAM
  swap_used_mb        — swap used
  gpu_usage_pct       — GPU utilisation 0-100 (AMD / Nvidia)
  gpu_temp_c          — GPU temperature in °C
  gpu_vram_used_mb    — VRAM used MB
  gpu_vram_total_mb   — VRAM total MB
  gpu_freq_mhz        — GPU shader clock MHz
  net_rx_kbps         — network receive KB/s (delta)
  net_tx_kbps         — network transmit KB/s (delta)
  net_iface           — interface name used
  disk_read_mbps      — disk read MB/s
  disk_write_mbps     — disk write MB/s
"""

from __future__ import annotations

import logging
import os
import threading
import time
from typing import Optional

log = logging.getLogger("launcher.system_monitor")

# ── Sysfs / proc paths ────────────────────────────────────────────────────────
PROC_STAT = "/proc/stat"
PROC_MEMINFO = "/proc/meminfo"
PROC_NET_DEV = "/proc/net/dev"
PROC_DISKSTATS = "/proc/diskstats"

# CPU temperature — try these hwmon paths in order
CPU_TEMP_CANDIDATES = [
    # k10temp (AMD), coretemp (Intel), acpitz
    "/sys/class/hwmon/hwmon0/temp1_input",
    "/sys/class/hwmon/hwmon1/temp1_input",
    "/sys/class/hwmon/hwmon2/temp1_input",
    "/sys/class/hwmon/hwmon3/temp1_input",
    "/sys/class/thermal/thermal_zone0/temp",
    "/sys/class/thermal/thermal_zone1/temp",
]

CPU_FREQ_PATH = "/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq"

# AMD GPU (amdgpu)
AMD_GPU_BUSY = "/sys/class/drm/card0/device/gpu_busy_percent"
AMD_VRAM_USED = "/sys/class/drm/card0/device/mem_info_vram_used"
AMD_VRAM_TOTAL = "/sys/class/drm/card0/device/mem_info_vram_total"
AMD_GPU_FREQ = "/sys/class/drm/card0/device/pp_dpm_sclk"  # current sclk

# AMD GPU temperature (hwmon — may be hwmon1 or hwmon2 depending on system)
AMD_TEMP_CANDIDATES = [
    "/sys/class/hwmon/hwmon0/temp2_input",  # GPU die (k10temp on APU)
    "/sys/class/drm/card0/device/hwmon/hwmon0/temp1_input",
    "/sys/class/drm/card0/device/hwmon/hwmon1/temp1_input",
    "/sys/class/drm/card0/device/hwmon/hwmon2/temp1_input",
]

# Nvidia GPU (nvidia-smi in text mode — parsed)
import shutil

NVIDIA_SMI = shutil.which("nvidia-smi")

# Intel GPU (i915) — limited stats
INTEL_GPU_FREQ = "/sys/class/drm/card0/gt_cur_freq_mhz"

# Default network interface skip list
NET_SKIP = {"lo", "docker0", "virbr0", "tun0"}

# ── Helpers ───────────────────────────────────────────────────────────────────


def _read(path: str) -> Optional[str]:
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return None


def _read_int(path: str, default: int = 0) -> int:
    raw = _read(path)
    try:
        return int(raw) if raw is not None else default
    except ValueError:
        return default


def _read_float(path: str, default: float = 0.0) -> float:
    raw = _read(path)
    try:
        return float(raw) if raw is not None else default
    except ValueError:
        return default


# ── CPU stats ─────────────────────────────────────────────────────────────────


def _parse_proc_stat() -> dict[str, tuple[int, ...]]:
    """Return {cpu_label: (user, nice, system, idle, iowait, irq, softirq, ...)}"""
    raw = _read(PROC_STAT)
    if not raw:
        return {}
    result: dict[str, tuple[int, ...]] = {}
    for line in raw.splitlines():
        if not line.startswith("cpu"):
            break
        parts = line.split()
        label = parts[0]
        times = tuple(int(x) for x in parts[1:])
        result[label] = times
    return result


def _cpu_pct(prev: tuple, curr: tuple) -> float:
    """Compute CPU usage percentage from two /proc/stat snapshots."""
    if not prev or not curr or len(prev) < 4 or len(curr) < 4:
        return 0.0
    prev_idle = prev[3] + (prev[4] if len(prev) > 4 else 0)
    curr_idle = curr[3] + (curr[4] if len(curr) > 4 else 0)
    prev_total = sum(prev)
    curr_total = sum(curr)
    d_total = curr_total - prev_total
    d_idle = curr_idle - prev_idle
    if d_total == 0:
        return 0.0
    return max(0.0, min(100.0, (1.0 - d_idle / d_total) * 100.0))


# ── Memory stats ──────────────────────────────────────────────────────────────


def _parse_meminfo() -> dict[str, int]:
    raw = _read(PROC_MEMINFO)
    if not raw:
        return {}
    result: dict[str, int] = {}
    for line in raw.splitlines():
        parts = line.split()
        if len(parts) >= 2:
            key = parts[0].rstrip(":")
            try:
                result[key] = int(parts[1])  # value in kB
            except ValueError:
                pass
    return result


# ── Network stats ─────────────────────────────────────────────────────────────


def _parse_net_dev() -> dict[str, tuple[int, int]]:
    """{iface: (rx_bytes, tx_bytes)}"""
    raw = _read(PROC_NET_DEV)
    if not raw:
        return {}
    result: dict[str, tuple[int, int]] = {}
    for line in raw.splitlines()[2:]:  # skip 2-line header
        if ":" not in line:
            continue
        iface, rest = line.split(":", 1)
        iface = iface.strip()
        cols = rest.split()
        if len(cols) >= 9:
            rx = int(cols[0])
            tx = int(cols[8])
            result[iface] = (rx, tx)
    return result


def _best_net_iface(devs: dict[str, tuple[int, int]]) -> Optional[str]:
    """Pick the most active non-loopback interface."""
    best_iface = None
    best_total = -1
    for iface, (rx, tx) in devs.items():
        if iface in NET_SKIP:
            continue
        total = rx + tx
        if total > best_total:
            best_total = total
            best_iface = iface
    return best_iface


# ── Disk stats ────────────────────────────────────────────────────────────────


def _parse_diskstats() -> dict[str, tuple[int, int]]:
    """{device: (sectors_read, sectors_written)}"""
    raw = _read(PROC_DISKSTATS)
    if not raw:
        return {}
    result: dict[str, tuple[int, int]] = {}
    for line in raw.splitlines():
        parts = line.split()
        if len(parts) >= 14:
            dev = parts[2]
            rd_sec = int(parts[5])
            wr_sec = int(parts[9])
            result[dev] = (rd_sec, wr_sec)
    return result


# ── GPU stats ─────────────────────────────────────────────────────────────────


def _read_cpu_temp() -> float:
    """Read CPU temperature in °C from hwmon or thermal_zone."""
    for path in CPU_TEMP_CANDIDATES:
        raw = _read(path)
        if raw is not None:
            try:
                v = float(raw)
                # thermal_zone gives millidegrees, hwmon too
                if v > 1000:
                    v /= 1000.0
                if 0 < v < 200:
                    return v
            except ValueError:
                pass
    return 0.0


def _read_gpu_temp_amd() -> float:
    for path in AMD_TEMP_CANDIDATES:
        raw = _read(path)
        if raw:
            try:
                v = float(raw)
                if v > 1000:
                    v /= 1000.0
                if 0 < v < 200:
                    return v
            except ValueError:
                pass
    return 0.0


def _read_amd_stats() -> dict:
    busy = _read_int(AMD_GPU_BUSY, 0)
    vram_used = _read_int(AMD_VRAM_USED, 0) // (1024 * 1024)
    vram_tot = _read_int(AMD_VRAM_TOTAL, 0) // (1024 * 1024)
    temp = _read_gpu_temp_amd()

    # Parse current clock from pp_dpm_sclk: lines like "0: 200Mhz  1: 800Mhz *"
    freq = 0
    raw_clk = _read(AMD_GPU_FREQ)
    if raw_clk:
        for line in raw_clk.splitlines():
            if "*" in line:
                parts = line.split()
                for p in parts:
                    if p.lower().endswith("mhz"):
                        try:
                            freq = int(p[:-3])
                        except ValueError:
                            pass
                break

    return {
        "gpu_usage_pct": float(busy),
        "gpu_temp_c": temp,
        "gpu_vram_used_mb": vram_used,
        "gpu_vram_total_mb": vram_tot,
        "gpu_freq_mhz": freq,
    }


def _read_nvidia_stats() -> dict:
    if not NVIDIA_SMI:
        return {}
    try:
        import subprocess

        result = subprocess.run(
            [
                NVIDIA_SMI,
                "--query-gpu=utilization.gpu,temperature.gpu,"
                "memory.used,memory.total,clocks.gr",
                "--format=csv,noheader,nounits",
            ],
            capture_output=True,
            text=True,
            timeout=2,
        )
        if result.returncode != 0:
            return {}
        parts = [p.strip() for p in result.stdout.strip().split(",")]
        if len(parts) < 5:
            return {}
        return {
            "gpu_usage_pct": float(parts[0]),
            "gpu_temp_c": float(parts[1]),
            "gpu_vram_used_mb": int(parts[2]),
            "gpu_vram_total_mb": int(parts[3]),
            "gpu_freq_mhz": int(parts[4]) if parts[4].isdigit() else 0,
        }
    except Exception as e:
        log.debug("nvidia-smi query failed: %s", e)
        return {}


def _read_intel_gpu_stats() -> dict:
    freq = _read_int(INTEL_GPU_FREQ, 0)
    return {
        "gpu_usage_pct": 0.0,  # i915 doesn't expose this easily
        "gpu_temp_c": 0.0,
        "gpu_vram_used_mb": 0,
        "gpu_vram_total_mb": 0,
        "gpu_freq_mhz": freq,
    }


def _read_gpu_stats() -> dict:
    """Auto-detect GPU type and return stats."""
    if os.path.isfile(AMD_GPU_BUSY):
        return _read_amd_stats()
    if NVIDIA_SMI:
        stats = _read_nvidia_stats()
        if stats:
            return stats
    if os.path.isfile(INTEL_GPU_FREQ):
        return _read_intel_gpu_stats()
    return {
        "gpu_usage_pct": 0.0,
        "gpu_temp_c": 0.0,
        "gpu_vram_used_mb": 0,
        "gpu_vram_total_mb": 0,
        "gpu_freq_mhz": 0,
    }


# ── Monitor thread ────────────────────────────────────────────────────────────


class SystemMonitor:
    """
    Background thread that refreshes hardware stats every INTERVAL seconds.
    Consumers call snapshot() to get the latest data without blocking.
    """

    INTERVAL = 1.0  # seconds between full polls

    def __init__(self):
        self._lock = threading.Lock()
        self._data: dict = self._empty_snapshot()
        self._thread = threading.Thread(
            target=self._loop, daemon=True, name="system-monitor"
        )
        self._stop = threading.Event()

        # Previous /proc/stat sample for delta calculation
        self._prev_cpu_stat: dict[str, tuple] = {}
        self._prev_net: dict[str, tuple] = {}
        self._prev_disk: dict[str, tuple] = {}
        self._prev_time: float = time.monotonic()

    # ── Lifecycle ─────────────────────────────────────────────────────────────

    def start(self):
        # Prime previous-state for deltas
        self._prev_cpu_stat = _parse_proc_stat()
        self._prev_net = _parse_net_dev()
        self._prev_disk = _parse_diskstats()
        self._prev_time = time.monotonic()
        self._thread.start()
        log.info("SystemMonitor started")

    def stop(self):
        self._stop.set()
        self._thread.join(timeout=3)
        log.info("SystemMonitor stopped")

    def snapshot(self) -> dict:
        """Return a copy of the latest stats dict. Thread-safe."""
        with self._lock:
            return dict(self._data)

    # ── Poll loop ─────────────────────────────────────────────────────────────

    def _loop(self):
        while not self._stop.wait(self.INTERVAL):
            try:
                data = self._poll()
                with self._lock:
                    self._data = data
            except Exception as exc:
                log.warning("SystemMonitor poll error: %s", exc)

    def _poll(self) -> dict:
        now = time.monotonic()
        dt = max(0.001, now - self._prev_time)
        self._prev_time = now

        # ── CPU ──
        curr_cpu = _parse_proc_stat()
        cpu_pcts: list[float] = []
        overall = 0.0

        if "cpu" in curr_cpu and "cpu" in self._prev_cpu_stat:
            overall = _cpu_pct(self._prev_cpu_stat["cpu"], curr_cpu["cpu"])

        core_idx = 0
        while True:
            label = f"cpu{core_idx}"
            if label not in curr_cpu:
                break
            if label in self._prev_cpu_stat:
                cpu_pcts.append(_cpu_pct(self._prev_cpu_stat[label], curr_cpu[label]))
            else:
                cpu_pcts.append(0.0)
            core_idx += 1

        self._prev_cpu_stat = curr_cpu

        cpu_temp = _read_cpu_temp()
        cpu_freq = _read_int(CPU_FREQ_PATH, 0) // 1000  # kHz -> MHz

        # ── Memory ──
        mem = _parse_meminfo()
        mem_total = mem.get("MemTotal", 0) // 1024  # kB -> MB
        mem_free = mem.get("MemFree", 0) // 1024
        mem_bufs = mem.get("Buffers", 0) // 1024
        mem_cached = mem.get("Cached", 0) // 1024
        mem_avail = mem.get("MemAvailable", mem_free) // 1024
        mem_used = mem_total - mem_free - mem_bufs - mem_cached
        swap_total = mem.get("SwapTotal", 0) // 1024
        swap_free = mem.get("SwapFree", 0) // 1024
        swap_used = swap_total - swap_free

        # ── Network ──
        curr_net = _parse_net_dev()
        iface = _best_net_iface(curr_net) or ""
        net_rx_kbps = 0.0
        net_tx_kbps = 0.0
        if iface and iface in curr_net and iface in self._prev_net:
            rx_now, tx_now = curr_net[iface]
            rx_prev, tx_prev = self._prev_net[iface]
            net_rx_kbps = max(0.0, (rx_now - rx_prev) / dt / 1024)
            net_tx_kbps = max(0.0, (tx_now - tx_prev) / dt / 1024)
        self._prev_net = curr_net

        # ── Disk ──
        curr_disk = _parse_diskstats()
        disk_rd_mbps = 0.0
        disk_wr_mbps = 0.0
        SECTOR = 512
        for dev, (rd, wr) in curr_disk.items():
            if dev.startswith("loop") or dev.startswith("ram"):
                continue
            if dev in self._prev_disk:
                pr, pw = self._prev_disk[dev]
                disk_rd_mbps += max(0.0, (rd - pr) * SECTOR / dt / (1024 * 1024))
                disk_wr_mbps += max(0.0, (wr - pw) * SECTOR / dt / (1024 * 1024))
        self._prev_disk = curr_disk

        # ── GPU ──
        gpu = _read_gpu_stats()

        return {
            "cpu_usage_pct": round(overall, 1),
            "cpu_per_core_pct": [round(p, 1) for p in cpu_pcts],
            "cpu_temp_c": round(cpu_temp, 1),
            "cpu_freq_mhz": cpu_freq,
            "ram_total_mb": mem_total,
            "ram_used_mb": max(0, mem_used),
            "ram_available_mb": mem_avail,
            "swap_used_mb": max(0, swap_used),
            "net_rx_kbps": round(net_rx_kbps, 1),
            "net_tx_kbps": round(net_tx_kbps, 1),
            "net_iface": iface,
            "disk_read_mbps": round(disk_rd_mbps, 2),
            "disk_write_mbps": round(disk_wr_mbps, 2),
            **gpu,
        }

    @staticmethod
    def _empty_snapshot() -> dict:
        return {
            "cpu_usage_pct": 0.0,
            "cpu_per_core_pct": [],
            "cpu_temp_c": 0.0,
            "cpu_freq_mhz": 0,
            "ram_total_mb": 0,
            "ram_used_mb": 0,
            "ram_available_mb": 0,
            "swap_used_mb": 0,
            "gpu_usage_pct": 0.0,
            "gpu_temp_c": 0.0,
            "gpu_vram_used_mb": 0,
            "gpu_vram_total_mb": 0,
            "gpu_freq_mhz": 0,
            "net_rx_kbps": 0.0,
            "net_tx_kbps": 0.0,
            "net_iface": "",
            "disk_read_mbps": 0.0,
            "disk_write_mbps": 0.0,
        }
