"""
OpenGame OS — Software Store Screen
A 2-column grid of installable gaming tools.  Select one and press Enter / A
to install it.  Installation runs in a daemon thread and shows live progress.
"""

from __future__ import annotations

import logging
import math
import os
import subprocess
import threading
import time

import pygame
from pygame.locals import (
    K_DOWN,
    K_ESCAPE,
    K_LEFT,
    K_RETURN,
    K_RIGHT,
    K_TAB,
    K_UP,
    KMOD_SHIFT,
)

log = logging.getLogger("launcher.store")

# ── XInput / SDL button indices (mirrors home_screen.py) ─────────────────────
BTN_A = 0  # Cross / A  — confirm / install
BTN_B = 1  # Circle / B — back
BTN_X = 2
BTN_Y = 3
BTN_LB = 4  # previous filter tab
BTN_RB = 5  # next filter tab
BTN_BACK = 6
BTN_START = 7

AXIS_LX = 0
AXIS_LY = 1
AXIS_DEAD = 0.4
REPEAT_DELAY = 0.35  # seconds before axis key-repeat fires
REPEAT_RATE = 0.12  # seconds between repeats

# ── Grid layout ───────────────────────────────────────────────────────────────
COLS = 2
CARD_W = 520
CARD_H = 168
HEADER_H = 70
TAB_BAR_H = 52
FOOTER_H = 50
GRID_PAD_X = 60  # outer horizontal padding (unused — grid is centred)
GRID_PAD_Y = 24  # gap between tab bar bottom and first card row
GRID_GAP_X = 28  # horizontal gap between columns
GRID_GAP_Y = 18  # vertical gap between rows
CARD_SIDE_PAD = 20  # inner horizontal padding inside each card
CARD_TOP_PAD = 16  # inner top padding inside each card

# ── Tool status values ────────────────────────────────────────────────────────
STATUS_CHECKING = "checking"
STATUS_INSTALLED = "installed"
STATUS_NOT_INSTALLED = "not_installed"
STATUS_INSTALLING = "installing"
STATUS_FAILED = "failed"

# ── Category badge colours ────────────────────────────────────────────────────
CATEGORY_COLOURS: dict[str, tuple[int, int, int]] = {
    "Compatibility": (72, 114, 210),
    "Performance": (210, 138, 42),
    "Stores": (138, 72, 196),
    "Emulation": (42, 172, 162),
    "Streaming": (48, 172, 76),
}

# ── Filter tabs ───────────────────────────────────────────────────────────────
FILTER_TABS = [
    "All",
    "Compatibility",
    "Performance",
    "Stores",
    "Emulation",
    "Streaming",
]

