#!/usr/bin/env python3
"""
OpenGame OS - Settings Backend Service
Monitors ~/.opengameos/settings.json and applies changes to the system.

This service runs in the background and applies settings changes to the actual
system hardware/software when the settings file is modified.

It can also be imported as a module and driven directly:

    from shell.launcher.core.settings_backend import SettingsBackend
    backend = SettingsBackend()
    backend.apply_all_settings()          # load from disk and apply everything
    backend.apply_setting("volume", 75)   # apply a single key immediately
"""

import json
import logging
import os
import subprocess
import time
from pathlib import Path
from typing import Any, Dict, Optional, Set

log = logging.getLogger("settings_backend")

CONFIG_PATH = os.path.expanduser("~/.opengameos/settings.json")

# ---------------------------------------------------------------------------
# Key → section routing table used by apply_setting()
# ---------------------------------------------------------------------------
_DISPLAY_KEYS: Set[str] = {"resolution", "refresh_rate", "brightness"}
_AUDIO_KEYS: Set[str] = {"audio_sink", "volume", "sample_rate"}
_NETWORK_KEYS: Set[str] = {"wifi_enabled", "eth_enabled", "dns"}
_CONTROLLER_KEYS: Set[str] = {"rumble", "rumble_strength", "swap_ab", "deadzone"}
_STREAMING_KEYS: Set[str] = {
    "streaming_enabled",
    "stream_codec",
    "stream_bitrate",
    "stream_resolution",
    "stream_fps",
}
_SYSTEM_KEYS: Set[str] = {"cpu_governor", "gpu_profile"}


