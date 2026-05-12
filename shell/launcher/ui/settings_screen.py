"""
OpenGame OS — Settings Screen
Covers: display resolution, audio output, network, controller config,
cloud streaming toggle, and system info.

Navigation: Up/Down to move between items, Left/Right or A to change values,
            B / Escape to go back, Start / Enter to confirm.
"""

from __future__ import annotations

import json
import logging
import os
import subprocess
import threading
from typing import Any

import pygame
from core.settings_backend import SettingsBackend
from pygame.locals import (
    K_BACKSPACE,
    K_DOWN,
    K_ESCAPE,
    K_LEFT,
    K_RETURN,
    K_RIGHT,
    K_UP,
)

log = logging.getLogger("launcher.settings")

# ── XInput button indices (must match home_screen.py) ────────────────────────
BTN_A = 0
BTN_B = 1
BTN_UP = -1  # handled via hat
BTN_DOWN = -1
BTN_LB = 4
BTN_RB = 5
BTN_START = 7

AXIS_LY = 1
AXIS_DEAD = 0.4

# ── Settings config file ──────────────────────────────────────────────────────
CONFIG_PATH = os.path.expanduser("~/.opengameos/settings.json")

# ── Layout ────────────────────────────────────────────────────────────────────
PANEL_MARGIN = 80
ITEM_H = 58
SECTION_H = 38
HEADER_H = 90
LABEL_W = 360
VALUE_W = 400
SIDE_PAD = 40


def _run(cmd: list[str], capture: bool = True) -> str:
    """Run a shell command safely and return stripped stdout."""
    try:
        result = subprocess.run(cmd, capture_output=capture, text=True, timeout=5)
        return result.stdout.strip()
    except Exception:
        return ""


def _available_resolutions() -> list[str]:
    """Query xrandr (or fallback) for available display modes."""
    raw = _run(["xrandr"])
    modes: list[str] = []
    for line in raw.splitlines():
        parts = line.strip().split()
        if parts and "x" in parts[0] and parts[0][0].isdigit():
            mode = parts[0].split("+")[0]
            if mode not in modes:
                modes.append(mode)
    if not modes:
        modes = ["1920x1080", "2560x1440", "3840x2160", "1280x720", "1024x768"]
    return modes


def _audio_sinks() -> list[str]:
    """Return PulseAudio / PipeWire sink names."""
    raw = _run(["pactl", "list", "short", "sinks"])
    sinks: list[str] = []
    for line in raw.splitlines():
        parts = line.split()
        if len(parts) >= 2:
            sinks.append(parts[1])
    if not sinks:
        sinks = ["auto (system default)"]
    return sinks


def _network_interfaces() -> list[str]:
    """Return active network interface names from /sys/class/net."""
    try:
        ifaces = os.listdir("/sys/class/net")
        return [i for i in sorted(ifaces) if i != "lo"]
    except OSError:
        return ["eth0", "wlan0"]


# ── Setting item types ────────────────────────────────────────────────────────


class SettingItem:
    """Base class for a single settings row."""

    section = False

    def __init__(self, label: str, key: str):
        self.label = label
        self.key = key

    def get_display(self, config: dict) -> str:
        return str(config.get(self.key, ""))

    def next(self, config: dict):
        pass

    def prev(self, config: dict):
        pass

    def toggle(self, config: dict):
        self.next(config)


class SectionHeader(SettingItem):
    section = True

    def __init__(self, label: str):
        super().__init__(label, "__section__")


class CycleItem(SettingItem):
    """Cycles through a list of string options."""

    def __init__(self, label: str, key: str, options: list[str], default: str = ""):
        super().__init__(label, key)
        self.options = options
        self.default = default or (options[0] if options else "")

    def _idx(self, config: dict) -> int:
        val = config.get(self.key, self.default)
        try:
            return self.options.index(val)
        except ValueError:
            return 0

    def get_display(self, config: dict) -> str:
        return self.options[self._idx(config)]

    def next(self, config: dict):
        config[self.key] = self.options[(self._idx(config) + 1) % len(self.options)]

    def prev(self, config: dict):
        config[self.key] = self.options[(self._idx(config) - 1) % len(self.options)]


