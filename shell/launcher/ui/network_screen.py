"""
OpenGame OS — Network Settings Screen
Production-quality WiFi manager using nmcli.

Layout (1366×768 reference):
  ┌─────────────────────────────────────────────────────────┐
  │  ← Back    Network Settings              [R] Rescan      │  60px header
  ├─────────────────────────────────────────────────────────┤
  │  🔌 Ethernet: Connected  |  📶 WiFi: Home              │  50px status bar
  ├─────────────────────────────────────────────────────────┤
  │  AVAILABLE NETWORKS                    [Scanning... ◌]  │  40px section
  │ ┌─────────────────────────────────────────────────────┐ │
  │ │ 🔒  HomeNetwork          ▂▄▆█  98%  ✓ Connected    │ │  62px per row
  │ │ ...                                                 │ │
  │ └─────────────────────────────────────────────────────┘ │
  │  [F] Forget  [D] Disconnect          Enter → Connect    │  54px footer
  └─────────────────────────────────────────────────────────┘
"""

from __future__ import annotations

import glob
import logging
import os
import subprocess
import threading
import time
from typing import Dict, List, Optional, Set, Tuple

import pygame

log = logging.getLogger("launcher.network_screen")

# ── Layout constants ──────────────────────────────────────────────────────────
HEADER_H = 60  # top header bar height
STATUS_H = 50  # connection status bar height
SECTION_H = 40  # "Available Networks" label row height
FOOTER_H = 54  # bottom action bar height
ROW_H = 62  # height of each network list row
PANEL_MX = 60  # horizontal margin for the list panel
SIDE_PAD = 18  # inner padding inside rows / buttons

# ── Controller button indices (SDL2 / XInput) ─────────────────────────────────
BTN_A = 0  # confirm / connect
BTN_B = 1  # back / cancel
BTN_X = 2  # forget
BTN_Y = 3  # rescan
BTN_LB = 4  # disconnect

AXIS_LY = 1
AXIS_DEAD = 0.40

# ── Scanning spinner ──────────────────────────────────────────────────────────
_SPIN_FRAMES = ["◐", "◓", "◑", "◒"]
_SPIN_HZ = 8.0  # frames per second


# ─────────────────────────────────────────────────────────────────────────────
#  Module-level drawing helper
# ─────────────────────────────────────────────────────────────────────────────


def _draw_signal_bars(surface: pygame.Surface, x: int, y: int, signal_pct: int) -> None:
    """
    Draw 4 signal-strength bars at pixel position (x, y).
    The baseline (bottom of all bars) is at y+18.
    Bar heights: 6, 10, 14, 18 px.  Width: 5 px.  Gap: 2 px.
    """
    bars = (
        1 if signal_pct < 26 else 2 if signal_pct < 51 else 3 if signal_pct < 76 else 4
    )
    bar_color = (
        (239, 68, 68)
        if bars == 1
        # red   – very weak
        else (234, 179, 8)
        if bars == 2
        # amber – weak
        else (99, 102, 241)
        if bars == 3
        # indigo – good
        else (34, 197, 94)  # green  – excellent
    )
    dim_color = (40, 40, 60)
    for i in range(4):
        h = 6 + i * 4  # 6, 10, 14, 18
        bx = x + i * 7  # 5px bar + 2px gap
        by = y + 18 - h  # all bars share same bottom edge
        c = bar_color if i < bars else dim_color
        pygame.draw.rect(surface, c, (bx, by, 5, h), border_radius=1)


# ─────────────────────────────────────────────────────────────────────────────
#  nmcli helpers  (all blocking – call from background threads only)
# ─────────────────────────────────────────────────────────────────────────────


def _nmcli_rescan() -> None:
    """Trigger a fresh wifi scan (best-effort; errors are silently ignored)."""
    try:
        subprocess.run(
            ["nmcli", "dev", "wifi", "rescan"], timeout=5, capture_output=True
        )
    except Exception:
        pass


def _nmcli_wifi_list() -> List[Dict]:
    """
    Return a deduplicated, signal-sorted list of visible WiFi networks.
    Each entry: {ssid, signal, secured, connected}
    """
    try:
        result = subprocess.run(
            [
                "nmcli",
                "-t",
                "-f",
                "SSID,SIGNAL,SECURITY,ACTIVE,IN-USE",
                "dev",
                "wifi",
                "list",
            ],
            capture_output=True,
            text=True,
            timeout=10,
        )
        networks: Dict[str, Dict] = {}  # ssid -> best entry
        if result.returncode == 0:
            for line in result.stdout.strip().splitlines():
                if not line:
                    continue
                # SSID may contain ":" — split from right to isolate fixed fields.
                # Field order: SSID : SIGNAL : SECURITY : ACTIVE : IN-USE
                parts = line.rsplit(":", 4)
                if len(parts) < 5:
                    continue
                ssid = parts[0].strip()
                sig_raw = parts[1].strip()
                security = parts[2].strip()
                active = parts[3].strip().lower()
                in_use = parts[4].strip()

                if not ssid:  # skip hidden networks
                    continue

                try:
                    signal = int(sig_raw)
                except ValueError:
                    signal = 0

                connected = (active == "yes") or (in_use == "*")

                # Keep the entry with the highest signal for duplicate SSIDs
                if ssid not in networks or signal > networks[ssid]["signal"]:
                    networks[ssid] = {
                        "ssid": ssid,
                        "signal": signal,
                        "secured": bool(security),
                        "connected": connected,
                    }

        result_list = sorted(networks.values(), key=lambda n: n["signal"], reverse=True)
        return result_list

    except Exception as e:
        log.warning("nmcli wifi list failed: %s", e)
        return []


def _nmcli_saved_ssids() -> Set[str]:
    """Return the set of SSIDs that have saved connection profiles."""
    try:
        result = subprocess.run(
            ["nmcli", "-t", "-f", "NAME,TYPE", "connection", "show"],
            capture_output=True,
            text=True,
            timeout=5,
        )
        saved: Set[str] = set()
        if result.returncode == 0:
            for line in result.stdout.strip().splitlines():
                if "802-11-wireless" not in line:
                    continue
                # NAME may contain ":" — split from right on known TYPE suffix
                parts = line.rsplit(":", 1)
                if len(parts) == 2:
                    saved.add(parts[0].strip())
        return saved
    except Exception as e:
        log.warning("nmcli saved connections failed: %s", e)
        return set()


