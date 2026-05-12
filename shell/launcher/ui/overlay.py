"""
OpenGame OS — In-Game Overlay
Triggered by Guide + Start controller combo (or F1 keyboard shortcut).
Shows: FPS counter, RAM usage bar, CPU/GPU temperature & usage,
       network activity, quick volume control, quick brightness control,
       and a "Return to Launcher" button.
"""

from __future__ import annotations

import logging
import time
from typing import TYPE_CHECKING

import pygame

if TYPE_CHECKING:
    from core.system_monitor import SystemMonitor

log = logging.getLogger("launcher.overlay")

# ── XInput button indices ─────────────────────────────────────────────────────
BTN_A = 0
BTN_B = 1
BTN_LB = 4
BTN_RB = 5

AXIS_LX = 0
AXIS_LY = 1
AXIS_DEAD = 0.35

# ── Layout ────────────────────────────────────────────────────────────────────
PANEL_W = 420
PANEL_PAD = 24
ROW_H = 38
SECTION_H = 28
CORNER = 14
BAR_H = 10

# Thresholds for colour coding
TEMP_WARN = 75  # °C
TEMP_CRIT = 90
LOAD_WARN = 75  # %
LOAD_CRIT = 90


def _bar_colour(pct: float, palette: dict) -> tuple:
    if pct >= LOAD_CRIT / 100:
        return palette["danger"]
    if pct >= LOAD_WARN / 100:
        return palette["warning"]
    return palette["success"]


def _temp_colour(temp: float, palette: dict) -> tuple:
    if temp >= TEMP_CRIT:
        return palette["danger"]
    if temp >= TEMP_WARN:
        return palette["warning"]
    return palette["success"]


class QuickAction:
    """One row in the quick-actions list (volume / brightness / return)."""

    def __init__(self, label: str, key: str, lo: int, hi: int, step: int, val: int):
        self.label = label
        self.key = key
        self.lo, self.hi, self.step = lo, hi, step
        self.value = val

    def inc(self):
        self.value = min(self.hi, self.value + self.step)

    def dec(self):
        self.value = max(self.lo, self.value - self.step)


