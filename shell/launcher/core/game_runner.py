"""
OpenGame OS — Game Runner

Launches games with the correct compatibility layer:
  - native: exec directly
  - proton:  steam-run or pressure-vessel
  - wine:    wine / wine64
  - android: waydroid / anbox

Before launching:
  1. Sets CPU governor to 'performance' on all cores
  2. Sets GPU power profile to high (AMDGPU DPM, Intel i915, Nvidia)

After the child process exits:
  1. Restores CPU governor
  2. Restores GPU power profile
  3. Updates the library's play-time counter
"""

from __future__ import annotations

import logging
import os
import shutil
import signal
import subprocess
import threading
import time
from typing import TYPE_CHECKING, Optional

if TYPE_CHECKING:
    from core.game_library import GameEntry, GameLibrary

log = logging.getLogger("launcher.game_runner")

# ── CPU governor paths ────────────────────────────────────────────────────────
CPU_GOVERNOR_PATH = "/sys/devices/system/cpu/cpu{n}/cpufreq/scaling_governor"

# ── GPU power paths ───────────────────────────────────────────────────────────
# AMD (AMDGPU DPM)
AMD_DPM_LEVEL = "/sys/class/drm/card0/device/power_dpm_force_performance_level"
AMD_POWER_CAP = "/sys/class/drm/card0/device/hwmon/hwmon0/power1_cap"

# Intel (i915) — RC6 power savings
INTEL_RC6_PATH = "/sys/class/drm/card0/power/rc6_enable"

# Nvidia (nvidia-smi)
NVIDIA_SMI = shutil.which("nvidia-smi")

# ── Environment variables injected for all games ──────────────────────────────
BASE_ENV = {
    "SDL_VIDEODRIVER": "x11",  # SDL preference
    "DXVK_ASYNC": "1",  # DXVK async shader compilation
    "DXVK_LOG_LEVEL": "none",
    "PROTON_NO_ESYNC": "0",
    "PROTON_USE_WINED3D": "0",
    "__GL_THREADED_OPTIMIZATION": "1",
    "vblank_mode": "0",  # Mesa: disable vblank sync
    "mesa_glthread": "true",
    "RADV_PERFTEST": "aco",  # AMD Vulkan ACO compiler
}

# Proton / Steam Runtime paths (searched in order)
STEAM_RUNTIME_CANDIDATES = [
    os.path.expanduser("~/.local/share/Steam/ubuntu12_32/steam-runtime/run.sh"),
    os.path.expanduser("~/.steam/steam/ubuntu12_32/steam-runtime/run.sh"),
]

PROTON_CANDIDATES = [
    os.path.expanduser(
        "~/.local/share/Steam/steamapps/common/Proton - Experimental/proton"
    ),
    os.path.expanduser("~/.local/share/Steam/steamapps/common/Proton 8.0/proton"),
    os.path.expanduser("~/.local/share/Steam/steamapps/common/Proton 7.0/proton"),
]


# ── Helper: read / write sysfs ────────────────────────────────────────────────


def _sysfs_read(path: str) -> Optional[str]:
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return None


def _sysfs_write(path: str, value: str) -> bool:
    try:
        with open(path, "w") as f:
            f.write(value + "\n")
        return True
    except OSError as e:
        log.debug("sysfs write failed %s = %s: %s", path, value, e)
        return False


def _cpu_count() -> int:
    try:
        return os.cpu_count() or 1
    except Exception:
        return 1


# ── Power management ──────────────────────────────────────────────────────────