def _nmcli_active_wifi_ssid() -> Optional[str]:
    """Return the SSID of the currently connected WiFi network, or None."""
    try:
        result = subprocess.run(
            ["nmcli", "-t", "-f", "ACTIVE,SSID", "dev", "wifi"],
            capture_output=True,
            text=True,
            timeout=5,
        )
        if result.returncode == 0:
            for line in result.stdout.strip().splitlines():
                parts = line.split(":", 1)
                if len(parts) == 2 and parts[0].strip().lower() == "yes":
                    return parts[1].strip() or None
    except Exception as e:
        log.warning("nmcli active wifi query failed: %s", e)
    return None


def _ethernet_connected() -> bool:
    """Return True if any ethernet/enp interface reports operstate=up."""
    patterns = ["/sys/class/net/eth*", "/sys/class/net/en*"]
    for pat in patterns:
        for path in glob.glob(pat):
            state_path = os.path.join(path, "operstate")
            try:
                with open(state_path) as f:
                    if f.read().strip() == "up":
                        return True
            except OSError:
                pass
    return False


def _wifi_interface() -> str:
    """Detect the primary wireless interface name (default: wlan0)."""
    for pat in ["/sys/class/net/wlan*", "/sys/class/net/wlp*"]:
        matches = glob.glob(pat)
        if matches:
            return os.path.basename(sorted(matches)[0])
    return "wlan0"


# ─────────────────────────────────────────────────────────────────────────────
#  NetworkScreen
# ─────────────────────────────────────────────────────────────────────────────