class Overlay:
    """
    Semi-transparent fullscreen overlay drawn on top of whatever screen
    (launcher or game) is currently active.

    The overlay is pinned to the top-right corner of the display.
    """

    def __init__(self, surface, fonts, monitor: "SystemMonitor", state, palette: dict):
        self.surface = surface
        self.fonts = fonts
        self.monitor = monitor
        self.state = state
        self.P = palette

        self._fps_history: list[float] = []
        self._fps_display = 0.0
        self._last_frame = time.perf_counter()
        self._frame_count = 0

        # Quick actions (volume, brightness)
        self._actions = [
            QuickAction("Volume", "volume", 0, 100, 5, 80),
            QuickAction("Brightness", "brightness", 10, 100, 5, 80),
        ]
        self._sel_action = 0  # index into _actions

        # Animation: slide-in from the right
        self._slide = 0.0  # 0 = hidden, 1 = fully shown
        self._visible_prev = False

        # Stats snapshot (updated every 0.5 s from monitor thread)
        self._stats: dict = {}
        self._stats_timer = 0.0
        self._REFRESH = 0.5  # seconds between stat refreshes

    # ── Update ────────────────────────────────────────────────────────────────

    def update(self, dt: float):
        # Slide animation
        target = 1.0 if self.state.overlay_visible else 0.0
        self._slide += (target - self._slide) * min(1.0, dt * 16.0)

        # FPS counter
        now = time.perf_counter()
        self._frame_count += 1
        elapsed = now - self._last_frame
        if elapsed >= 0.25:
            self._fps_display = self._frame_count / elapsed
            self._frame_count = 0
            self._last_frame = now

        # Refresh stats every REFRESH seconds
        self._stats_timer -= dt
        if self._stats_timer <= 0:
            self._stats = self.monitor.snapshot()
            self._stats_timer = self._REFRESH

    # ── Input ─────────────────────────────────────────────────────────────────

    def handle_button(self, event):
        btn = event.button
        if btn == BTN_LB:
            self._sel_action = max(0, self._sel_action - 1)
        elif btn == BTN_RB:
            self._sel_action = min(len(self._actions) - 1, self._sel_action + 1)
        elif btn == BTN_A:
            # Return to launcher (dismiss overlay, stay on home)
            self.state.overlay_visible = False
            self.state.current_screen = "home"
        elif btn == BTN_B:
            self.state.overlay_visible = False

    # ── Draw ──────────────────────────────────────────────────────────────────

    def draw(self):
        if self._slide < 0.01:
            return

        W, H = self.surface.get_size()
        panel_x = int(W - PANEL_W * self._slide)
        panel_y = 0

        # ── Full-height semi-transparent background ──
        bg = pygame.Surface((PANEL_W, H), pygame.SRCALPHA)
        bg.fill((6, 6, 16, int(230 * self._slide)))
        self.surface.blit(bg, (panel_x, panel_y))

        # Left-side border accent line
        pygame.draw.line(self.surface, self.P["accent"], (panel_x, 0), (panel_x, H), 2)

        y = PANEL_PAD

        # ── Header ──
        y = self._draw_label(
            "⬡ OpenGame OS", panel_x, y, bold=True, colour=self.P["accent"]
        )
        y += 6

        # ── FPS ──
        fps_col = (
            self.P["danger"]
            if self._fps_display < 30
            else self.P["warning"]
            if self._fps_display < 55
            else self.P["success"]
        )
        y = self._draw_stat_row(
            "FPS", f"{self._fps_display:5.1f}", panel_x, y, value_colour=fps_col
        )

        # ── CPU ──
        y += 6
        y = self._draw_section("CPU", panel_x, y)

        cpu_pct = self._stats.get("cpu_usage_pct", 0.0)
        cpu_temp = self._stats.get("cpu_temp_c", 0.0)
        y = self._draw_bar_row(
            "Usage",
            cpu_pct / 100.0,
            panel_x,
            y,
            f"{cpu_pct:.0f}%",
            _bar_colour(cpu_pct / 100, self.P),
        )
        y = self._draw_stat_row(
            "Temp",
            f"{cpu_temp:.0f} °C",
            panel_x,
            y,
            value_colour=_temp_colour(cpu_temp, self.P),
        )

        per_core = self._stats.get("cpu_per_core_pct", [])
        if per_core:
            y = self._draw_core_grid(per_core, panel_x, y)

        # ── RAM ──
        y += 6
        y = self._draw_section("RAM", panel_x, y)
        ram_used = self._stats.get("ram_used_mb", 0)
        ram_total = self._stats.get("ram_total_mb", 1)
        ram_pct = ram_used / max(1, ram_total)
        y = self._draw_bar_row(
            "Used",
            ram_pct,
            panel_x,
            y,
            f"{ram_used // 1024:.1f} / {ram_total // 1024:.1f} GB",
            _bar_colour(ram_pct, self.P),
        )

        # ── GPU ──
        y += 6
        y = self._draw_section("GPU", panel_x, y)
        gpu_pct = self._stats.get("gpu_usage_pct", 0.0)
        gpu_temp = self._stats.get("gpu_temp_c", 0.0)
        gpu_vram_used = self._stats.get("gpu_vram_used_mb", 0)
        gpu_vram_total = self._stats.get("gpu_vram_total_mb", 1)
        y = self._draw_bar_row(
            "Usage",
            gpu_pct / 100.0,
            panel_x,
            y,
            f"{gpu_pct:.0f}%",
            _bar_colour(gpu_pct / 100, self.P),
        )
        y = self._draw_stat_row(
            "Temp",
            f"{gpu_temp:.0f} °C",
            panel_x,
            y,
            value_colour=_temp_colour(gpu_temp, self.P),
        )
        if gpu_vram_total > 1:
            vram_pct = gpu_vram_used / gpu_vram_total
            y = self._draw_bar_row(
                "VRAM",
                vram_pct,
                panel_x,
                y,
                f"{gpu_vram_used} / {gpu_vram_total} MB",
                _bar_colour(vram_pct, self.P),
            )

        # ── Network ──
        y += 6
        y = self._draw_section("Network", panel_x, y)
        net_rx = self._stats.get("net_rx_kbps", 0.0)
        net_tx = self._stats.get("net_tx_kbps", 0.0)
        y = self._draw_stat_row("↓ RX", _fmt_net(net_rx), panel_x, y)
        y = self._draw_stat_row("↑ TX", _fmt_net(net_tx), panel_x, y)

        # ── Quick actions ──
        y += 10
        y = self._draw_section("Quick Settings", panel_x, y)
        for i, action in enumerate(self._actions):
            selected = i == self._sel_action
            y = self._draw_quick_action(action, selected, panel_x, y)

        # ── Footer hint ──
        H2 = self.surface.get_height()
        hint_surf = self.fonts["tiny"].render(
            "B=Close  A=Launcher  LB/RB=Select  ←/→=Adjust", True, self.P["text_dim"]
        )
        self.surface.blit(
            hint_surf, (panel_x + PANEL_PAD, H2 - hint_surf.get_height() - 12)
        )

    # ── Drawing helpers ───────────────────────────────────────────────────────

    def _draw_label(
        self, text: str, px: int, y: int, bold: bool = False, colour=None
    ) -> int:
        font = self.fonts["hud"] if bold else self.fonts["small"]
        col = colour or self.P["text"]
        surf = font.render(text, True, col)
        self.surface.blit(surf, (px + PANEL_PAD, y))
        return y + surf.get_height() + 4

    def _draw_section(self, label: str, px: int, y: int) -> int:
        surf = self.fonts["tiny"].render(label.upper(), True, self.P["accent"])
        self.surface.blit(surf, (px + PANEL_PAD, y))
        line_y = y + surf.get_height() // 2
        pygame.draw.line(
            self.surface,
            self.P["accent_dim"],
            (px + PANEL_PAD + surf.get_width() + 6, line_y),
            (px + PANEL_W - PANEL_PAD, line_y),
            1,
        )
        return y + surf.get_height() + 4

    def _draw_stat_row(
        self, label: str, value: str, px: int, y: int, value_colour=None
    ) -> int:
        lsurf = self.fonts["tiny"].render(label + ":", True, self.P["text_dim"])
        vsurf = self.fonts["tiny"].render(value, True, value_colour or self.P["text"])
        self.surface.blit(lsurf, (px + PANEL_PAD, y))
        self.surface.blit(vsurf, (px + PANEL_W - PANEL_PAD - vsurf.get_width(), y))
        return y + max(lsurf.get_height(), vsurf.get_height()) + 3

    def _draw_bar_row(
        self, label: str, pct: float, px: int, y: int, value_str: str, bar_colour: tuple
    ) -> int:
        y = self._draw_stat_row(label, value_str, px, y)
        bar_x = px + PANEL_PAD
        bar_w = PANEL_W - 2 * PANEL_PAD
        bar_r = pygame.Rect(bar_x, y, bar_w, BAR_H)
        fill_r = pygame.Rect(bar_x, y, int(bar_w * max(0.0, min(1.0, pct))), BAR_H)
        pygame.draw.rect(self.surface, self.P["card_bg"], bar_r, border_radius=4)
        pygame.draw.rect(self.surface, bar_colour, fill_r, border_radius=4)
        pygame.draw.rect(
            self.surface, self.P["accent_dim"], bar_r, width=1, border_radius=4
        )
        return y + BAR_H + 5

    def _draw_core_grid(self, cores: list[float], px: int, y: int) -> int:
        """Draw a compact per-core usage bar grid."""
        n = len(cores)
        cols = min(8, n)
        rows = (n + cols - 1) // cols
        cell_w = (PANEL_W - 2 * PANEL_PAD) // cols
        cell_h = 14
        gap = 3

        for i, pct in enumerate(cores):
            r = i // cols
            c = i % cols
            bx = px + PANEL_PAD + c * cell_w
            by = y + r * (cell_h + gap)
            col = _bar_colour(pct / 100, self.P)
            fill = int(cell_w * pct / 100)
            bg_r = pygame.Rect(bx, by, cell_w - 2, cell_h)
            fi_r = pygame.Rect(bx, by, fill, cell_h)
            pygame.draw.rect(self.surface, self.P["card_bg"], bg_r, border_radius=2)
            pygame.draw.rect(self.surface, col, fi_r, border_radius=2)

        return y + rows * (cell_h + gap) + 4

    def _draw_quick_action(
        self, action: QuickAction, selected: bool, px: int, y: int
    ) -> int:
        r = pygame.Rect(px + PANEL_PAD - 4, y, PANEL_W - 2 * PANEL_PAD + 8, ROW_H)
        bg = self.P["card_hover"] if selected else self.P["card_bg"]
        pygame.draw.rect(self.surface, bg, r, border_radius=6)
        if selected:
            pygame.draw.rect(
                self.surface, self.P["accent"], r, width=1, border_radius=6
            )

        lsurf = self.fonts["small"].render(action.label, True, self.P["text"])
        self.surface.blit(lsurf, (r.x + 8, r.y + (ROW_H - lsurf.get_height()) // 2))

        # Value + bar
        vsurf = self.fonts["small"].render(
            f"{action.value}%",
            True,
            self.P["accent"] if selected else self.P["text_dim"],
        )
        vx = r.right - 8 - vsurf.get_width()
        self.surface.blit(vsurf, (vx, r.y + (ROW_H - vsurf.get_height()) // 2))

        # Mini bar
        bar_x = r.x + 8 + lsurf.get_width() + 8
        bar_w = vx - bar_x - 8
        bar_y = r.y + (ROW_H - BAR_H) // 2
        pct = action.value / max(1, action.hi)
        bar_r = pygame.Rect(bar_x, bar_y, bar_w, BAR_H)
        fil_r = pygame.Rect(bar_x, bar_y, int(bar_w * pct), BAR_H)
        pygame.draw.rect(self.surface, self.P["card_bg"], bar_r, border_radius=3)
        pygame.draw.rect(self.surface, self.P["accent"], fil_r, border_radius=3)

        if selected:
            # Arrow hints
            la = self.fonts["tiny"].render("◀", True, self.P["text_dim"])
            ra = self.fonts["tiny"].render("▶", True, self.P["text_dim"])
            self.surface.blit(la, (bar_x - la.get_width() - 2, bar_y - 1))
            self.surface.blit(ra, (vx + vsurf.get_width() + 2, bar_y - 1))

        return y + ROW_H + 6


# ── Helpers ───────────────────────────────────────────────────────────────────


def _fmt_net(kbps: float) -> str:
    if kbps >= 1024:
        return f"{kbps / 1024:.1f} MB/s"
    return f"{kbps:.0f} KB/s"