class SettingsBackend:
    """Applies settings from ~/.opengameos/settings.json to the actual system."""

    def __init__(self) -> None:
        self.config: Dict[str, Any] = {}
        self.last_mtime: Optional[float] = None

    # -----------------------------------------------------------------------
    # Config I/O
    # -----------------------------------------------------------------------

    def load_config(self) -> Dict[str, Any]:
        """Load settings from the JSON config file. Returns {} on any error."""
        if not os.path.exists(CONFIG_PATH):
            log.debug("Config file not found: %s", CONFIG_PATH)
            return {}
        try:
            with open(CONFIG_PATH, "r") as fh:
                return json.load(fh)
        except Exception as exc:
            log.error("Failed to load config: %s", exc)
            return {}

    # -----------------------------------------------------------------------
    # System helpers
    # -----------------------------------------------------------------------

    def _run(
        self,
        cmd: list[str],
        *,
        input: Optional[str] = None,
        timeout: int = 10,
    ) -> "subprocess.CompletedProcess[str]":
        """Run *cmd* and return the CompletedProcess. Never raises on non-zero exit."""
        return subprocess.run(
            cmd,
            input=input,
            capture_output=True,
            text=True,
            timeout=timeout,
        )

    def run_command(self, cmd: list, *, input: Optional[str] = None) -> bool:
        """
        Public convenience wrapper around ``_run()``.

        Runs *cmd* and returns ``True`` when the process exits with code 0,
        ``False`` on non-zero exit or any exception.  Callers that need the
        full ``CompletedProcess`` should use the private ``_run()`` instead.
        """
        try:
            result = self._run(cmd, input=input)
            if result.returncode != 0:
                log.warning(
                    "Command failed (%d): %s\n%s",
                    result.returncode,
                    " ".join(str(a) for a in cmd),
                    result.stderr.strip(),
                )
                return False
            return True
        except Exception as exc:
            log.error("Command error: %s: %s", " ".join(str(a) for a in cmd), exc)
            return False

    def _call_helper(self, *args: str) -> bool:
        """
        Invoke ``/usr/local/bin/ogos-system-helper`` with *args* via pkexec
        (preferred) or sudo (fallback).  Returns True when the helper exits 0.

        The helper is a small, root-owned bash script that validates every
        argument against a hard-coded allowlist before touching any sysfs path.
        It prints ``OK: …`` on success and ``ERROR: …`` on failure.
        """
        helper = "/usr/local/bin/ogos-system-helper"
        if not Path(helper).exists():
            log.warning(
                "System helper not installed at %s — run services/system/install-helper.sh",
                helper,
            )
            return False

        last_stderr = ""
        for prefix in [["pkexec"], ["sudo"]]:
            try:
                result = subprocess.run(
                    prefix + [helper] + list(args),
                    capture_output=True,
                    text=True,
                    timeout=10,
                )
                if result.returncode == 0:
                    log.info("Helper OK: %s", result.stdout.strip())
                    return True
                last_stderr = result.stderr.strip()
                log.debug(
                    "Helper via %s returned %d: %s",
                    prefix[0],
                    result.returncode,
                    last_stderr,
                )
            except FileNotFoundError:
                log.debug("%s not available — trying next escalation method", prefix[0])
            except Exception as exc:
                last_stderr = str(exc)
                log.debug("Helper attempt with %s raised: %s", prefix[0], exc)

        log.warning("Helper failed for args %s: %s", args, last_stderr)
        return False

    def _get_xrandr_output(self) -> str:
        """
        Return the name of the first connected display output detected by xrandr
        (e.g. 'eDP-1', 'HDMI-1', 'DP-1').  Returns '' when nothing is found.
        """
        try:
            result = self._run(["xrandr"], timeout=5)
            for line in result.stdout.splitlines():
                if " connected" in line:
                    name = line.split()[0]
                    log.debug("Detected connected display: %s", name)
                    return name
        except Exception as exc:
            log.warning("xrandr output detection failed: %s", exc)
        return ""

    def _get_active_connection(self, conn_type: Optional[str] = None) -> str:
        """
        Return the NetworkManager connection name that is currently active.

        *conn_type* may be ``'ethernet'``, ``'wifi'``, etc. to filter by
        connection type.  When omitted the first active connection is returned.
        Returns ``''`` if none is found.
        """
        try:
            result = self._run(
                ["nmcli", "-t", "-f", "NAME,TYPE", "connection", "show", "--active"],
                timeout=5,
            )
            for line in result.stdout.splitlines():
                line = line.strip()
                if not line:
                    continue
                # nmcli -t uses ':' as field separator; connection names may
                # themselves contain colons, so split from the right.
                parts = line.rsplit(":", 1)
                if len(parts) < 2:
                    continue
                name, ctype = parts[0], parts[1]
                if conn_type is None or conn_type.lower() in ctype.lower():
                    log.debug("Active NM connection: '%s' (type: %s)", name, ctype)
                    return name
        except Exception as exc:
            log.warning("Failed to detect active NM connection: %s", exc)
        return ""

    # -----------------------------------------------------------------------
    # Display
    # -----------------------------------------------------------------------

    def apply_display_settings(self, config: Dict[str, Any]) -> bool:
        """Apply display resolution, refresh rate, and brightness. Returns True on full success."""
        success = True

        # Only attempt xrandr when a DISPLAY is available
        output = self._get_xrandr_output() if os.environ.get("DISPLAY") else ""

        # --- Resolution + refresh rate ---------------------------------------
        resolution = str(config.get("resolution", "1920x1080"))
        refresh_rate = str(config.get("refresh_rate", "60"))

        if output:
            cmd = [
                "xrandr",
                "--output",
                output,
                "--mode",
                resolution,
                "--rate",
                refresh_rate,
            ]
            try:
                result = self._run(cmd)
                if result.returncode == 0:
                    log.info(
                        "Applied resolution: %s @ %s Hz on %s",
                        resolution,
                        refresh_rate,
                        output,
                    )
                else:
                    log.warning(
                        "xrandr resolution failed on %s: %s",
                        output,
                        result.stderr.strip(),
                    )
                    success = False
            except Exception as exc:
                log.error("xrandr resolution error: %s", exc)
                success = False
        else:
            if os.environ.get("DISPLAY"):
                log.warning(
                    "No connected display found via xrandr — skipping resolution"
                )

        # --- Brightness (xrandr) --------------------------------------------
        brightness = int(config.get("brightness", 80))
        brightness_frac = brightness / 100.0

        if output:
            cmd = [
                "xrandr",
                "--output",
                output,
                "--brightness",
                f"{brightness_frac:.2f}",
            ]
            try:
                result = self._run(cmd)
                if result.returncode == 0:
                    log.info(
                        "Applied xrandr brightness: %d%% on %s", brightness, output
                    )
                else:
                    log.warning(
                        "xrandr brightness failed on %s: %s",
                        output,
                        result.stderr.strip(),
                    )
            except Exception as exc:
                log.warning("xrandr brightness error: %s", exc)

        # --- Brightness (sysfs backlight) ------------------------------------
        backlight_paths = sorted(Path("/sys/class/backlight").glob("*/brightness"))
        for bl_path in backlight_paths:
            max_bl_path = bl_path.parent / "max_brightness"
            try:
                if not max_bl_path.exists():
                    continue
                max_val = int(max_bl_path.read_text().strip())
                target = str(int(max_val * brightness_frac))

                try:
                    bl_path.write_text(target)
                    log.info(
                        "Applied backlight brightness %s/%d via %s",
                        target,
                        max_val,
                        bl_path,
                    )
                except PermissionError:
                    result = subprocess.run(
                        ["pkexec", "tee", str(bl_path)],
                        input=target,
                        capture_output=True,
                        text=True,
                        timeout=10,
                    )
                    if result.returncode == 0:
                        log.info("Applied backlight brightness via pkexec: %s", bl_path)
                    else:
                        log.warning(
                            "pkexec tee backlight failed for %s: %s",
                            bl_path,
                            result.stderr.strip(),
                        )
                        success = False

            except Exception as exc:
                log.warning("Failed to set backlight %s: %s", bl_path, exc)

        return success

    # -----------------------------------------------------------------------
    # Audio
    # -----------------------------------------------------------------------

    def apply_audio_settings(self, config: Dict[str, Any]) -> bool:
        """Apply audio sink, master volume, and PipeWire sample rate. Returns True on full success."""
        success = True

        # --- Default sink ---------------------------------------------------
        audio_sink = config.get("audio_sink", "")
        if audio_sink and audio_sink.lower() not in (
            "",
            "auto",
            "auto (system default)",
        ):
            try:
                result = self._run(["pactl", "set-default-sink", audio_sink])
                if result.returncode == 0:
                    log.info("Applied audio sink: %s", audio_sink)
                else:
                    log.warning(
                        "pactl set-default-sink failed: %s", result.stderr.strip()
                    )
                    success = False
            except Exception as exc:
                log.error("pactl set-default-sink error: %s", exc)
                success = False

        # --- Master volume (applied immediately via pactl) -------------------
        volume = int(config.get("volume", 80))
        try:
            result = self._run(
                ["pactl", "set-sink-volume", "@DEFAULT_SINK@", f"{volume}%"]
            )
            if result.returncode == 0:
                log.info("Applied volume: %d%%", volume)
            else:
                log.warning("pactl set-sink-volume failed: %s", result.stderr.strip())
                success = False
        except Exception as exc:
            log.error("pactl set-sink-volume error: %s", exc)
            success = False

        # --- PipeWire sample rate (written to user conf; needs pw restart) ---
        sample_rate = str(config.get("sample_rate", "48000"))
        pipewire_conf = (
            Path.home() / ".config" / "pipewire" / "pipewire.conf.d" / "99-ogos.conf"
        )
        try:
            pipewire_conf.parent.mkdir(parents=True, exist_ok=True)
            pipewire_conf.write_text(
                "context.properties = {\n"
                f"    default.clock.rate = {sample_rate}\n"
                f"    default.clock.allowed-rates = [ {sample_rate} ]\n"
                "}\n"
            )
            log.info(
                "Applied PipeWire sample rate: %s Hz (PipeWire restart required)",
                sample_rate,
            )
        except Exception as exc:
            log.error("Failed to write PipeWire config: %s", exc)
            success = False

        return success

    # -----------------------------------------------------------------------
    # Network
    # -----------------------------------------------------------------------

    def apply_network_settings(self, config: Dict[str, Any]) -> bool:
        """Apply WiFi toggle and DNS settings. Returns True on full success."""
        success = True

        # --- WiFi -----------------------------------------------------------
        wifi_enabled = bool(config.get("wifi_enabled", True))
        wifi_state = "on" if wifi_enabled else "off"
        try:
            result = self._run(["nmcli", "radio", "wifi", wifi_state])
            if result.returncode == 0:
                log.info("WiFi %s", "enabled" if wifi_enabled else "disabled")
            else:
                log.warning(
                    "nmcli wifi %s failed: %s", wifi_state, result.stderr.strip()
                )
                success = False
        except Exception as exc:
            log.error("nmcli wifi error: %s", exc)
            success = False

        # --- DNS ------------------------------------------------------------
        dns = config.get("dns", "Auto (DHCP)")
        if dns and dns != "Auto (DHCP)":
            # Strip human-readable label, e.g. "1.1.1.1 (Cloudflare)" -> "1.1.1.1"
            dns_ip = dns.split()[0]

            # Detect the real active connection name — never hardcode "auto"
            conn_name = self._get_active_connection()
            if conn_name:
                try:
                    result = self._run(
                        [
                            "nmcli",
                            "connection",
                            "modify",
                            conn_name,
                            "ipv4.dns",
                            dns_ip,
                        ]
                    )
                    if result.returncode == 0:
                        log.info("Applied DNS %s to connection '%s'", dns_ip, conn_name)
                        # Reconnect so the new DNS takes effect immediately
                        up = self._run(["nmcli", "connection", "up", conn_name])
                        if up.returncode != 0:
                            log.warning(
                                "nmcli connection up '%s' failed: %s",
                                conn_name,
                                up.stderr.strip(),
                            )
                    else:
                        log.warning(
                            "nmcli DNS modify failed for '%s': %s",
                            conn_name,
                            result.stderr.strip(),
                        )
                        success = False
                except Exception as exc:
                    log.error("nmcli DNS error: %s", exc)
                    success = False
            else:
                log.warning(
                    "No active NM connection found — skipping DNS change to %s", dns_ip
                )

        return success

    # -----------------------------------------------------------------------
    # Controller
    # -----------------------------------------------------------------------

    def apply_controller_settings(self, config: Dict[str, Any]) -> bool:
        """Write controller preferences to ~/.opengameos/controller.conf. Returns True on success."""
        rumble_enabled = bool(config.get("rumble", True))
        rumble_strength = int(config.get("rumble_strength", 80))
        swap_ab = bool(config.get("swap_ab", False))
        deadzone = config.get("deadzone", "Medium (0.25)")

        controller_conf = Path.home() / ".opengameos" / "controller.conf"
        try:
            controller_conf.parent.mkdir(parents=True, exist_ok=True)
            controller_conf.write_text(
                f"RUMBLE_ENABLED={1 if rumble_enabled else 0}\n"
                f"RUMBLE_STRENGTH={rumble_strength}\n"
                f"SWAP_AB={1 if swap_ab else 0}\n"
                f"DEADZONE={deadzone}\n"
            )
            log.info(
                "Applied controller settings (rumble=%s strength=%d swap_ab=%s deadzone=%s)",
                rumble_enabled,
                rumble_strength,
                swap_ab,
                deadzone,
            )
            return True
        except Exception as exc:
            log.error("Failed to write controller config: %s", exc)
            return False

    # -----------------------------------------------------------------------
    # Cloud streaming
    # -----------------------------------------------------------------------

    def apply_streaming_settings(self, config: Dict[str, Any]) -> bool:
        """Write Moonlight streaming config when streaming is enabled. Returns True on success."""
        streaming_enabled = bool(config.get("streaming_enabled", False))
        if not streaming_enabled:
            log.debug("Streaming disabled — skipping Moonlight config")
            return True

        codec_map = {"H.264": "h264", "HEVC (H.265)": "hevc", "AV1": "av1"}
        codec = config.get("stream_codec", "HEVC (H.265)")
        codec_val = codec_map.get(codec, "hevc")
        bitrate_kbps = int(config.get("stream_bitrate", 30)) * 1000  # Mbps → Kbps
        resolution = config.get("stream_resolution", "1080p")
        fps = int(config.get("stream_fps", 60))

        moonlight_conf = Path.home() / ".config" / "moonlight" / "moonlight.conf"
        try:
            moonlight_conf.parent.mkdir(parents=True, exist_ok=True)
            moonlight_conf.write_text(
                f"codec = {codec_val}\n"
                f"bitrate = {bitrate_kbps}\n"
                f"resolution = {resolution}\n"
                f"fps = {fps}\n"
            )
            log.info(
                "Applied streaming settings: codec=%s bitrate=%d Kbps res=%s fps=%d",
                codec_val,
                bitrate_kbps,
                resolution,
                fps,
            )
            return True
        except Exception as exc:
            log.error("Failed to write Moonlight config: %s", exc)
            return False

    # -----------------------------------------------------------------------
    # System (CPU / GPU)
    # -----------------------------------------------------------------------

    def apply_system_settings(self, config: Dict[str, Any]) -> bool:
        """
        Apply CPU governor and GPU power profile via the privileged system
        helper (``/usr/local/bin/ogos-system-helper``).

        The helper is called through pkexec or sudo so that the launcher
        itself never needs to run as root.  Returns True only when both
        commands succeed (or are gracefully skipped because the helper is
        not installed).
        """
        success = True

        # --- CPU governor ---------------------------------------------------
        governor = str(config.get("cpu_governor", "performance"))
        log.info("Setting CPU governor → %s", governor)
        if not self._call_helper("cpu-governor", governor):
            success = False

        # --- GPU power profile (AMD DPM / NVIDIA) ---------------------------
        gpu_profile = str(config.get("gpu_profile", "auto"))
        log.info("Setting GPU power profile → %s", gpu_profile)
        if not self._call_helper("gpu-profile", gpu_profile):
            success = False

        return success

    # -----------------------------------------------------------------------
    # Public API — apply all / apply one
    # -----------------------------------------------------------------------

    def apply_all_settings(self, config: Optional[Dict[str, Any]] = None) -> bool:
        """
        Apply every settings section.

        *config* is optional: when omitted the settings are loaded from disk.
        Returns True only when every section succeeds.
        """
        if config is None:
            config = self.load_config()

        if not config:
            log.warning("apply_all_settings: config is empty — nothing to apply")
            return False

        log.info("Applying all settings to system…")

        results = {
            "display": self.apply_display_settings(config),
            "audio": self.apply_audio_settings(config),
            "network": self.apply_network_settings(config),
            "controller": self.apply_controller_settings(config),
            "streaming": self.apply_streaming_settings(config),
            "system": self.apply_system_settings(config),
        }

        failed = [section for section, ok in results.items() if not ok]
        if failed:
            log.warning("Settings applied with errors in: %s", ", ".join(failed))
        else:
            log.info("All settings applied successfully")

        return len(failed) == 0

    def apply_setting(self, key: str, value: Any) -> bool:
        """
        Apply a single setting immediately by key name.

        Dispatches to the correct ``apply_*`` method using a minimal config
        dict (the current on-disk config merged with the new value) so that
        companion keys required by the same command are present.

        Returns True on success, False on failure.

        Example::

            backend.apply_setting("volume", 60)
            backend.apply_setting("cpu_governor", "powersave")
            backend.apply_setting("resolution", "2560x1600")
        """
        # Build a minimal config: start from the last-known or on-disk config
        # so companion keys needed by the handler are populated correctly.
        base: Dict[str, Any] = dict(self.config) if self.config else self.load_config()
        minimal: Dict[str, Any] = {**base, key: value}

        if key in _DISPLAY_KEYS:
            log.info("apply_setting: display '%s' = %r", key, value)
            return self.apply_display_settings(minimal)

        if key in _AUDIO_KEYS:
            log.info("apply_setting: audio '%s' = %r", key, value)
            return self.apply_audio_settings(minimal)

        if key in _NETWORK_KEYS:
            log.info("apply_setting: network '%s' = %r", key, value)
            return self.apply_network_settings(minimal)

        if key in _CONTROLLER_KEYS:
            log.info("apply_setting: controller '%s' = %r", key, value)
            return self.apply_controller_settings(minimal)

        if key in _STREAMING_KEYS:
            log.info("apply_setting: streaming '%s' = %r", key, value)
            return self.apply_streaming_settings(minimal)

        if key in _SYSTEM_KEYS:
            log.info("apply_setting: system '%s' = %r", key, value)
            return self.apply_system_settings(minimal)

        log.warning("apply_setting: unknown key '%s' — no handler registered", key)
        return False

    # -----------------------------------------------------------------------
    # Watch loop (daemon / service mode)
    # -----------------------------------------------------------------------

    def watch_and_apply(self) -> None:
        """
        Watch the settings file for modifications and apply changes automatically.

        This is the main loop used when the backend is run as a background
        service.  It applies the current settings on startup, then polls for
        file changes every second.
        """
        log.info("Watching %s for changes…", CONFIG_PATH)

        # Apply settings that exist at startup
        self.config = self.load_config()
        if self.config:
            self.apply_all_settings(self.config)
        else:
            log.info("No existing config found — waiting for settings file to appear")

        while True:
            try:
                if os.path.exists(CONFIG_PATH):
                    mtime = os.path.getmtime(CONFIG_PATH)

                    if self.last_mtime is None or mtime > self.last_mtime:
                        self.last_mtime = mtime
                        new_config = self.load_config()
                        if new_config != self.config:
                            log.info("Settings changed — applying updates…")
                            self.apply_all_settings(new_config)
                            self.config = new_config

                time.sleep(1)

            except KeyboardInterrupt:
                log.info("Shutting down settings backend")
                break
            except Exception as exc:
                log.error("Error in watch loop: %s", exc)
                time.sleep(5)


# ---------------------------------------------------------------------------
# Entry point (service / daemon mode)
# ---------------------------------------------------------------------------


def main() -> None:
    """Run the settings backend as a foreground service."""
    log_path = os.path.expanduser("~/.opengameos/settings_backend.log")
    os.makedirs(os.path.dirname(log_path), exist_ok=True)

    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
        handlers=[
            logging.FileHandler(log_path),
            logging.StreamHandler(),
        ],
    )

    backend = SettingsBackend()
    backend.watch_and_apply()


if __name__ == "__main__":
    main()