# ── Tools catalogue ───────────────────────────────────────────────────────────
TOOLS: list[dict] = [
    {
        "id": "proton_ge",
        "name": "Proton-GE",
        "description": "GloriousEggroll's custom Proton for maximum game compatibility",
        "category": "Compatibility",
        "check_cmd": ["ls", os.path.expanduser("~/.steam/root/compatibilitytools.d/")],
        "check_keyword": "GE-Proton",
        "install_cmd": [
            "bash",
            "../../compatibility/proton/ogos-proton-setup.sh",
            "install",
        ],
    },
    {
        "id": "wine",
        "name": "Wine Staging",
        "description": "Run Windows games and apps natively",
        "category": "Compatibility",
        "check_cmd": ["which", "wine"],
        "install_cmd": ["sudo", "apt-get", "install", "-y", "wine-staging"],
    },
    {
        "id": "mangohud",
        "name": "MangoHud",
        "description": "FPS counter, GPU/CPU stats overlay for any game",
        "category": "Performance",
        "check_cmd": ["which", "mangohud"],
        "install_cmd": ["sudo", "apt-get", "install", "-y", "mangohud"],
    },
    {
        "id": "gamemode",
        "name": "GameMode",
        "description": "Automatically optimise CPU/GPU when a game starts",
        "category": "Performance",
        "check_cmd": ["which", "gamemoded"],
        "install_cmd": ["sudo", "apt-get", "install", "-y", "gamemode"],
    },
    {
        "id": "heroic",
        "name": "Heroic Games",
        "description": "Epic Games Store and GOG launcher for Linux",
        "category": "Stores",
        "check_cmd": ["which", "heroic"],
        "install_cmd": ["sudo", "apt-get", "install", "-y", "heroic"],
    },
    {
        "id": "lutris",
        "name": "Lutris",
        "description": "Universal game manager — installs games from any source",
        "category": "Stores",
        "check_cmd": ["which", "lutris"],
        "install_cmd": ["sudo", "apt-get", "install", "-y", "lutris"],
    },
    {
        "id": "retroarch",
        "name": "RetroArch",
        "description": "All-in-one emulation frontend for 100+ systems",
        "category": "Emulation",
        "check_cmd": ["which", "retroarch"],
        "install_cmd": ["sudo", "apt-get", "install", "-y", "retroarch"],
    },
    {
        "id": "sunshine",
        "name": "Sunshine",
        "description": "Self-hosted game streaming server (works with Moonlight)",
        "category": "Streaming",
        "check_cmd": ["which", "sunshine"],
        "install_cmd": ["sudo", "apt-get", "install", "-y", "sunshine"],
    },
    {
        "id": "waydroid",
        "name": "Waydroid",
        "description": "Run Android games at near-native speed on Linux",
        "category": "Compatibility",
        "check_cmd": ["which", "waydroid"],
        "install_cmd": ["bash", "../../compatibility/android/waydroid-setup.sh"],
    },
    {
        "id": "bottles",
        "name": "Bottles",
        "description": "Manage Windows software environments with Wine",
        "category": "Compatibility",
        "check_cmd": ["which", "bottles"],
        "install_cmd": ["sudo", "apt-get", "install", "-y", "bottles"],
    },
]