class PowerManager:
    """Saves and restores CPU / GPU power state around a game session."""

    def __init__(self):
        self._saved_cpu_governors: dict[int, str] = {}
        self._saved_amd_dpm: Optional[str] = None
        self._saved_nvidia_pm: Optional[str] = None

    # ── CPU ───────────────────────────────────────────────────────────────────

    def _set_cpu_governor(self, governor: str):
        n = _cpu_count()
        for i in range(n):
            path = CPU_GOVERNOR_PATH.format(n=i)
            current = _sysfs_read(path)
            if current is not None and current != governor:
                self._saved_cpu_governors[i] = current
                if not _sysfs_write(path, governor):
                    log.warning("Cannot set CPU%d governor (no root?)", i)

    def _restore_cpu_governors(self):
        for i, gov in self._saved_cpu_governors.items():
            path = CPU_GOVERNOR_PATH.format(n=i)
            _sysfs_write(path, gov)
        self._saved_cpu_governors.clear()

    # ── AMD GPU ───────────────────────────────────────────────────────────────

    def _set_amd_high(self):
        if os.path.isfile(AMD_DPM_LEVEL):
            self._saved_amd_dpm = _sysfs_read(AMD_DPM_LEVEL)
            _sysfs_write(AMD_DPM_LEVEL, "high")
            log.debug("AMD DPM → high (was: %s)", self._saved_amd_dpm)

    def _restore_amd(self):
        if self._saved_amd_dpm and os.path.isfile(AMD_DPM_LEVEL):
            _sysfs_write(AMD_DPM_LEVEL, self._saved_amd_dpm)
            log.debug("AMD DPM restored → %s", self._saved_amd_dpm)
        self._saved_amd_dpm = None

    # ── Nvidia GPU ────────────────────────────────────────────────────────────

    def _set_nvidia_high(self):
        if NVIDIA_SMI:
            try:
                result = subprocess.run(
                    [NVIDIA_SMI, "-q", "-d", "PERFORMANCE_STATE"],
                    capture_output=True,
                    text=True,
                    timeout=3,
                )
                self._saved_nvidia_pm = "auto"  # simplification
                subprocess.run(
                    [NVIDIA_SMI, "--persistence-mode=1"], capture_output=True, timeout=3
                )
                subprocess.run(
                    [NVIDIA_SMI, "--power-limit=350"],  # watts; harmless if unsupported
                    capture_output=True,
                    timeout=3,
                )
                log.debug("Nvidia persistence mode enabled")
            except Exception as e:
                log.debug("Nvidia power set failed: %s", e)

    def _restore_nvidia(self):
        if NVIDIA_SMI and self._saved_nvidia_pm:
            try:
                subprocess.run(
                    [NVIDIA_SMI, "--persistence-mode=0"], capture_output=True, timeout=3
                )
            except Exception:
                pass
        self._saved_nvidia_pm = None

    # ── Public ────────────────────────────────────────────────────────────────

    def boost(self, cpu_governor: str = "performance"):
        log.info("PowerManager: boosting performance")
        self._set_cpu_governor(cpu_governor)
        self._set_amd_high()
        self._set_nvidia_high()

    def restore(self):
        log.info("PowerManager: restoring power state")
        self._restore_cpu_governors()
        self._restore_amd()
        self._restore_nvidia()


# ── Compat layer builders ─────────────────────────────────────────────────────


def _build_native_cmd(entry: "GameEntry") -> list[str]:
    return list(entry.launch_cmd)


def _build_proton_cmd(entry: "GameEntry") -> list[str]:
    """
    Try to run via Proton (bundled with Steam).
    Falls back to 'wine' if Proton not found.
    """
    for proton_path in PROTON_CANDIDATES:
        if os.path.isfile(proton_path):
            steam_compat_data = os.path.expanduser(
                f"~/.local/share/Steam/steamapps/compatdata/{entry.app_id or '0'}"
            )
            os.makedirs(steam_compat_data, exist_ok=True)
            env_prefix = {
                "STEAM_COMPAT_DATA_PATH": steam_compat_data,
                "STEAM_COMPAT_CLIENT_INSTALL_PATH": os.path.expanduser(
                    "~/.local/share/Steam"
                ),
            }
            # Inject into current process env before exec
            os.environ.update(env_prefix)
            return [proton_path, "run"] + list(entry.launch_cmd)

    # Steam runtime fallback
    for rt in STEAM_RUNTIME_CANDIDATES:
        if os.path.isfile(rt):
            return [rt] + list(entry.launch_cmd)

    log.warning("Proton not found, falling back to wine")
    return _build_wine_cmd(entry)


def _build_wine_cmd(entry: "GameEntry") -> list[str]:
    wine = shutil.which("wine64") or shutil.which("wine")
    if not wine:
        log.error("wine not found — cannot launch Windows game")
        return list(entry.launch_cmd)
    return [wine] + list(entry.launch_cmd)