class ToggleItem(SettingItem):
    """On / Off toggle."""

    def __init__(self, label: str, key: str, default: bool = False):
        super().__init__(label, key)
        self.default = default

    def get_display(self, config: dict) -> str:
        return "On" if config.get(self.key, self.default) else "Off"

    def next(self, config: dict):
        config[self.key] = not config.get(self.key, self.default)

    def prev(self, config: dict):
        self.next(config)


class SliderItem(SettingItem):
    """Integer slider between min and max (step 1 by default)."""

    def __init__(
        self,
        label: str,
        key: str,
        lo: int,
        hi: int,
        step: int = 1,
        default: int = 0,
        unit: str = "",
    ):
        super().__init__(label, key)
        self.lo, self.hi, self.step = lo, hi, step
        self.default = default
        self.unit = unit

    def _val(self, config: dict) -> int:
        return int(config.get(self.key, self.default))

    def get_display(self, config: dict) -> str:
        return f"{self._val(config)}{self.unit}"

    def next(self, config: dict):
        config[self.key] = min(self.hi, self._val(config) + self.step)

    def prev(self, config: dict):
        config[self.key] = max(self.lo, self._val(config) - self.step)


class ActionItem(SettingItem):
    """Single-press action (button-like)."""

    def __init__(self, label: str, key: str, callback):
        super().__init__(label, key)
        self._cb = callback

    def get_display(self, config: dict) -> str:
        return "[ Press A ]"

    def toggle(self, config: dict):
        self._cb(config)


# ── Settings screen ───────────────────────────────────────────────────────────