class StoreScreen:
    """
    Software Store view.
    Renders:  header bar → category filter tabs → 2-column tool grid → footer hints
    """

    def __init__(self, surface, fonts, state, palette: dict):
        self.surface = surface
        self.fonts = fonts
        self.state = state
        self.P = palette

        # ── Per-tool runtime state ──────────────────────────────────────────
        # Guarded only by the GIL; all writes happen from daemon threads.
        self._status: dict[str, str] = {t["id"]: STATUS_CHECKING for t in TOOLS}
        self._errors: dict[str, str] = {}  # captured stderr on failure

        # ── Filter & grid selection ─────────────────────────────────────────
        self.filter_index = 0  # active FILTER_TABS index
        self._visible: list[dict] = []  # TOOLS subset matching current filter
        self.selected_index = 0  # flat index into _visible

        # ── Scroll ─────────────────────────────────────────────────────────
        self.scroll_y = 0.0
        self.target_scroll_y = 0.0

        # ── Axis repeat ────────────────────────────────────────────────────
        self._axis_x_dir = 0
        self._axis_y_dir = 0
        self._axis_x_accum = 0.0
        self._axis_y_accum = 0.0

        # ── Animation ──────────────────────────────────────────────────────
        self._glow = 0.0  # 0.0–1.0 pulsing, for selected card border

        # ── Notification banner ──────────────────────────────────────────────────────
        self._notify_text = ""
        self._notify_timer = 0.0

        # ── Mouse hit-test cache ──
        self._card_rects: list = []  # list of (pygame.Rect, flat_index)
        self._tab_rects: list = []  # list of (pygame.Rect, tab_index)
        self._hover_idx = -1  # flat index under the cursor, or -1

        self._rebuild_visible()

        # Background pass: check all tools concurrently
        threading.Thread(target=self._check_all_tools, daemon=True).start()

    # ── Tool status checking ──────────────────────────────────────────────────

    def _check_all_tools(self):
        """Check every tool's installation state sequentially in a daemon thread."""
        for tool in TOOLS:
            self._check_one(tool)

    def _check_one(self, tool: dict):
        """Run a tool's check_cmd and set its status to installed / not_installed."""
        tid = tool["id"]
        try:
            result = subprocess.run(
                tool["check_cmd"],
                capture_output=True,
                text=True,
                timeout=10,
            )
            if result.returncode == 0:
                keyword = tool.get("check_keyword", "")
                if keyword and keyword not in (result.stdout + result.stderr):
                    self._status[tid] = STATUS_NOT_INSTALLED
                else:
                    self._status[tid] = STATUS_INSTALLED
            else:
                self._status[tid] = STATUS_NOT_INSTALLED
        except Exception as exc:
            log.warning("Check failed for %s: %s", tid, exc)
            self._status[tid] = STATUS_NOT_INSTALLED

    # ── Installation ──────────────────────────────────────────────────────────

    def _install_tool(self, tool: dict):
        """Start a daemon thread that runs the tool's install_cmd and tracks status."""
        tid = tool["id"]
        self._status[tid] = STATUS_INSTALLING
        log.info("Installing %s  cmd=%s", tool["name"], tool["install_cmd"])

        def _run():
            try:
                result = subprocess.run(
                    tool["install_cmd"],
                    capture_output=True,
                    text=True,
                )
                if result.returncode == 0:
                    self._status[tid] = STATUS_INSTALLED
                    log.info("%s installed successfully", tool["name"])
                else:
                    self._status[tid] = STATUS_FAILED
                    err = (result.stderr or result.stdout).strip()
                    self._errors[tid] = err
                    log.error("Install failed for %s:\n%s", tool["name"], err)
            except Exception as exc:
                self._status[tid] = STATUS_FAILED
                self._errors[tid] = str(exc)
                log.error("Install exception for %s: %s", tool["name"], exc)

        threading.Thread(target=_run, daemon=True).start()

    # ── Filter & grid helpers ─────────────────────────────────────────────────

    def _rebuild_visible(self):
        """Rebuild the _visible list for the active filter tab."""
        cat = FILTER_TABS[self.filter_index]
        self._visible = (
            list(TOOLS) if cat == "All" else [t for t in TOOLS if t["category"] == cat]
        )
        if self._visible:
            self.selected_index = min(self.selected_index, len(self._visible) - 1)
        else:
            self.selected_index = 0
        self.scroll_y = 0.0
        self.target_scroll_y = 0.0

    def _card_rect(self, idx: int) -> pygame.Rect:
        """Return the base (unscrolled) Rect for the card at flat index *idx*."""
        W = self.surface.get_width()
        total_w = COLS * CARD_W + (COLS - 1) * GRID_GAP_X
        start_x = (W - total_w) // 2
        col = idx % COLS
        row = idx // COLS
        x = start_x + col * (CARD_W + GRID_GAP_X)
        y = HEADER_H + TAB_BAR_H + GRID_PAD_Y + row * (CARD_H + GRID_GAP_Y)
        return pygame.Rect(x, y, CARD_W, CARD_H)

    def _visible_card_rect(self, idx: int) -> pygame.Rect:
        """Return the scroll-adjusted Rect for card *idx*."""
        r = self._card_rect(idx)
        r.y -= int(self.scroll_y)
        return r

    def _ensure_selected_visible(self):
        """Adjust target_scroll_y so the selected card is within the viewport."""
        if not self._visible:
            return
        r = self._card_rect(self.selected_index)
        H = self.surface.get_height()
        top_clip = HEADER_H + TAB_BAR_H
        bot_clip = H - FOOTER_H

        vy = r.y - int(self.scroll_y)
        if vy < top_clip:
            self.target_scroll_y -= (top_clip - vy) + GRID_GAP_Y
        elif vy + CARD_H > bot_clip:
            self.target_scroll_y += (vy + CARD_H - bot_clip) + GRID_GAP_Y
        self.target_scroll_y = max(0.0, self.target_scroll_y)

    # ── Navigation ────────────────────────────────────────────────────────────

    def _move_selection(self, dx: int, dy: int):
        if not self._visible:
            return
        n = len(self._visible)
        rows = math.ceil(n / COLS)
        col = self.selected_index % COLS
        row = self.selected_index // COLS

        new_col = max(0, min(COLS - 1, col + dx))
        new_row = max(0, min(rows - 1, row + dy))

        candidate = new_row * COLS + new_col
        if candidate >= n:
            candidate = n - 1
        self.selected_index = candidate
        self._ensure_selected_visible()

    def _cycle_filter(self, delta: int = 1):
        self.filter_index = (self.filter_index + delta) % len(FILTER_TABS)
        self.selected_index = 0
        self._rebuild_visible()

    def _activate_selected(self):
        """Install the selected tool, or report it is already installed / busy."""
        if not self._visible:
            return
        tool = self._visible[self.selected_index]
        tid = tool["id"]
        status = self._status.get(tid, STATUS_NOT_INSTALLED)

        if status == STATUS_INSTALLED:
            self._notify("Already installed: " + tool["name"])
        elif status == STATUS_INSTALLING:
            self._notify("Already installing: " + tool["name"] + "…")
        elif status == STATUS_CHECKING:
            self._notify("Still checking status — please wait…")
        else:
            # not_installed or failed — (re-)install
            self._notify("Installing " + tool["name"] + "…")
            self._install_tool(tool)

    def _notify(self, text: str, duration: float = 3.5):
        self._notify_text = text
        self._notify_timer = duration

    # ── Input handlers ────────────────────────────────────────────────────────

    def handle_keydown(self, event):
        key = event.key
        if key == K_UP:
            self._move_selection(0, -1)
        elif key == K_DOWN:
            self._move_selection(0, 1)
        elif key == K_LEFT:
            self._move_selection(-1, 0)
        elif key == K_RIGHT:
            self._move_selection(1, 0)
        elif key == K_RETURN:
            self._activate_selected()
        elif key == K_TAB:
            self._cycle_filter(-1 if event.mod & KMOD_SHIFT else 1)
        elif key == K_ESCAPE:
            self.state.current_screen = self.state.SCREEN_HOME

    def handle_button(self, event):
        btn = event.button
        if btn == BTN_A:
            self._activate_selected()
        elif btn == BTN_B:
            self.state.current_screen = self.state.SCREEN_HOME
        elif btn == BTN_LB:
            self._cycle_filter(-1)
        elif btn == BTN_RB:
            self._cycle_filter(1)

    def handle_button_up(self, event):
        pass  # reserved for future hold-to-cancel logic

    def handle_axis(self, event):
        """Convert thumbstick motion into directional moves with dead-zone + repeat."""
        ax = event.axis
        val = event.value
        if ax == AXIS_LX:
            self._axis_x_dir = 0 if abs(val) < AXIS_DEAD else (1 if val > 0 else -1)
            if self._axis_x_dir != 0:
                self._move_selection(self._axis_x_dir, 0)
                self._axis_x_accum = REPEAT_DELAY
        elif ax == AXIS_LY:
            self._axis_y_dir = 0 if abs(val) < AXIS_DEAD else (1 if val > 0 else -1)
            if self._axis_y_dir != 0:
                self._move_selection(0, self._axis_y_dir)
                self._axis_y_accum = REPEAT_DELAY

    def handle_hat(self, event):
        """D-pad hat events."""
        hx, hy = event.value  # hy: +1 = up in physical space
        if hx != 0:
            self._move_selection(hx, 0)
        if hy != 0:
            self._move_selection(0, -hy)  # invert: screen y grows downward

    # ── Mouse handlers ────────────────────────────────────────────────────────────

    def handle_mouse_motion(self, x: int, y: int):
        """Hover: find which store card the cursor is over."""
        for rect, idx in self._card_rects:
            if rect.collidepoint(x, y):
                self._hover_idx = idx
                return
        self._hover_idx = -1

    def handle_mouse_button(self, button: int, x: int, y: int):
        """Click: check filter tabs first, then cards."""
        if button == 1:
            # Tab bar
            for rect, tab_idx in self._tab_rects:
                if rect.collidepoint(x, y):
                    self._cycle_filter(tab_idx - self.filter_index)
                    return
            # Card grid
            for rect, idx in self._card_rects:
                if rect.collidepoint(x, y):
                    if self.selected_index == idx:
                        self._activate_selected()
                    else:
                        self.selected_index = idx
                        self._ensure_selected_visible()
                    return

    def handle_mouse_wheel(self, dy: int):
        """Scroll the store grid (dy > 0 = scroll up)."""
        self.target_scroll_y = max(0.0, self.target_scroll_y - dy * 30)

    # ── Update ────────────────────────────────────────────────────────────────

    def update(self, dt: float):
        # Smooth scroll
        diff = self.target_scroll_y - self.scroll_y
        self.scroll_y += diff * min(1.0, dt * 12.0)

        # Axis repeat
        if self._axis_x_dir != 0:
            self._axis_x_accum -= dt
            if self._axis_x_accum <= 0:
                self._move_selection(self._axis_x_dir, 0)
                self._axis_x_accum = REPEAT_RATE
        if self._axis_y_dir != 0:
            self._axis_y_accum -= dt
            if self._axis_y_accum <= 0:
                self._move_selection(0, self._axis_y_dir)
                self._axis_y_accum = REPEAT_RATE

        # Glow pulse for selected card border
        self._glow = (math.sin(time.time() * 3.0) + 1.0) / 2.0

        # Notification countdown
        if self._notify_timer > 0:
            self._notify_timer -= dt

    # ── Draw ──────────────────────────────────────────────────────────────────

    def draw(self):
        W, H = self.surface.get_size()
        self.surface.fill(self.P["bg"])

        self._draw_header(W)
        self._draw_tabs(W)

        # Clip the scroll area between the tabs and the footer
        clip = pygame.Rect(
            0, HEADER_H + TAB_BAR_H, W, H - HEADER_H - TAB_BAR_H - FOOTER_H
        )
        self.surface.set_clip(clip)

        self._card_rects = []
        if self._visible:
            for i in range(len(self._visible)):
                r = self._visible_card_rect(i)
                if r.bottom < HEADER_H + TAB_BAR_H:
                    continue
                if r.top > H - FOOTER_H:
                    break
                glow = self._glow if i == self.selected_index else 0.0
                self._draw_card(i, r, glow)
                self._card_rects.append((r.copy(), i))
                # Subtle hover highlight (distinct from the accent selected border)
                if i == self._hover_idx and i != self.selected_index:
                    pygame.draw.rect(
                        self.surface, (200, 200, 220), r, width=1, border_radius=12
                    )
        else:
            self._draw_empty(W, H)

        self.surface.set_clip(None)

        self._draw_footer(W, H)
        if self._notify_timer > 0:
            self._draw_notification(W, H)

    # ── Sub-draw helpers ──────────────────────────────────────────────────────

    def _draw_header(self, W: int):
        surf = pygame.Surface((W, HEADER_H), pygame.SRCALPHA)
        surf.fill((8, 8, 18, 230))
        self.surface.blit(surf, (0, 0))

        title = self.fonts["title"].render("Software Store", True, self.P["text"])
        self.surface.blit(title, (GRID_PAD_X, (HEADER_H - title.get_height()) // 2))

        # Clock — top-right
        clock_str = time.strftime("%H:%M")
        clock = self.fonts["body"].render(clock_str, True, self.P["text_dim"])
        self.surface.blit(
            clock,
            (W - clock.get_width() - GRID_PAD_X, (HEADER_H - clock.get_height()) // 2),
        )

        pygame.draw.line(
            self.surface, self.P["accent_dim"], (0, HEADER_H - 1), (W, HEADER_H - 1), 1
        )

    def _draw_tabs(self, W: int):
        top = HEADER_H
        surf = pygame.Surface((W, TAB_BAR_H), pygame.SRCALPHA)
        surf.fill((12, 12, 22, 200))
        self.surface.blit(surf, (0, top))

        font = self.fonts["small"]
        tab_pad_x = 22  # horizontal inner padding per tab
        tab_spacing = 10  # gap between tabs
        tab_h = TAB_BAR_H - 14

        tab_widths = [font.size(cat)[0] + tab_pad_x * 2 for cat in FILTER_TABS]
        total_w = sum(tab_widths) + tab_spacing * (len(FILTER_TABS) - 1)
        cx = (W - total_w) // 2

        self._tab_rects = []
        for i, cat in enumerate(FILTER_TABS):
            tw = tab_widths[i]
            rect = pygame.Rect(cx, top + 7, tw, tab_h)
            sel = i == self.filter_index

            pygame.draw.rect(
                self.surface,
                self.P["accent"] if sel else self.P["card_bg"],
                rect,
                border_radius=8,
            )
            pygame.draw.rect(
                self.surface,
                self.P["accent"] if sel else self.P["accent_dim"],
                rect,
                width=1,
                border_radius=8,
            )

            tc = self.P["text"] if sel else self.P["text_dim"]
            label = font.render(cat, True, tc)
            self.surface.blit(
                label,
                (
                    rect.x + (rect.width - label.get_width()) // 2,
                    rect.y + (rect.height - label.get_height()) // 2,
                ),
            )
            self._tab_rects.append((rect.copy(), i))
            cx += tw + tab_spacing

    def _draw_card(self, idx: int, rect: pygame.Rect, glow: float):
        """Render a single tool card."""
        tool = self._visible[idx]
        tid = tool["id"]
        status = self._status.get(tid, STATUS_NOT_INSTALLED)
        selected = idx == self.selected_index

        # ── Card background ───────────────────────────────────────────────
        if selected:
            base = self.P["card_bg"]
            hover = self.P.get("card_hover", (40, 40, 72))
            bg_col = tuple(int(base[c] + (hover[c] - base[c]) * glow) for c in range(3))
        else:
            bg_col = self.P["card_bg"]

        pygame.draw.rect(self.surface, bg_col, rect, border_radius=12)

        if selected:
            acc = self.P["accent"]
            border_col = tuple(
                min(255, int(acc[c] * (0.55 + 0.45 * glow))) for c in range(3)
            )
            pygame.draw.rect(self.surface, border_col, rect, width=2, border_radius=12)
        else:
            pygame.draw.rect(
                self.surface, self.P["accent_dim"], rect, width=1, border_radius=12
            )

        ix = rect.x + CARD_SIDE_PAD  # inner left edge
        iy = rect.y + CARD_TOP_PAD  # inner top edge
        iw = rect.width - CARD_SIDE_PAD * 2  # usable inner width

        # ── Tool name ─────────────────────────────────────────────────────
        name_col = self.P["text"] if selected else self.P["text_dim"]
        name_surf = self.fonts["heading"].render(tool["name"], True, name_col)
        self.surface.blit(name_surf, (ix, iy))

        # ── Category badge (pill next to the name) ────────────────────────
        cat = tool["category"]
        cat_col = CATEGORY_COLOURS.get(cat, (100, 100, 130))
        badge_font = self.fonts["tiny"]
        badge_text = badge_font.render(cat, True, (255, 255, 255))
        bp_x, bp_y = 8, 4  # badge inner padding
        badge_w = badge_text.get_width() + bp_x * 2
        badge_h = badge_text.get_height() + bp_y * 2
        badge_x = ix + name_surf.get_width() + 12
        badge_y = iy + (name_surf.get_height() - badge_h) // 2
        badge_rect = pygame.Rect(badge_x, badge_y, badge_w, badge_h)
        pygame.draw.rect(self.surface, cat_col, badge_rect, border_radius=6)
        self.surface.blit(badge_text, (badge_x + bp_x, badge_y + bp_y))

        # ── Description (word-wrapped, max 2 lines) ───────────────────────
        desc_y = iy + name_surf.get_height() + 10
        self._blit_wrapped(
            tool["description"],
            self.fonts["small"],
            self.P["text_dim"],
            ix,
            desc_y,
            iw,
            max_lines=2,
        )

        # ── Status badge (bottom-right corner of card) ────────────────────
        self._draw_status_badge(status, rect)

    def _blit_wrapped(
        self,
        text: str,
        font: pygame.font.Font,
        colour,
        x: int,
        y: int,
        max_width: int,
        max_lines: int = 2,
    ):
        """Render *text* word-wrapped to *max_width*, up to *max_lines* lines."""
        words = text.split()
        lines: list[str] = []
        current = ""
        for word in words:
            candidate = (current + " " + word).strip()
            if font.size(candidate)[0] <= max_width:
                current = candidate
            else:
                if current:
                    lines.append(current)
                current = word
        if current:
            lines.append(current)

        line_h = font.get_linesize()
        for i, line in enumerate(lines[:max_lines]):
            self.surface.blit(font.render(line, True, colour), (x, y + i * line_h))

    def _draw_status_badge(self, status: str, card_rect: pygame.Rect):
        """Draw a coloured status pill at the bottom-right of *card_rect*."""
        # Animated dots: 0–3 dots cycling ~twice per second
        dot_count = int(time.time() * 2.0) % 4

        if status == STATUS_INSTALLED:
            label = "Installed \u2713"  # ✓
            bg_col = (28, 120, 56)
            fg_col = (170, 255, 170)
        elif status == STATUS_INSTALLING:
            label = "Installing" + "." * dot_count
            bg_col = (120, 96, 18)
            fg_col = (255, 228, 90)
        elif status == STATUS_FAILED:
            label = "Failed \u2717"  # ✗
            bg_col = (120, 28, 28)
            fg_col = (255, 150, 150)
        elif status == STATUS_CHECKING:
            label = "Checking\u2026"  # …
            bg_col = (36, 36, 72)
            fg_col = self.P["text_dim"]
        else:  # STATUS_NOT_INSTALLED
            label = "Not Installed"
            bg_col = (32, 32, 52)
            fg_col = self.P["text_dim"]

        badge_font = self.fonts["tiny"]
        text_surf = badge_font.render(label, True, fg_col)
        pad_x, pad_y = 10, 5
        bw = text_surf.get_width() + pad_x * 2
        bh = text_surf.get_height() + pad_y * 2
        bx = card_rect.right - bw - CARD_SIDE_PAD
        by = card_rect.bottom - bh - 12
        badge_rect = pygame.Rect(bx, by, bw, bh)
        pygame.draw.rect(self.surface, bg_col, badge_rect, border_radius=6)
        self.surface.blit(text_surf, (bx + pad_x, by + pad_y))

    def _draw_empty(self, W: int, H: int):
        mid_y = (H + HEADER_H + TAB_BAR_H) // 2
        msg = "No tools in this category."
        t = self.fonts["heading"].render(msg, True, self.P["text_dim"])
        self.surface.blit(t, (W // 2 - t.get_width() // 2, mid_y - t.get_height() // 2))

    def _draw_footer(self, W: int, H: int):
        hints = [
            ("Enter / A", "Install"),
            ("Tab", "Filter"),
            ("Esc / B", "Back"),
            ("\u2191\u2193\u2190\u2192", "Navigate"),  # ↑↓←→
        ]
        surf = pygame.Surface((W, FOOTER_H), pygame.SRCALPHA)
        surf.fill((8, 8, 18, 200))
        self.surface.blit(surf, (0, H - FOOTER_H))

        cx = GRID_PAD_X
        fy_base = H - FOOTER_H
        for key_label, action_label in hints:
            ks = self.fonts["tiny"].render(key_label, True, self.P["accent"])
            ss = self.fonts["tiny"].render(" \u2192 ", True, self.P["text_dim"])  # →
            ls = self.fonts["tiny"].render(action_label, True, self.P["text_dim"])
            fy = fy_base + (FOOTER_H - ks.get_height()) // 2
            self.surface.blit(ks, (cx, fy))
            cx += ks.get_width()
            self.surface.blit(ss, (cx, fy))
            cx += ss.get_width()
            self.surface.blit(ls, (cx, fy))
            cx += ls.get_width() + 32

    def _draw_notification(self, W: int, H: int):
        alpha = int(min(1.0, self._notify_timer) * 210)
        surf = pygame.Surface((W, 40), pygame.SRCALPHA)
        surf.fill((18, 18, 56, alpha))
        ny = H - FOOTER_H - 40 - 6
        self.surface.blit(surf, (0, ny))
        t = self.fonts["small"].render(self._notify_text, True, self.P["text"])
        self.surface.blit(
            t, (W // 2 - t.get_width() // 2, ny + (40 - t.get_height()) // 2)
        )