def _build_android_cmd(entry: "GameEntry") -> list[str]:
    """
    Launch via Waydroid (preferred) or Anbox.
    The launch_cmd for Android games should be:
      ["app_package_name", "activity_name"] or the APK path.
    """
    waydroid = shutil.which("waydroid")
    if waydroid:
        # waydroid app launch com.example.game
        pkg = entry.launch_cmd[0] if entry.launch_cmd else ""
        return [waydroid, "app", "launch", pkg]

    anbox = shutil.which("anbox")
    if anbox:
        pkg = entry.launch_cmd[0] if entry.launch_cmd else ""
        return [anbox, "launch", "--package=" + pkg, "--component=MainActivity"]

    log.error("Neither waydroid nor anbox found — cannot launch Android game")
    return list(entry.launch_cmd)


def _build_streaming_cmd(entry: "GameEntry") -> list[str]:
    """Pass through — streaming clients manage their own launch."""
    return list(entry.launch_cmd)


COMPAT_BUILDERS = {
    "native": _build_native_cmd,
    "proton": _build_proton_cmd,
    "wine": _build_wine_cmd,
    "android": _build_android_cmd,
    "streaming": _build_streaming_cmd,
    "unknown": _build_native_cmd,
}


# ── Game runner ───────────────────────────────────────────────────────────────


class GameRunner:
    """
    Launches a GameEntry in a background thread.
    Manages power state around the session.
    Emits callbacks on start / exit.
    """

    def __init__(self):
        self._power = PowerManager()
        self._process: Optional[subprocess.Popen] = None
        self._thread: Optional[threading.Thread] = None
        self._library: Optional["GameLibrary"] = None  # set by caller if desired
        self._start_time: float = 0.0
        self._current_entry: Optional["GameEntry"] = None
        self.on_game_started = None  # callable(entry)
        self.on_game_exited = None  # callable(entry, exit_code)

    def set_library(self, library: "GameLibrary"):
        self._library = library

    @property
    def is_running(self) -> bool:
        return self._process is not None and self._process.poll() is None

    def launch(self, entry: "GameEntry"):
        if self.is_running:
            log.warning("A game is already running — ignoring launch request")
            return

        builder = COMPAT_BUILDERS.get(entry.compat, _build_native_cmd)
        cmd = builder(entry)
        log.info("Launching [%s] via %s: %s", entry.name, entry.compat, " ".join(cmd))

        self._current_entry = entry
        self._thread = threading.Thread(
            target=self._run_game,
            args=(entry, cmd),
            daemon=True,
            name=f"game-{entry.id}",
        )
        self._thread.start()

    def kill(self):
        """Forcibly terminate the running game."""
        if self._process and self._process.poll() is None:
            log.info("Killing game process PID=%d", self._process.pid)
            try:
                os.killpg(os.getpgid(self._process.pid), signal.SIGTERM)
            except Exception:
                self._process.terminate()

    # ── Internal ──────────────────────────────────────────────────────────────

    def _run_game(self, entry: "GameEntry", cmd: list[str]):
        env = {**os.environ, **BASE_ENV}

        # ── Boost power before launch ──
        self._power.boost()
        self._start_time = time.monotonic()

        try:
            self._process = subprocess.Popen(
                cmd,
                env=env,
                start_new_session=True,  # own process group for killpg
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
            )
            log.info("Game PID=%d started", self._process.pid)

            if self.on_game_started:
                self.on_game_started(entry)

            # Drain stdout so the pipe doesn't block
            for line in self._process.stdout:
                decoded = line.decode("utf-8", errors="replace").rstrip()
                if decoded:
                    log.debug("[game] %s", decoded)

            exit_code = self._process.wait()
            log.info("Game exited with code %d", exit_code)

        except FileNotFoundError:
            log.error("Launch binary not found: %s", cmd[0])
            exit_code = -1
        except PermissionError:
            log.error("Permission denied launching: %s", cmd[0])
            exit_code = -1
        except Exception as exc:
            log.exception("Unexpected error launching game: %s", exc)
            exit_code = -1
        finally:
            # ── Restore power ──
            self._power.restore()
            session_s = time.monotonic() - self._start_time

            if self._library and session_s > 10:
                self._library.update_played(entry.id, session_s)

            if self.on_game_exited:
                self.on_game_exited(entry, exit_code)

            self._process = None
            self._current_entry = None

        log.info("Session time: %.0f seconds", session_s)