class NetworkScreen:
    """
    Full-featured WiFi manager screen.

    All nmcli commands run in daemon threads; shared state is guarded by
    self._lock.  The draw() method snapshots state at the start so it never
    holds the lock while rendering.
    """

    # ── Timing constants ──────────────────────────────────────────────────────
    _SCAN_INTERVAL = 30.0  # seconds between auto-rescans
    _STATUS_INTERVAL = 5.0  # seconds between passive status refreshes

    # ─────────────────────────────────────────────────────────────────────────
    def __init__(
        self, surface: pygame.Surface, fonts: dict, state, palette: dict
    ) -> None:
        self.surface = surface
        self.fonts = fonts
        self.state = state
        self.P = palette

        self.W, self.H = surface.get_size()

        # ── Shared network state (guarded by _lock) ───────────────────────────
        self._lock = threading.Lock()
        self._networks: List[Dict] = []
        self._saved: Set[str] = set()
        self._connected: Optional[str] = None  # active WiFi SSID
        self._eth_ok: bool = False
        self._scanning: bool = False
        self._connecting: bool = False
        self._disconnecting: bool = False
        self._forgetting: bool = False
        self._status_msg: str = ""
        self._status_timer: float = 0.0

        # ── Timing ────────────────────────────────────────────────────────────
        self._last_scan: float = 0.0
        self._last_status: float = 0.0
        self._status_refreshing: bool = False

        # ── List selection / scrolling ────────────────────────────────────────
        self.selected_index = 0
        self.hovered_index = -1
        self.scroll_offset = 0  # in rows
        self._scroll_y = 0.0  # smooth pixel offset (rendered)
        self._target_scroll = 0.0  # desired pixel offset

        # ── Axis-repeat ───────────────────────────────────────────────────────
        self._axis_y_dir = 0
        self._axis_y_accum = 0.0

        # ── Password dialog state ─────────────────────────────────────────────
        self.show_dialog = False
        self._dialog_ssid = ""
        self._password = ""
        self._show_pw = False  # eye-toggle
        self._cursor_vis = True
        self._cursor_timer = 0.0

        # ── Cached click-rects (populated by draw()) ──────────────────────────
        self._btn_back_rect: Optional[pygame.Rect] = None
        self._btn_rescan_rect: Optional[pygame.Rect] = None
        self._btn_forget_rect: Optional[pygame.Rect] = None
        self._btn_disconnect_rect: Optional[pygame.Rect] = None
        self._row_rects: List[Tuple[pygame.Rect, int]] = []
        self._dialog_rect: Optional[pygame.Rect] = None
        self._input_rect: Optional[pygame.Rect] = None
        self._btn_connect_rect: Optional[pygame.Rect] = None
        self._btn_cancel_rect: Optional[pygame.Rect] = None
        self._btn_eye_rect: Optional[pygame.Rect] = None

        # ── Kick off initial data fetch ───────────────────────────────────────
        self._start_scan()
        self._refresh_status()

    # ─────────────────────────────────────────────────────────────────────────
    #  Background worker launchers
    # ─────────────────────────────────────────────────────────────────────────

    def _start_scan(self) -> None:
        """Start a background WiFi scan (no-op if one is already running)."""
        with self._lock:
            if self._scanning:
                return
            self._scanning = True
        self._last_scan = time.time()
        threading.Thread(target=self._scan_worker, daemon=True).start()

    def _scan_worker(self) -> None:
        try:
            _nmcli_rescan()
            networks = _nmcli_wifi_list()
            saved = _nmcli_saved_ssids()
            connected = next((n["ssid"] for n in networks if n["connected"]), None)
            with self._lock:
                self._networks = networks
                self._saved = saved
                self._connected = connected
                # Keep selection in bounds
                if self.selected_index >= len(networks):
                    self.selected_index = max(0, len(networks) - 1)
        except Exception as e:
            log.exception("Scan worker error: %s", e)
        finally:
            with self._lock:
                self._scanning = False

    def _refresh_status(self) -> None:
        """Lightweight status refresh (ethernet + current WiFi SSID)."""
        with self._lock:
            if self._status_refreshing:
                return
            self._status_refreshing = True
        self._last_status = time.time()
        threading.Thread(target=self._status_worker, daemon=True).start()

    def _status_worker(self) -> None:
        try:
            eth = _ethernet_connected()
            ssid = _nmcli_active_wifi_ssid()
            with self._lock:
                self._eth_ok = eth
                self._connected = ssid
        except Exception as e:
            log.warning("Status worker error: %s", e)
        finally:
            with self._lock:
                self._status_refreshing = False

    # ─────────────────────────────────────────────────────────────────────────
    #  Action workers
    # ─────────────────────────────────────────────────────────────────────────

    def _connect_worker(self, ssid: str, password: str, use_saved: bool) -> None:
        try:
            if use_saved and not password:
                result = subprocess.run(
                    ["nmcli", "con", "up", ssid], timeout=30, capture_output=True
                )
            else:
                cmd = ["nmcli", "dev", "wifi", "connect", ssid]
                if password:
                    cmd += ["password", password]
                result = subprocess.run(cmd, timeout=30, capture_output=True)

            if result.returncode == 0:
                self._set_status(f"Connected to {ssid!r}  ✓")
                self._refresh_status()
                self._start_scan()
            else:
                err = (
                    (result.stderr or result.stdout or b"")
                    .decode(errors="replace")
                    .strip()
                )
                short_err = (err[:70] + "…") if len(err) > 70 else err
                self._set_status(f"Connection failed: {short_err}", duration=5.0)
        except subprocess.TimeoutExpired:
            self._set_status("Connection timed out", duration=5.0)
        except Exception as e:
            self._set_status(f"Error: {e}", duration=5.0)
        finally:
            with self._lock:
                self._connecting = False

    def _disconnect_worker(self) -> None:
        try:
            iface = _wifi_interface()
            result = subprocess.run(
                ["nmcli", "dev", "disconnect", iface], timeout=10, capture_output=True
            )
            if result.returncode == 0:
                self._set_status("WiFi disconnected")
            else:
                self._set_status("Disconnect failed")
            self._refresh_status()
            self._start_scan()
        except Exception as e:
            self._set_status(f"Error: {e}", duration=5.0)
        finally:
            with self._lock:
                self._disconnecting = False

    def _forget_worker(self, ssid: str) -> None:
        try:
            result = subprocess.run(
                ["nmcli", "connection", "delete", ssid], timeout=10, capture_output=True
            )
            if result.returncode == 0:
                self._set_status(f"Forgot {ssid!r}")
            else:
                self._set_status("Forget failed")
            self._refresh_status()
            self._start_scan()
        except Exception as e:
            self._set_status(f"Error: {e}", duration=5.0)
        finally:
            with self._lock:
                self._forgetting = False

    # ─────────────────────────────────────────────────────────────────────────
    #  Status toast helpers
    # ─────────────────────────────────────────────────────────────────────────

    def _set_status(self, msg: str, duration: float = 3.0) -> None:
        with self._lock:
            self._status_msg = msg
            self._status_timer = duration
        log.info("NetworkScreen: %s", msg)

    # ─────────────────────────────────────────────────────────────────────────
    #  High-level actions  (called from main thread)
    # ─────────────────────────────────────────────────────────────────────────

    def _activate_selected(self) -> None:
        """Connect to / activate the currently selected network row."""
        with self._lock:
            nets = list(self._networks)
            idx = self.selected_index
            saved = set(self._saved)
            conn = self._connected

        if not nets or idx >= len(nets):
            return

        net = nets[idx]
        ssid = net["ssid"]

        if ssid == conn:
            self._set_status(f"Already connected to {ssid!r}")
            return

        if ssid in saved:
            self._do_connect(ssid, "", use_saved=True)
        elif net["secured"]:
            # Show password dialog
            self._dialog_ssid = ssid
            self._password = ""
            self._show_pw = False
            self.show_dialog = True
        else:
            self._do_connect(ssid, "", use_saved=False)

    def _do_connect(self, ssid: str, password: str, use_saved: bool) -> None:
        with self._lock:
            if self._connecting:
                return
            self._connecting = True
        self._set_status(f"Connecting to {ssid!r}…")
        threading.Thread(
            target=self._connect_worker,
            args=(ssid, password, use_saved),
            daemon=True,
        ).start()

    def _do_disconnect(self) -> None:
        with self._lock:
            if self._disconnecting or not self._connected:
                return
            self._disconnecting = True
        self._set_status("Disconnecting…")
        threading.Thread(target=self._disconnect_worker, daemon=True).start()

    def _do_forget(self) -> None:
        with self._lock:
            nets = list(self._networks)
            idx = self.selected_index
            saved = set(self._saved)
            forgetting = self._forgetting

        if forgetting or not nets or idx >= len(nets):
            return

        ssid = nets[idx]["ssid"]
        if ssid not in saved:
            self._set_status(f"{ssid!r} is not a saved network")
            return

        with self._lock:
            self._forgetting = True
        self._set_status(f"Forgetting {ssid!r}…")
        threading.Thread(target=self._forget_worker, args=(ssid,), daemon=True).start()

    def _confirm_dialog(self) -> None:
        """Submit the password dialog and start connecting."""
        ssid = self._dialog_ssid
        pw = self._password
        self.show_dialog = False
        self._password = ""
        self._do_connect(ssid, pw, use_saved=False)

    def _close_dialog(self) -> None:
        self.show_dialog = False
        self._password = ""

    # ─────────────────────────────────────────────────────────────────────────
    #  Scroll helpers
    # ─────────────────────────────────────────────────────────────────────────

    def _list_top(self) -> int:
        return HEADER_H + STATUS_H + SECTION_H

    def _list_height(self) -> int:
        return self.H - self._list_top() - FOOTER_H

    def _max_visible(self) -> int:
        return max(1, self._list_height() // ROW_H)

    def _clamp_scroll(self, n: int) -> None:
        mv = self._max_visible()
        self.scroll_offset = max(0, min(self.scroll_offset, max(0, n - mv)))

    def _scroll_to_selected(self, n: int) -> None:
        mv = self._max_visible()
        if self.selected_index < self.scroll_offset:
            self.scroll_offset = self.selected_index
        elif self.selected_index >= self.scroll_offset + mv:
            self.scroll_offset = self.selected_index - mv + 1
        self._clamp_scroll(n)
        self._target_scroll = float(self.scroll_offset * ROW_H)

    def _move_selection(self, delta: int) -> None:
        with self._lock:
            n = len(self._networks)
        if n == 0:
            return
        self.selected_index = max(0, min(n - 1, self.selected_index + delta))
        self._scroll_to_selected(n)

    # ─────────────────────────────────────────────────────────────────────────
    #  Input handlers
    # ─────────────────────────────────────────────────────────────────────────

    def handle_keydown(self, event: pygame.event.Event) -> None:
        key = event.key

        if self.show_dialog:
            self._dialog_keydown(event)
            return

        if key == pygame.K_UP:
            self._move_selection(-1)
        elif key == pygame.K_DOWN:
            self._move_selection(1)
        elif key == pygame.K_PAGEUP:
            self._move_selection(-self._max_visible())
        elif key == pygame.K_PAGEDOWN:
            self._move_selection(self._max_visible())
        elif key in (pygame.K_RETURN, pygame.K_SPACE):
            self._activate_selected()
        elif key == pygame.K_r:
            self._start_scan()
        elif key == pygame.K_f:
            self._do_forget()
        elif key == pygame.K_d:
            self._do_disconnect()
        elif key == pygame.K_ESCAPE:
            self.state.current_screen = self.state.SCREEN_HOME

    def _dialog_keydown(self, event: pygame.event.Event) -> None:
        key = event.key
        if key == pygame.K_RETURN:
            self._confirm_dialog()
        elif key == pygame.K_ESCAPE:
            self._close_dialog()
        elif key == pygame.K_BACKSPACE:
            self._password = self._password[:-1]
        elif event.unicode and event.unicode.isprintable():
            if len(self._password) < 63:  # WPA2-PSK max 63 printable chars
                self._password += event.unicode

    def handle_button(self, event: pygame.event.Event) -> None:
        btn = event.button

        if self.show_dialog:
            if btn == BTN_A:
                self._confirm_dialog()
            elif btn == BTN_B:
                self._close_dialog()
            return

        if btn == BTN_A:
            self._activate_selected()
        elif btn == BTN_B:
            self.state.current_screen = self.state.SCREEN_HOME
        elif btn == BTN_Y:
            self._start_scan()
        elif btn == BTN_X:
            self._do_forget()
        elif btn == BTN_LB:
            self._do_disconnect()

    def handle_button_up(self, event: pygame.event.Event) -> None:
        pass  # no state needed for button-up on this screen

    def handle_axis(self, event: pygame.event.Event) -> None:
        if event.axis == AXIS_LY:
            val = event.value
            new_dir = 0 if abs(val) < AXIS_DEAD else (1 if val > 0 else -1)
            if new_dir != 0 and self._axis_y_dir == 0:
                # Immediate move on first press
                self._move_selection(new_dir)
                self._axis_y_accum = 0.35
            self._axis_y_dir = new_dir

    def handle_hat(self, event: pygame.event.Event) -> None:
        _, hy = event.value
        if hy == 1:
            self._move_selection(-1)
        elif hy == -1:
            self._move_selection(1)

    # ── Mouse ─────────────────────────────────────────────────────────────────

    def handle_mouse_motion(self, x: int, y: int) -> None:
        """Update hovered row index from mouse position."""
        self.hovered_index = -1
        for rect, idx in self._row_rects:
            if rect.collidepoint(x, y):
                self.hovered_index = idx
                break

    def handle_mouse_button(self, button: int, x: int, y: int) -> None:
        """Handle mouse clicks.  button=1 is left-click."""
        if button != 1:
            return

        # ── Password dialog ────────────────────────────────────────────────────
        if self.show_dialog:
            if self._btn_cancel_rect and self._btn_cancel_rect.collidepoint(x, y):
                self._close_dialog()
                return
            if self._btn_connect_rect and self._btn_connect_rect.collidepoint(x, y):
                self._confirm_dialog()
                return
            if self._btn_eye_rect and self._btn_eye_rect.collidepoint(x, y):
                self._show_pw = not self._show_pw
                return
            if self._input_rect and self._input_rect.collidepoint(x, y):
                return  # keep focus; clicking inside field does nothing extra
            # Click outside dialog → close
            if self._dialog_rect and not self._dialog_rect.collidepoint(x, y):
                self._close_dialog()
            return

        # ── Header buttons ─────────────────────────────────────────────────────
        if self._btn_back_rect and self._btn_back_rect.collidepoint(x, y):
            self.state.current_screen = self.state.SCREEN_HOME
            return
        if self._btn_rescan_rect and self._btn_rescan_rect.collidepoint(x, y):
            self._start_scan()
            return

        # ── Footer buttons ─────────────────────────────────────────────────────
        if self._btn_forget_rect and self._btn_forget_rect.collidepoint(x, y):
            self._do_forget()
            return
        if self._btn_disconnect_rect and self._btn_disconnect_rect.collidepoint(x, y):
            self._do_disconnect()
            return

        # ── Network list rows ──────────────────────────────────────────────────
        for rect, idx in self._row_rects:
            if rect.collidepoint(x, y):
                if self.selected_index == idx:
                    # Second click (or click-on-already-selected) → activate
                    self._activate_selected()
                else:
                    self.selected_index = idx
                return

    def handle_mouse_wheel(self, dy: int) -> None:
        """Scroll the network list.  dy > 0 = scroll up (show earlier entries)."""
        with self._lock:
            n = len(self._networks)
        mv = self._max_visible()
        self.scroll_offset = max(0, min(max(0, n - mv), self.scroll_offset - dy))
        self._target_scroll = float(self.scroll_offset * ROW_H)

    # ─────────────────────────────────────────────────────────────────────────
    #  Update
    # ─────────────────────────────────────────────────────────────────────────

    def update(self, dt: float) -> None:
        now = time.time()

        # Auto-rescan
        if now - self._last_scan > self._SCAN_INTERVAL:
            with self._lock:
                scanning = self._scanning
            if not scanning:
                self._start_scan()

        # Passive status refresh
        if now - self._last_status > self._STATUS_INTERVAL:
            with self._lock:
                refreshing = self._status_refreshing
            if not refreshing:
                self._refresh_status()

        # Smooth scroll lerp
        diff = self._target_scroll - self._scroll_y
        self._scroll_y += diff * min(1.0, dt * 14.0)

        # Status toast fade
        with self._lock:
            if self._status_timer > 0:
                self._status_timer = max(0.0, self._status_timer - dt)

        # Password cursor blink
        self._cursor_timer += dt
        if self._cursor_timer >= 0.5:
            self._cursor_timer = 0.0
            self._cursor_vis = not self._cursor_vis

        # Axis repeat
        if self._axis_y_dir != 0:
            self._axis_y_accum -= dt
            if self._axis_y_accum <= 0:
                self._move_selection(self._axis_y_dir)
                self._axis_y_accum = 0.12

    # ─────────────────────────────────────────────────────────────────────────
    #  Draw  (entry point)
    # ─────────────────────────────────────────────────────────────────────────

    def draw(self) -> None:
        w, h = self.surface.get_size()
        self.W, self.H = w, h

        # ── Snapshot shared state (hold lock only briefly) ────────────────────
        with self._lock:
            networks = list(self._networks)
            saved = set(self._saved)
            connected = self._connected
            eth_ok = self._eth_ok
            scanning = self._scanning
            disconnecting = self._disconnecting
            forgetting = self._forgetting
            status_msg = self._status_msg
            status_timer = self._status_timer

        # ── Reset per-frame click rects ───────────────────────────────────────
        self._row_rects = []

        # ── Background ────────────────────────────────────────────────────────
        self.surface.fill(self.P["bg"])

        # ── Sections ──────────────────────────────────────────────────────────
        self._draw_header(w, scanning)
        self._draw_status_bar(w, eth_ok, connected)
        self._draw_section_header(w, scanning)
        self._draw_list(w, h, networks, saved, connected)
        self._draw_footer(w, h, networks, saved, connected, forgetting, disconnecting)

        # ── Toast notification ────────────────────────────────────────────────
        if status_timer > 0:
            self._draw_toast(w, h, status_msg, status_timer)

        # ── Password dialog (on top of everything) ────────────────────────────
        if self.show_dialog:
            self._draw_password_dialog(w, h)

    # ─────────────────────────────────────────────────────────────────────────
    #  Sub-draw methods
    # ─────────────────────────────────────────────────────────────────────────

    def _draw_header(self, W: int, scanning: bool) -> None:
        """Top bar: Back | Title | Rescan."""
        # Frosted-glass background
        bg = pygame.Surface((W, HEADER_H), pygame.SRCALPHA)
        bg.fill((8, 8, 18, 235))
        self.surface.blit(bg, (0, 0))
        pygame.draw.line(
            self.surface, self.P["accent_dim"], (0, HEADER_H - 1), (W, HEADER_H - 1), 1
        )

        cy = HEADER_H // 2
        mpos = pygame.mouse.get_pos() if not self.show_dialog else (-1, -1)

        # ── Back button ───────────────────────────────────────────────────────
        back_surf = self.fonts["body"].render("← Back", True, self.P["accent"])
        bx = PANEL_MX
        by = cy - back_surf.get_height() // 2
        self._btn_back_rect = pygame.Rect(
            bx - 10, by - 5, back_surf.get_width() + 20, back_surf.get_height() + 10
        )
        if self._btn_back_rect.collidepoint(mpos):
            pygame.draw.rect(
                self.surface, self.P["accent_dim"], self._btn_back_rect, border_radius=6
            )
        self.surface.blit(back_surf, (bx, by))

        # ── Title ─────────────────────────────────────────────────────────────
        title = self.fonts["title"].render("Network Settings", True, self.P["text"])
        self.surface.blit(
            title, (W // 2 - title.get_width() // 2, cy - title.get_height() // 2)
        )

        # ── Rescan button ─────────────────────────────────────────────────────
        label = "[R] Rescan"
        col = self.P["text_dim"] if not scanning else self.P["accent_dim"]
        rscan_surf = self.fonts["body"].render(label, True, col)
        rx = W - PANEL_MX - rscan_surf.get_width()
        ry = cy - rscan_surf.get_height() // 2
        self._btn_rescan_rect = pygame.Rect(
            rx - 10, ry - 5, rscan_surf.get_width() + 20, rscan_surf.get_height() + 10
        )
        if self._btn_rescan_rect.collidepoint(mpos) and not scanning:
            pygame.draw.rect(
                self.surface,
                self.P["accent_dim"],
                self._btn_rescan_rect,
                border_radius=6,
            )
        self.surface.blit(rscan_surf, (rx, ry))

    def _draw_status_bar(self, W: int, eth_ok: bool, connected: Optional[str]) -> None:
        """Second band: Ethernet status | WiFi status."""
        y = HEADER_H
        bg = pygame.Surface((W, STATUS_H), pygame.SRCALPHA)
        bg.fill((14, 14, 28, 210))
        self.surface.blit(bg, (0, y))
        pygame.draw.line(
            self.surface,
            self.P["accent_dim"],
            (0, y + STATUS_H - 1),
            (W, y + STATUS_H - 1),
            1,
        )

        cy = y + STATUS_H // 2

        # ── Ethernet ──────────────────────────────────────────────────────────
        eth_col = self.P["success"] if eth_ok else self.P["text_dim"]
        eth_state = "Connected" if eth_ok else "Disconnected"

        # Draw a small rectangle as a cable icon
        icon_x = PANEL_MX
        pygame.draw.rect(
            self.surface, eth_col, (icon_x, cy - 7, 12, 14), border_radius=2
        )
        pygame.draw.rect(
            self.surface,
            self.P["bg"],
            (icon_x + 2, cy - 5, 8, 10),
            border_radius=1,
        )
        eth_surf = self.fonts["body"].render(f"  Ethernet: {eth_state}", True, eth_col)
        ex = icon_x + 16
        self.surface.blit(eth_surf, (ex, cy - eth_surf.get_height() // 2))

        # ── Separator ─────────────────────────────────────────────────────────
        sep_x = ex + eth_surf.get_width() + 24
        pygame.draw.line(
            self.surface,
            self.P["accent_dim"],
            (sep_x, y + 10),
            (sep_x, y + STATUS_H - 10),
            1,
        )

        # ── WiFi ──────────────────────────────────────────────────────────────
        wifi_x = sep_x + 24
        wifi_col = self.P["success"] if connected else self.P["text_dim"]
        wifi_lbl = f"  WiFi: {connected}" if connected else "  WiFi: Not connected"
        # Draw a simple ))) icon with rects of increasing height
        for ai, (_bw, ah) in enumerate([(6, 12), (10, 8), (14, 4)]):
            arc_x = wifi_x + ai * 4
            arc_y = cy - ah // 2
            c = wifi_col if connected else self.P["text_dim"]
            pygame.draw.rect(self.surface, c, (arc_x, arc_y, 2, ah), border_radius=1)
        wifi_surf = self.fonts["body"].render(wifi_lbl, True, wifi_col)
        self.surface.blit(wifi_surf, (wifi_x + 20, cy - wifi_surf.get_height() // 2))

    def _draw_section_header(self, W: int, scanning: bool) -> None:
        """'AVAILABLE NETWORKS' label with optional scanning spinner."""
        y = HEADER_H + STATUS_H
        cy = y + SECTION_H // 2

        label = self.fonts["small"].render("AVAILABLE NETWORKS", True, self.P["accent"])
        self.surface.blit(label, (PANEL_MX, cy - label.get_height() // 2))

        # Horizontal rule
        rule_x1 = PANEL_MX + label.get_width() + 12
        rule_x2 = W - PANEL_MX

        if scanning:
            frame = int(time.time() * _SPIN_HZ) % len(_SPIN_FRAMES)
            spin_str = f"Scanning…  {_SPIN_FRAMES[frame]}"
            spin_sf = self.fonts["small"].render(spin_str, True, self.P["warning"])
            spin_x = W - PANEL_MX - spin_sf.get_width()
            self.surface.blit(spin_sf, (spin_x, cy - spin_sf.get_height() // 2))
            rule_x2 = spin_x - 12

        pygame.draw.line(
            self.surface, self.P["accent_dim"], (rule_x1, cy), (rule_x2, cy), 1
        )

    def _draw_list(
        self,
        W: int,
        H: int,  # noqa: ARG002  (used via self.H fallback)
        networks: List[Dict],
        saved: Set[str],
        connected: Optional[str],
    ) -> None:
        """Scrollable network list with clipping and optional scrollbar."""
        list_top = self._list_top()
        list_h = self._list_height()
        n = len(networks)
        panel_x = PANEL_MX
        panel_w = W - 2 * PANEL_MX
        px_offset = int(self._scroll_y)

        # Clipping rectangle
        clip = pygame.Rect(0, list_top, W, list_h)
        self.surface.set_clip(clip)

        if n == 0:
            msg = (
                "Scanning for networks…"
                if self._scanning
                else "No networks found.  Press [R] to rescan."
            )
            t = self.fonts["body"].render(msg, True, self.P["text_dim"])
            self.surface.blit(
                t,
                (
                    W // 2 - t.get_width() // 2,
                    list_top + list_h // 2 - t.get_height() // 2,
                ),
            )
        else:
            for i, net in enumerate(networks):
                row_y = list_top + i * ROW_H - px_offset
                if row_y + ROW_H < list_top or row_y > list_top + list_h:
                    continue  # outside visible window
                self._draw_row(i, net, row_y, panel_x, panel_w, saved, connected)

        self.surface.set_clip(None)

        # ── Scrollbar ──────────────────────────────────────────────────────────
        mv = self._max_visible()
        if n > mv:
            sb_x = W - PANEL_MX + 10
            sb_h = list_h
            thumb_h = max(24, int(sb_h * mv / n))
            scroll_range = max(1, n - mv)
            thumb_y = list_top + int(
                (self.scroll_offset / scroll_range) * (sb_h - thumb_h)
            )
            pygame.draw.rect(
                self.surface,
                self.P["accent_dim"],
                (sb_x, list_top, 4, sb_h),
                border_radius=2,
            )
            pygame.draw.rect(
                self.surface,
                self.P["accent"],
                (sb_x, thumb_y, 4, thumb_h),
                border_radius=2,
            )

    def _draw_row(
        self,
        idx: int,
        net: Dict,
        y: int,
        panel_x: int,
        panel_w: int,
        saved: Set[str],
        connected: Optional[str],
    ) -> None:
        """Draw a single network row."""
        is_sel = idx == self.selected_index
        is_hov = idx == self.hovered_index
        is_conn = net["ssid"] == connected
        is_save = net["ssid"] in saved

        # Hit-test rect (full row height, for click detection)
        hit_rect = pygame.Rect(panel_x, y, panel_w, ROW_H)
        self._row_rects.append((hit_rect, idx))

        # Visual rect (slightly inset for padding effect)
        row_rect = pygame.Rect(panel_x, y + 2, panel_w, ROW_H - 4)

        # Background
        if is_sel:
            # Slightly brighter than card_hover
            bg = tuple(min(255, c + 12) for c in self.P["card_hover"])
        elif is_hov:
            bg = self.P["card_hover"]
        else:
            bg = self.P["card_bg"]
        pygame.draw.rect(self.surface, bg, row_rect, border_radius=10)

        # Border
        if is_sel:
            pygame.draw.rect(
                self.surface, self.P["accent"], row_rect, width=2, border_radius=10
            )
        elif is_hov:
            pygame.draw.rect(
                self.surface, self.P["accent_dim"], row_rect, width=1, border_radius=10
            )

        cy = y + ROW_H // 2

        # ── Left: lock icon + SSID ────────────────────────────────────────────
        cx = panel_x + SIDE_PAD

        # Lock / open symbol
        lock_ch = "L" if net["secured"] else "o"  # plain ASCII fallback
        # Attempt Unicode padlock glyph; if font lacks it, "L"/"o" render fine
        lock_ch = "\U0001f512" if net["secured"] else "\U0001f513"
        lock_col = self.P["text_dim"] if not is_sel else self.P["text"]
        lock_surf = self.fonts["small"].render(lock_ch, True, lock_col)
        self.surface.blit(lock_surf, (cx, cy - lock_surf.get_height() // 2))
        cx += max(lock_surf.get_width(), 14) + 10

        # SSID (truncate at 30 chars)
        ssid = net["ssid"]
        if len(ssid) > 30:
            ssid = ssid[:29] + "\u2026"  # "…"
        ssid_col = self.P["text"]
        ssid_surf = self.fonts["body"].render(ssid, True, ssid_col)
        self.surface.blit(ssid_surf, (cx, cy - ssid_surf.get_height() // 2))

        # ── Right: badges, signal %, bars ─────────────────────────────────────
        rx = panel_x + panel_w - SIDE_PAD

        # Connected / Saved badge
        if is_conn:
            badge_surf = self.fonts["small"].render(
                "\u2713 Connected", True, self.P["success"]
            )
            bx = rx - badge_surf.get_width()
            brect = pygame.Rect(
                bx - 8,
                cy - badge_surf.get_height() // 2 - 4,
                badge_surf.get_width() + 16,
                badge_surf.get_height() + 8,
            )
            pygame.draw.rect(self.surface, (15, 50, 25), brect, border_radius=6)
            pygame.draw.rect(
                self.surface, self.P["success"], brect, width=1, border_radius=6
            )
            self.surface.blit(badge_surf, (bx, cy - badge_surf.get_height() // 2))
            rx = bx - 20
        elif is_save:
            badge_surf = self.fonts["small"].render("Saved", True, self.P["text_dim"])
            bx = rx - badge_surf.get_width()
            self.surface.blit(badge_surf, (bx, cy - badge_surf.get_height() // 2))
            rx = bx - 20

        # Signal percentage
        pct_surf = self.fonts["small"].render(
            f"{net['signal']}%", True, self.P["text_dim"]
        )
        rx -= pct_surf.get_width()
        self.surface.blit(pct_surf, (rx, cy - pct_surf.get_height() // 2))
        rx -= 12

        # Signal bars  (total width = 3*7+5 = 26 px; use 28 for margin)
        rx -= 28
        _draw_signal_bars(self.surface, rx, cy - 9, net["signal"])

    def _draw_footer(
        self,
        W: int,
        H: int,
        networks: List[Dict],
        saved: Set[str],
        connected: Optional[str],
        forgetting: bool,
        disconnecting: bool,
    ) -> None:
        """Bottom action bar: Forget | Disconnect … Enter→Connect hint."""
        y = H - FOOTER_H
        bg = pygame.Surface((W, FOOTER_H), pygame.SRCALPHA)
        bg.fill((8, 8, 18, 225))
        self.surface.blit(bg, (0, y))
        pygame.draw.line(self.surface, self.P["accent_dim"], (0, y), (W, y), 1)

        cy = y + FOOTER_H // 2
        bx = PANEL_MX
        mpos = pygame.mouse.get_pos() if not self.show_dialog else (-1, -1)

        # Determine selected network info
        idx = self.selected_index
        has_selection = bool(networks) and idx < len(networks)
        sel_ssid = networks[idx]["ssid"] if has_selection else ""
        can_forget = sel_ssid in saved and not forgetting
        can_disconnect = bool(connected) and not disconnecting

        # ── Forget button ──────────────────────────────────────────────────────
        fcol = self.P["danger"] if can_forget else self.P["text_dim"]
        fsf = self.fonts["small"].render("[F] Forget", True, fcol)
        fr = pygame.Rect(
            bx - 8,
            cy - fsf.get_height() // 2 - 5,
            fsf.get_width() + 16,
            fsf.get_height() + 10,
        )
        self._btn_forget_rect = fr
        if fr.collidepoint(mpos) and can_forget:
            pygame.draw.rect(self.surface, (45, 8, 8), fr, border_radius=5)
            pygame.draw.rect(self.surface, self.P["danger"], fr, 1, border_radius=5)
        self.surface.blit(fsf, (bx, cy - fsf.get_height() // 2))
        bx += fsf.get_width() + 24

        # ── Disconnect button ──────────────────────────────────────────────────
        dcol = self.P["warning"] if can_disconnect else self.P["text_dim"]
        dsf = self.fonts["small"].render("[D] Disconnect", True, dcol)
        dr = pygame.Rect(
            bx - 8,
            cy - dsf.get_height() // 2 - 5,
            dsf.get_width() + 16,
            dsf.get_height() + 10,
        )
        self._btn_disconnect_rect = dr
        if dr.collidepoint(mpos) and can_disconnect:
            pygame.draw.rect(self.surface, (45, 38, 8), dr, border_radius=5)
            pygame.draw.rect(self.surface, self.P["warning"], dr, 1, border_radius=5)
        self.surface.blit(dsf, (bx, cy - dsf.get_height() // 2))

        # ── Right-side hints ───────────────────────────────────────────────────
        hints = [
            ("\u25b2\u25bc", "Navigate"),  # ▲▼
            ("Enter", "Connect"),
            ("B/Esc", "Back"),
            ("Y", "Rescan"),
        ]
        hx = W - PANEL_MX
        for key, label in reversed(hints):
            ls = self.fonts["tiny"].render(label, True, self.P["text_dim"])
            ks = self.fonts["tiny"].render(key, True, self.P["accent"])
            sp = self.fonts["tiny"].render(" ", True, self.P["text_dim"])
            hx -= ls.get_width()
            self.surface.blit(ls, (hx, cy - ls.get_height() // 2))
            hx -= sp.get_width() + 2
            hx -= ks.get_width()
            self.surface.blit(ks, (hx, cy - ks.get_height() // 2))
            hx -= 20

    def _draw_toast(self, W: int, H: int, msg: str, timer: float) -> None:
        """Slide-up status toast at the bottom."""
        alpha = int(min(1.0, timer) * 215)
        toast_h = 36
        toast_y = H - FOOTER_H - toast_h - 4
        bg = pygame.Surface((W, toast_h), pygame.SRCALPHA)
        bg.fill((20, 48, 22, alpha))
        self.surface.blit(bg, (0, toast_y))
        t = self.fonts["small"].render(msg, True, self.P["text"])
        self.surface.blit(
            t, (W // 2 - t.get_width() // 2, toast_y + (toast_h - t.get_height()) // 2)
        )

    def _draw_password_dialog(self, W: int, H: int) -> None:
        """Modal password input overlay."""
        # ── Dim background ────────────────────────────────────────────────────
        overlay = pygame.Surface((W, H), pygame.SRCALPHA)
        overlay.fill((0, 0, 0, 155))
        self.surface.blit(overlay, (0, 0))

        # ── Dialog box ────────────────────────────────────────────────────────
        dw, dh = 560, 290
        dx = (W - dw) // 2
        dy = (H - dh) // 2
        self._dialog_rect = pygame.Rect(dx, dy, dw, dh)

        # Shadow
        shadow = pygame.Surface((dw + 16, dh + 16), pygame.SRCALPHA)
        shadow.fill((0, 0, 0, 80))
        self.surface.blit(shadow, (dx - 8, dy - 8))

        # Main card
        pygame.draw.rect(
            self.surface, self.P["card_bg"], self._dialog_rect, border_radius=14
        )
        pygame.draw.rect(
            self.surface, self.P["accent"], self._dialog_rect, width=2, border_radius=14
        )

        mpos = pygame.mouse.get_pos()

        # ── Title ─────────────────────────────────────────────────────────────
        ssid_display = self._dialog_ssid
        if len(ssid_display) > 28:
            ssid_display = ssid_display[:27] + "\u2026"
        title_surf = self.fonts["heading"].render(
            f'Connect to "{ssid_display}"', True, self.P["text"]
        )
        self.surface.blit(title_surf, (dx + 28, dy + 26))

        # Thin separator
        pygame.draw.line(
            self.surface,
            self.P["accent_dim"],
            (dx + 28, dy + 26 + title_surf.get_height() + 8),
            (dx + dw - 28, dy + 26 + title_surf.get_height() + 8),
            1,
        )

        # ── Password label ────────────────────────────────────────────────────
        pw_lbl = self.fonts["small"].render("Password:", True, self.P["text_dim"])
        self.surface.blit(pw_lbl, (dx + 28, dy + 90))

        # ── Input field ───────────────────────────────────────────────────────
        inp_x = dx + 28
        inp_y = dy + 112
        inp_w = dw - 28 - 28 - 44  # leave room for eye icon
        inp_h = 42
        self._input_rect = pygame.Rect(inp_x, inp_y, inp_w, inp_h)

        border_col = self.P["accent"]  # always focused in this dialog
        pygame.draw.rect(self.surface, self.P["bg"], self._input_rect, border_radius=7)
        pygame.draw.rect(
            self.surface, border_col, self._input_rect, width=2, border_radius=7
        )

        # Build display text
        masked = "\u25cf" * len(self._password)  # ●
        display = self._password if self._show_pw else masked
        if self._cursor_vis:
            display += "|"

        txt_surf = self.fonts["body"].render(display, True, self.P["text"])

        # Clip and right-scroll long passwords
        clip_r = pygame.Rect(inp_x + 8, inp_y, inp_w - 16, inp_h)
        self.surface.set_clip(clip_r)
        tx = inp_x + 8
        if txt_surf.get_width() > inp_w - 16:
            tx = inp_x + 8 - (txt_surf.get_width() - (inp_w - 16))
        self.surface.blit(txt_surf, (tx, inp_y + (inp_h - txt_surf.get_height()) // 2))
        self.surface.set_clip(None)

        # ── Eye / toggle button ────────────────────────────────────────────────
        eye_char = "SHOW" if not self._show_pw else "HIDE"
        eye_surf = self.fonts["tiny"].render(eye_char, True, self.P["text_dim"])
        eye_bx = inp_x + inp_w + 8
        eye_bw = 36
        eye_bh = inp_h
        self._btn_eye_rect = pygame.Rect(eye_bx, inp_y, eye_bw, eye_bh)
        eye_bg = (
            self.P["accent_dim"]
            if self._btn_eye_rect.collidepoint(mpos)
            else (30, 30, 48)
        )
        pygame.draw.rect(self.surface, eye_bg, self._btn_eye_rect, border_radius=6)
        pygame.draw.rect(
            self.surface, self.P["accent_dim"], self._btn_eye_rect, 1, border_radius=6
        )
        self.surface.blit(
            eye_surf,
            (
                eye_bx + (eye_bw - eye_surf.get_width()) // 2,
                inp_y + (eye_bh - eye_surf.get_height()) // 2,
            ),
        )

        # ── Hint text ─────────────────────────────────────────────────────────
        hint = self.fonts["tiny"].render(
            "Min 8 chars for WPA2 · max 63", True, self.P["text_dim"]
        )
        self.surface.blit(hint, (dx + 28, inp_y + inp_h + 8))

        # ── Cancel button ─────────────────────────────────────────────────────
        cbtn_y = dy + dh - 58
        can_sf = self.fonts["body"].render("Cancel", True, self.P["text_dim"])
        can_x = dx + 28
        self._btn_cancel_rect = pygame.Rect(
            can_x - 10, cbtn_y - 8, can_sf.get_width() + 20, can_sf.get_height() + 16
        )
        can_bg = (
            self.P["card_hover"]
            if self._btn_cancel_rect.collidepoint(mpos)
            else self.P["accent_dim"]
        )
        pygame.draw.rect(self.surface, can_bg, self._btn_cancel_rect, border_radius=7)
        pygame.draw.rect(
            self.surface,
            self.P["accent_dim"],
            self._btn_cancel_rect,
            1,
            border_radius=7,
        )
        self.surface.blit(can_sf, (can_x, cbtn_y))

        # ── Connect button ────────────────────────────────────────────────────
        con_sf = self.fonts["body"].render("Connect \u2192", True, self.P["text"])
        con_x = dx + dw - 28 - con_sf.get_width()
        self._btn_connect_rect = pygame.Rect(
            con_x - 12, cbtn_y - 8, con_sf.get_width() + 24, con_sf.get_height() + 16
        )
        con_hover = self._btn_connect_rect.collidepoint(mpos)
        con_bg = (
            tuple(min(255, c + 35) for c in self.P["accent"])
            if con_hover
            else self.P["accent"]
        )
        pygame.draw.rect(self.surface, con_bg, self._btn_connect_rect, border_radius=7)
        self.surface.blit(con_sf, (con_x, cbtn_y))