class SettingsScreen:
    """
    Full-screen settings UI.
    Items are built once (with live data from the system) and rendered in a
    scrollable list.  Changes are written to ~/.opengameos/settings.json and
    applied immediately where possible.
    """

    def __init__(self, surface, fonts, state, palette: dict):
        self.surface = surface
        self.fonts = fonts
        self.state = state
        self.P = palette
        self._backend = SettingsBackend()

        self.config = self._load_config()
        self.items = self._build_items()

        # Skip section headers when computing selectable indices
        self._selectable = [i for i, it in enumerate(self.items) if not it.section]
        self._sel_pos = 0  # index into _selectable
        self.scroll_y = 0.0
        self.target_scroll = 0.0

        self._status_msg = ""
        self._status_timer = 0.0

        self._axis_y_dir = 0
        self._axis_y_accum = 0.0

        # ── Mouse hit-test cache ──
        self._item_rects: list = []  # list of (pygame.Rect, absolute_item_index)
        self._hover_idx = -1  # absolute item index under the cursor, or -1

    # ── Config persistence ────────────────────────────────────────────────────

    def _load_config(self) -> dict:
        if os.path.isfile(CONFIG_PATH):
            try:
                with open(CONFIG_PATH) as f:
                    return json.load(f)
            except Exception as e:
                log.warning("Settings load failed: %s", e)
        return {}

    def _save_config(self):
        os.makedirs(os.path.dirname(CONFIG_PATH), exist_ok=True)
        try:
            with open(CONFIG_PATH, "w") as f:
                json.dump(self.config, f, indent=2)
            log.info("Settings saved to %s", CONFIG_PATH)
            # Trigger backend to apply settings immediately
            self._apply_settings_to_backend()
        except Exception as e:
            log.error("Settings save failed: %s", e)

    def _apply_settings_to_backend(self):
        """Apply current settings to the system in a background thread (non-blocking)."""

        def _apply():
            try:
                self._backend.apply_all_settings(self.config)
                self._set_status("Settings applied ✓")
            except Exception as e:
                log.error("Backend apply failed: %s", e)
                self._set_status(f"Apply failed: {e}")

        threading.Thread(target=_apply, daemon=True).start()

    def _apply_immediate(self, item: SettingItem):
        """Fire instant system commands for latency-sensitive settings (volume, wifi)."""
        if not hasattr(item, "key"):
            return
        if item.key == "volume":
            vol = self.config.get("volume", 80)
            threading.Thread(
                target=lambda: self._backend.run_command(
                    ["pactl", "set-sink-volume", "@DEFAULT_SINK@", f"{vol}%"]
                ),
                daemon=True,
            ).start()
        elif item.key == "wifi_enabled":
            enabled = self.config.get("wifi_enabled", True)
            threading.Thread(
                target=lambda e=enabled: self._backend.run_command(
                    ["nmcli", "radio", "wifi", "on" if e else "off"]
                ),
                daemon=True,
            ).start()

    # ── Item builder ──────────────────────────────────────────────────────────

    def _build_items(self) -> list[SettingItem]:
        resolutions = _available_resolutions()
        sinks = _audio_sinks()
        ifaces = _network_interfaces()

        def apply_resolution(cfg):
            res = cfg.get("resolution", "1920x1080")
            rate = cfg.get("refresh_rate", "60")
            output = self._backend._get_xrandr_output()
            if output:
                ok = self._backend.run_command(
                    ["xrandr", "--output", output, "--mode", res, "--rate", rate]
                )
                self._set_status(
                    f"Resolution → {res}@{rate}Hz" if ok else "Resolution change failed"
                )
            else:
                self._set_status("No display output detected")

        def apply_audio_sink(cfg):
            sink = cfg.get("audio_sink", sinks[0] if sinks else "@DEFAULT_SINK@")
            ok = self._backend.run_command(["pactl", "set-default-sink", sink])
            self._set_status(f"Audio → {sink}" if ok else "Audio switch failed")

        def restart_moonlight(cfg):
            _run(["systemctl", "--user", "restart", "moonlight"])
            self._set_status("Moonlight restarted")

        def pair_bluetooth(cfg):
            _run(["bluetoothctl", "scan", "on"])
            self._set_status("Bluetooth scan started (see launcher log)")

        def factory_reset(cfg):
            import shutil

            shutil.rmtree(os.path.expanduser("~/.opengameos"), ignore_errors=True)
            self._set_status("Factory reset! Restart the launcher.")

        return [
            # ── Display ──────────────────────────────────────────────────────
            SectionHeader("Display"),
            CycleItem("Resolution", "resolution", resolutions, "1920x1080"),
            CycleItem(
                "Refresh Rate", "refresh_rate", ["60", "120", "144", "165", "240"], "60"
            ),
            ToggleItem("VSync", "vsync", True),
            ToggleItem("HDR", "hdr", False),
            CycleItem(
                "Colour Depth", "colour_depth", ["8-bit", "10-bit", "12-bit"], "8-bit"
            ),
            SliderItem("Brightness", "brightness", 10, 100, 5, 80, "%"),
            ActionItem("Apply Resolution", "apply_resolution", apply_resolution),
            # ── Audio ─────────────────────────────────────────────────────────
            SectionHeader("Audio"),
            CycleItem("Output Device", "audio_sink", sinks, sinks[0]),
            SliderItem("Master Volume", "volume", 0, 100, 5, 80, "%"),
            ToggleItem("Surround Sound", "surround", False),
            CycleItem(
                "Sample Rate", "sample_rate", ["44100", "48000", "96000"], "48000"
            ),
            ActionItem("Apply Audio", "apply_audio", apply_audio_sink),
            # ── Network ───────────────────────────────────────────────────────
            SectionHeader("Network"),
            CycleItem(
                "Interface", "net_iface", ifaces, ifaces[0] if ifaces else "eth0"
            ),
            ToggleItem("WiFi", "wifi_enabled", True),
            ToggleItem("Ethernet", "eth_enabled", True),
            ToggleItem("IPv6", "ipv6", False),
            CycleItem(
                "DNS",
                "dns",
                [
                    "Auto (DHCP)",
                    "1.1.1.1 (Cloudflare)",
                    "8.8.8.8 (Google)",
                    "9.9.9.9 (Quad9)",
                ],
                "Auto (DHCP)",
            ),
            # ── Controller ────────────────────────────────────────────────────
            SectionHeader("Controller"),
            ToggleItem("Enable Rumble", "rumble", True),
            SliderItem("Rumble Intensity", "rumble_strength", 0, 100, 10, 80, "%"),
            ToggleItem("Swap A/B (Nintendo layout)", "swap_ab", False),
            CycleItem(
                "Deadzone Preset",
                "deadzone",
                ["Small (0.15)", "Medium (0.25)", "Large (0.35)"],
                "Medium (0.25)",
            ),
            ActionItem("Pair Bluetooth Controller", "bt_pair", pair_bluetooth),
            # ── Cloud Streaming ───────────────────────────────────────────────
            SectionHeader("Cloud Streaming"),
            ToggleItem("Enable Streaming", "streaming_enabled", False),
            CycleItem(
                "Client",
                "stream_client",
                ["Moonlight", "Chiaki (PS Remote Play)", "Steam Remote Play"],
                "Moonlight",
            ),
            CycleItem(
                "Video Codec",
                "stream_codec",
                ["H.264", "HEVC (H.265)", "AV1"],
                "HEVC (H.265)",
            ),
            SliderItem("Bitrate (Mbps)", "stream_bitrate", 5, 150, 5, 30, " Mbps"),
            CycleItem(
                "Stream Resolution",
                "stream_resolution",
                ["720p", "1080p", "1440p", "4K"],
                "1080p",
            ),
            SliderItem("Frame Rate Limit", "stream_fps", 30, 120, 30, 60, " fps"),
            ActionItem("Restart Streaming Client", "restart_stream", restart_moonlight),
            # ── System ────────────────────────────────────────────────────────
            SectionHeader("System"),
            CycleItem(
                "CPU Governor",
                "cpu_governor",
                ["performance", "powersave", "schedutil", "ondemand"],
                "performance",
            ),
            CycleItem(
                "GPU Power Profile", "gpu_profile", ["auto", "high", "low"], "auto"
            ),
            ToggleItem("Auto-update Games", "auto_update", False),
            ToggleItem("Crash Reporting", "crash_report", True),
            ActionItem("Factory Reset", "factory_reset", factory_reset),
        ]

    # ── Status helper ─────────────────────────────────────────────────────────

    def _set_status(self, msg: str, duration: float = 3.0):
        self._status_msg = msg
        self._status_timer = duration

    # ── Selectable navigation ─────────────────────────────────────────────────

    @property
    def _selected_item_index(self) -> int:
        """Absolute index into self.items for the currently focused item."""
        return self._selectable[self._sel_pos]

    def _move(self, delta: int):
        self._sel_pos = max(0, min(len(self._selectable) - 1, self._sel_pos + delta))
        self._scroll_to_selected()

    def _scroll_to_selected(self):
        H = self.surface.get_height()
        idx = self._selected_item_index
        # Approximate y of selected item
        y = HEADER_H + self._item_y(idx) - int(self.scroll_y)
        bot = H - 60
        if y < HEADER_H + 10:
            self.target_scroll = max(0, self.target_scroll - (HEADER_H + 10 - y))
        elif y + ITEM_H > bot:
            self.target_scroll += (y + ITEM_H - bot) + 10

    def _item_y(self, idx: int) -> int:
        """Cumulative y offset of item[idx] within the scroll area."""
        y = 0
        for i, it in enumerate(self.items):
            if i == idx:
                return y
            y += SECTION_H if it.section else ITEM_H
        return y

    # ── Input ─────────────────────────────────────────────────────────────────

    def handle_keydown(self, event):
        key = event.key
        if key == K_UP:
            self._move(-1)
        elif key == K_DOWN:
            self._move(1)
        elif key == K_LEFT:
            item = self.items[self._selected_item_index]
            item.prev(self.config)
            self._apply_immediate(item)
            self._save_config()
        elif key == K_RIGHT:
            item = self.items[self._selected_item_index]
            item.next(self.config)
            self._apply_immediate(item)
            self._save_config()
        elif key == K_RETURN:
            item = self.items[self._selected_item_index]
            item.toggle(self.config)
            self._apply_immediate(item)
            self._save_config()
        elif key == K_ESCAPE:
            self.state.current_screen = self.state.SCREEN_HOME

    def handle_button(self, event):
        btn = event.button
        if btn == BTN_A:
            item = self.items[self._selected_item_index]
            item.toggle(self.config)
            self._apply_immediate(item)
            self._save_config()
        elif btn == BTN_B:
            self.state.current_screen = self.state.SCREEN_HOME
        elif btn == BTN_LB:
            item = self.items[self._selected_item_index]
            item.prev(self.config)
            self._apply_immediate(item)
            self._save_config()
        elif btn == BTN_RB:
            item = self.items[self._selected_item_index]
            item.next(self.config)
            self._apply_immediate(item)
            self._save_config()

    def handle_button_up(self, event):
        pass

    def handle_axis(self, event):
        if event.axis == AXIS_LY:
            val = event.value
            self._axis_y_dir = 0 if abs(val) < AXIS_DEAD else (1 if val > 0 else -1)
            if self._axis_y_dir != 0:
                self._move(self._axis_y_dir)
                self._axis_y_accum = 0.35

    def handle_hat(self, event):
        hx, hy = event.value
        if hy != 0:
            self._move(-hy)
        if hx != 0:
            item = self.items[self._selected_item_index]
            if hx > 0:
                item.next(self.config)
            else:
                item.prev(self.config)
            self._apply_immediate(item)
            self._save_config()

    # ── Mouse handlers ────────────────────────────────────────────────────────────

    def handle_mouse_motion(self, x: int, y: int):
        """Hover: find which settings item the cursor is over."""
        for rect, i in self._item_rects:
            if rect.collidepoint(x, y):
                self._hover_idx = i
                return
        self._hover_idx = -1

    def handle_mouse_button(self, button: int, x: int, y: int):
        """Click: first click selects; second click on the same item activates it."""
        if button == 1:
            for rect, i in self._item_rects:
                if rect.collidepoint(x, y):
                    if i in self._selectable:
                        sel_pos = self._selectable.index(i)
                        if self._sel_pos == sel_pos:
                            # Already focused — activate
                            item = self.items[i]
                            item.toggle(self.config)
                            self._apply_immediate(item)
                            self._save_config()
                        else:
                            self._sel_pos = sel_pos
                            self._scroll_to_selected()
                    return

    def handle_mouse_wheel(self, dy: int):
        """Scroll the settings list (dy > 0 = scroll up)."""
        self.target_scroll = max(0.0, self.target_scroll - dy * 30)

    # ── Update ────────────────────────────────────────────────────────────────

    def update(self, dt: float):
        diff = self.target_scroll - self.scroll_y
        self.scroll_y += diff * min(1.0, dt * 12.0)

        if self._axis_y_dir != 0:
            self._axis_y_accum -= dt
            if self._axis_y_accum <= 0:
                self._move(self._axis_y_dir)
                self._axis_y_accum = 0.12

        if self._status_timer > 0:
            self._status_timer -= dt

    # ── Draw ──────────────────────────────────────────────────────────────────

    def draw(self):
        W, H = self.surface.get_size()
        self.surface.fill(self.P["bg"])

        self._draw_header(W)

        # Clipped scroll area
        clip = pygame.Rect(0, HEADER_H, W, H - HEADER_H - 50)
        self.surface.set_clip(clip)

        panel_x = PANEL_MARGIN
        panel_w = W - 2 * PANEL_MARGIN
        y = HEADER_H + SIDE_PAD - int(self.scroll_y)

        self._item_rects = []
        for i, item in enumerate(self.items):
            selected = i == self._selected_item_index

            if item.section:
                self._draw_section(item.label, panel_x, y, panel_w)
                y += SECTION_H
            else:
                self._draw_item(item, selected, panel_x, y, panel_w)
                item_rect = pygame.Rect(panel_x, y + 2, panel_w, ITEM_H - 4)
                self._item_rects.append((item_rect, i))
                # Subtle hover highlight (distinct from the accent selected border)
                if i == self._hover_idx and not selected:
                    pygame.draw.rect(
                        self.surface,
                        (200, 200, 220),
                        item_rect,
                        width=1,
                        border_radius=8,
                    )
                y += ITEM_H

        self.surface.set_clip(None)
        self._draw_footer(W, H)
        if self._status_timer > 0:
            self._draw_status(W, H)

    # ── Sub-draw helpers ──────────────────────────────────────────────────────

    def _draw_header(self, W: int):
        surf = pygame.Surface((W, HEADER_H), pygame.SRCALPHA)
        surf.fill((8, 8, 18, 230))
        self.surface.blit(surf, (0, 0))

        title = self.fonts["title"].render("Settings", True, self.P["text"])
        self.surface.blit(title, (PANEL_MARGIN, (HEADER_H - title.get_height()) // 2))

        pygame.draw.line(
            self.surface, self.P["accent_dim"], (0, HEADER_H - 1), (W, HEADER_H - 1), 1
        )

    def _draw_section(self, label: str, x: int, y: int, w: int):
        t = self.fonts["small"].render(label.upper(), True, self.P["accent"])
        self.surface.blit(t, (x, y + (SECTION_H - t.get_height()) // 2))
        pygame.draw.line(
            self.surface,
            self.P["accent_dim"],
            (x + t.get_width() + 10, y + SECTION_H // 2),
            (x + w, y + SECTION_H // 2),
            1,
        )

    def _draw_item(self, item: SettingItem, selected: bool, x: int, y: int, w: int):
        r = pygame.Rect(x, y + 2, w, ITEM_H - 4)

        bg = self.P["card_hover"] if selected else self.P["card_bg"]
        pygame.draw.rect(self.surface, bg, r, border_radius=8)
        if selected:
            pygame.draw.rect(
                self.surface, self.P["accent"], r, width=2, border_radius=8
            )

        # Label
        lc = self.P["text"] if selected else self.P["text_dim"]
        lsf = self.fonts["body"].render(item.label, True, lc)
        self.surface.blit(
            lsf, (r.x + SIDE_PAD, r.y + (r.height - lsf.get_height()) // 2)
        )

        # Value (right-aligned)
        val = item.get_display(self.config)
        vsf = self.fonts["body"].render(
            val, True, self.P["accent"] if selected else self.P["text_dim"]
        )
        vx = r.right - SIDE_PAD - vsf.get_width()
        self.surface.blit(vsf, (vx, r.y + (r.height - vsf.get_height()) // 2))

        # Navigation arrows when selected
        if selected:
            arr = self.fonts["body"].render("◀  ▶", True, self.P["text_dim"])
            ax = vx - arr.get_width() - 12
            self.surface.blit(arr, (ax, r.y + (r.height - arr.get_height()) // 2))

    def _draw_footer(self, W: int, H: int):
        hints = [
            ("↑↓", "Navigate"),
            ("←→", "Change"),
            ("A", "Toggle"),
            ("B / Esc", "Back"),
        ]
        surf = pygame.Surface((W, 50), pygame.SRCALPHA)
        surf.fill((8, 8, 18, 200))
        self.surface.blit(surf, (0, H - 50))
        cx = PANEL_MARGIN
        for key, label in hints:
            ks = self.fonts["tiny"].render(key, True, self.P["accent"])
            ss = self.fonts["tiny"].render(" → ", True, self.P["text_dim"])
            ls = self.fonts["tiny"].render(label, True, self.P["text_dim"])
            y = H - 50 + (50 - ks.get_height()) // 2
            self.surface.blit(ks, (cx, y))
            cx += ks.get_width()
            self.surface.blit(ss, (cx, y))
            cx += ss.get_width()
            self.surface.blit(ls, (cx, y))
            cx += ls.get_width() + 30

    def _draw_status(self, W: int, H: int):
        alpha = min(1.0, self._status_timer) * 210
        surf = pygame.Surface((W, 40), pygame.SRCALPHA)
        surf.fill((20, 60, 20, int(alpha)))
        sy = H - 50 - 40 - 6
        self.surface.blit(surf, (0, sy))
        t = self.fonts["small"].render(self._status_msg, True, self.P["text"])
        self.surface.blit(
            t, (W // 2 - t.get_width() // 2, sy + (40 - t.get_height()) // 2)
        )
