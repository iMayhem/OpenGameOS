"""
OpenGame OS — Home Screen
Game grid with cover art, category tabs, controller/keyboard navigation,
animated selection highlight, and search bar.
"""

from __future__ import annotations

import logging
import math
import os
import subprocess
import time
from typing import TYPE_CHECKING

import pygame
from pygame.locals import (
    K_BACKSPACE,
    K_DOWN,
    K_ESCAPE,
    K_F2,
    K_F3,
    K_F4,
    K_LEFT,
    K_RETURN,
    K_RIGHT,
    K_SPACE,
    K_TAB,
    K_UP,
    KMOD_SHIFT,
    K_b,
    K_s,
)

from ui.game_card import GameCard

if TYPE_CHECKING:
    from core.game_library import GameEntry, GameLibrary
    from core.game_runner import GameRunner

log = logging.getLogger("launcher.home_screen")

# ── XInput / SDL button indices ───────────────────────────────────────────────
BTN_A = 0  # Cross / A
BTN_B = 1  # Circle / B
BTN_X = 2  # Square / X
BTN_Y = 3  # Triangle / Y
BTN_LB = 4
BTN_RB = 5
BTN_BACK = 6
BTN_START = 7
BTN_LSTICK = 8
BTN_RSTICK = 9
BTN_GUIDE = 10

AXIS_LX = 0  # Left thumbstick X
AXIS_LY = 1  # Left thumbstick Y
AXIS_RX = 3
AXIS_RY = 4

AXIS_DEAD = 0.4  # Dead-zone threshold
REPEAT_DELAY = 0.35  # seconds before axis key-repeat fires
REPEAT_RATE = 0.12  # seconds between repeats

# ── Categories ────────────────────────────────────────────────────────────────
CATEGORIES = ["All", "Recent", "Installed", "Streaming", "Favourites"]

# ── Layout constants ─────────────────────────────────────────────────────────
CARD_W = 220
CARD_H = 310
GRID_PAD_X = 60
GRID_PAD_Y = 30
GRID_GAP_X = 24
GRID_GAP_Y = 28
HEADER_H = 120  # height reserved for logo + category tabs
TAB_BAR_H = 48
SCROLL_SPEED = 400  # pixels/sec


class HomeScreen:
    """
    Full home-screen view.
    Renders:  header bar → category tabs → game grid → footer hints
    """

    def __init__(
        self,
        surface,
        fonts,
        library: "GameLibrary",
        runner: "GameRunner",
        state,
        palette: dict,
    ):
        self.surface = surface
        self.fonts = fonts
        self.library = library
        self.runner = runner
        self.state = state
        self.P = palette

        self._build_assets()

        # ── Category & selection state ──
        self.category_index = 0  # selected tab index
        self.selected_index = 0  # selected card index (flat in current view)
        self.scroll_y = 0.0
        self.target_scroll_y = 0.0

        # ── Axis repeat timing ──
        self._axis_x_accum = 0.0
        self._axis_y_accum = 0.0
        self._axis_x_dir = 0
        self._axis_y_dir = 0

        # ── Search ──
        self.search_active = False
        self.search_text = ""

        # ── Notification banner ──
        self._notify_text = ""
        self._notify_timer = 0.0

        # ── Animation ──
        self._selection_glow = 0.0  # 0.0 → 1.0, pulsing

        # ── Mouse hit-test cache ──
        self._card_rects: list = []  # list of (pygame.Rect, flat_index)
        self._tab_rects: list = []  # list of (pygame.Rect, tab_index)
        self._hover_index = -1  # flat card index under the cursor, or -1

        # ── Live mode detection ──
        # Checked once at startup. True when booted from a live USB
        # (i.e. "boot=live" is present in /proc/cmdline).
        self._is_live = self._detect_live_mode()
        self._install_btn_rect: pygame.Rect | None = None

        self._rebuild_cards()

    # ── Asset helpers ─────────────────────────────────────────────────────────

    def _build_assets(self):
        assets = os.path.join(os.path.dirname(__file__), "..", "assets")

        # Background
        bg_path = os.path.join(assets, "background.png")
        if os.path.isfile(bg_path):
            raw = pygame.image.load(bg_path).convert()
            W, H = self.surface.get_size()
            self._bg = pygame.transform.smoothscale(raw, (W, H))
        else:
            self._bg = None

        # Logo
        logo_path = os.path.join(assets, "logo.png")
        if os.path.isfile(logo_path):
            raw = pygame.image.load(logo_path).convert_alpha()
            self._logo = pygame.transform.smoothscale(raw, (180, 48))
        else:
            self._logo = None

        # Default cover fallback
        cover_path = os.path.join(assets, "default_cover.png")
        if os.path.isfile(cover_path):
            self._default_cover = pygame.transform.smoothscale(
                pygame.image.load(cover_path).convert_alpha(),
                (CARD_W - 16, CARD_H - 80),
            )
        else:
            self._default_cover = None

    # ── Card building ─────────────────────────────────────────────────────────

    def _rebuild_cards(self):
        """Filter library by current category and rebuild GameCard list."""
        cat = CATEGORIES[self.category_index]
        games = self._filtered_games(cat)

        W = self.surface.get_width()
        cols = max(1, (W - 2 * GRID_PAD_X + GRID_GAP_X) // (CARD_W + GRID_GAP_X))

        self.cols = cols
        self.cards = []
        for i, entry in enumerate(games):
            col = i % cols
            row = i // cols
            x = GRID_PAD_X + col * (CARD_W + GRID_GAP_X)
            y = HEADER_H + TAB_BAR_H + GRID_PAD_Y + row * (CARD_H + GRID_GAP_Y)
            card = GameCard(
                rect=pygame.Rect(x, y, CARD_W, CARD_H),
                entry=entry,
                default_cover=self._default_cover,
                fonts=self.fonts,
                palette=self.P,
            )
            self.cards.append(card)

        # Clamp selection
        if self.cards:
            self.selected_index = min(self.selected_index, len(self.cards) - 1)
        else:
            self.selected_index = 0

        self.scroll_y = 0.0
        self.target_scroll_y = 0.0

    def _filtered_games(self, category: str) -> list:
        """Return games matching the current category and search query."""
        games = self.library.games

        if category == "Recent":
            games = sorted(games, key=lambda g: g.last_played or 0, reverse=True)[:40]
        elif category == "Installed":
            games = [g for g in games if g.installed]
        elif category == "Streaming":
            games = [g for g in games if g.streaming]
        elif category == "Favourites":
            games = [g for g in games if g.favourite]

        if self.search_text:
            q = self.search_text.lower()
            games = [g for g in games if q in g.name.lower()]

        return games

    # ── Geometry helpers ──────────────────────────────────────────────────────

    def _visible_rect(self, card: "GameCard") -> pygame.Rect:
        r = card.rect.copy()
        r.y -= int(self.scroll_y)
        return r

    def _ensure_selected_visible(self):
        if not self.cards:
            return
        card = self.cards[self.selected_index]
        vy = card.rect.y - int(self.scroll_y)
        H = self.surface.get_height()
        top = HEADER_H + TAB_BAR_H
        bot = H - 60

        if vy < top:
            self.target_scroll_y -= (top - vy) + GRID_GAP_Y
        elif vy + CARD_H > bot:
            self.target_scroll_y += (vy + CARD_H - bot) + GRID_GAP_Y

        self.target_scroll_y = max(0.0, self.target_scroll_y)

    # ── Navigation ────────────────────────────────────────────────────────────

    def _move_selection(self, dx: int, dy: int):
        if not self.cards:
            return
        n = len(self.cards)
        col = self.selected_index % self.cols
        row = self.selected_index // self.cols

        new_col = col + dx
        new_row = row + dy

        rows = math.ceil(n / self.cols)

        new_col = max(0, min(self.cols - 1, new_col))
        new_row = max(0, min(rows - 1, new_row))

        candidate = new_row * self.cols + new_col
        # Snap to last card if candidate overshoots
        if candidate >= n:
            candidate = n - 1

        self.selected_index = candidate
        self._ensure_selected_visible()

    def _change_category(self, delta: int):
        self.category_index = (self.category_index + delta) % len(CATEGORIES)
        self.selected_index = 0
        self._rebuild_cards()

    def _launch_selected(self):
        if not self.cards:
            return
        entry = self.cards[self.selected_index].entry
        log.info("Launching: %s", entry.name)
        self._notify("Launching %s…" % entry.name)
        self.runner.launch(entry)

    def _notify(self, text: str, duration: float = 3.0):
        self._notify_text = text
        self._notify_timer = duration

    def _detect_live_mode(self) -> bool:
        """Return True if the kernel command line contains 'boot=live'.

        This is the canonical indicator that we are running from a live USB.
        The installer button is only shown when this returns True so that
        installed-system users never see it accidentally.
        """
        try:
            cmdline = open("/proc/cmdline").read()
            return "boot=live" in cmdline
        except Exception:
            return False

    def _launch_installer(self):
        """Spawn the graphical installer as a separate process.

        The installer is expected to be installed at
        /opt/ogos-installer/graphical-installer.py on the live medium.
        We use Popen so the launcher remains running (the user can cancel
        the installer and return to the live session if they wish).
        """
        installer_path = "/opt/ogos-installer/graphical-installer.py"
        log.info("Launching installer: %s", installer_path)
        try:
            subprocess.Popen(["python3", installer_path])
            self._notify("Installer launched — see the new window.")
        except Exception as exc:
            log.error("Failed to launch installer: %s", exc)
            self._notify("Could not start installer: " + str(exc))

    # ── Input handlers ────────────────────────────────────────────────────────

    def handle_keydown(self, event):
        key = event.key

        # ── Search mode ──
        if self.search_active:
            if key == K_RETURN:
                self.search_active = False
                self._rebuild_cards()
            elif key == K_BACKSPACE:
                self.search_text = self.search_text[:-1]
                self._rebuild_cards()
            elif key == K_ESCAPE:
                self.search_active = False
                self.search_text = ""
                self._rebuild_cards()
            elif event.unicode and event.unicode.isprintable():
                self.search_text += event.unicode
                self._rebuild_cards()
            return

        if key == K_UP:
            self._move_selection(0, -1)
        elif key == K_DOWN:
            self._move_selection(0, 1)
        elif key == K_LEFT:
            self._move_selection(-1, 0)
        elif key == K_RIGHT:
            self._move_selection(1, 0)
        elif key in (K_RETURN, K_SPACE):
            self._launch_selected()
        elif key == K_TAB:
            shift = bool(event.mod & KMOD_SHIFT)
            if shift:
                # Shift+Tab goes to settings
                self.state.current_screen = self.state.SCREEN_SETTINGS
            else:
                self._change_category(1)
        elif key == K_s:
            self.search_active = True
        elif key == K_F2:
            # F2 opens network screen
            self.state.current_screen = self.state.SCREEN_NETWORK
        elif key == K_F3:
            # F3 opens store screen
            self.state.current_screen = self.state.SCREEN_STORE
        elif key == K_F4:
            # F4 opens Game Store (or installer in live mode)
            if self._is_live:
                self._launch_installer()
            else:
                self.state.current_screen = self.state.SCREEN_GAME_STORE
        elif key == K_b:
            # B key opens settings
            self.state.current_screen = self.state.SCREEN_SETTINGS

    def handle_button(self, event):
        btn = event.button

        if btn == BTN_A:
            self._launch_selected()
        elif btn == BTN_B:
            # Go to settings (B = back/menu in launcher context)
            self.state.current_screen = self.state.SCREEN_SETTINGS
        elif btn == BTN_LB:
            self._change_category(-1)
        elif btn == BTN_RB:
            self._change_category(1)
        elif btn == BTN_Y:
            # Toggle favourite
            if self.cards:
                entry = self.cards[self.selected_index].entry
                entry.favourite = not entry.favourite
                self._notify(
                    ("Added to" if entry.favourite else "Removed from")
                    + " Favourites: "
                    + entry.name
                )

    def handle_button_up(self, event):
        pass  # reserved for future hold actions

    def handle_axis(self, event):
        """Convert thumbstick motion to directional moves with dead-zone + repeat."""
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
        hx, hy = event.value  # (x, y) where y is flipped: +1 = up
        if hx != 0:
            self._move_selection(hx, 0)
        if hy != 0:
            self._move_selection(0, -hy)  # invert Y for screen coords

    # ── Mouse handlers ────────────────────────────────────────────────────────────────────

    def handle_mouse_motion(self, x: int, y: int):
        """Hover: find which game card the cursor is over."""
        for rect, idx in self._card_rects:
            if rect.collidepoint(x, y):
                self._hover_index = idx
                return
        self._hover_index = -1

    def handle_mouse_button(self, button: int, x: int, y: int):
        """Click: first click selects; clicking the already-selected card launches it."""
        if button == 1:  # left click only
            # ── Install to Disk button (live mode only) ──
            if self._is_live and self._install_btn_rect is not None:
                if self._install_btn_rect.collidepoint(x, y):
                    self._launch_installer()
                    return

            # Check card grid first
            for rect, idx in self._card_rects:
                if rect.collidepoint(x, y):
                    if self.selected_index == idx:
                        self._launch_selected()
                    else:
                        self.selected_index = idx
                        self._ensure_selected_visible()
                    return
            # Check tab bar
            for rect, tab_idx in self._tab_rects:
                if rect.collidepoint(x, y):
                    self.category_index = tab_idx
                    self.selected_index = 0
                    self._rebuild_cards()
                    return

    def handle_mouse_wheel(self, dy: int):
        """Scroll the game grid (dy > 0 = scroll up)."""
        self.target_scroll_y = max(0.0, self.target_scroll_y - dy * 40)

    def handle_mouse_button_up(self, button: int, x: int, y: int):
        pass  # reserved for future drag / hold actions

    # ── Update ────────────────────────────────────────────────────────────────────────────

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

        # Glow pulse
        self._selection_glow = (math.sin(time.time() * 3.0) + 1.0) / 2.0

        # Notification timer
        if self._notify_timer > 0:
            self._notify_timer -= dt

        # Card hover states
        for i, card in enumerate(self.cards):
            card.selected = i == self.selected_index

    # ── Draw ──────────────────────────────────────────────────────────────────

    def draw(self):
        W, H = self.surface.get_size()

        # ── Background ──
        if self._bg:
            self.surface.blit(self._bg, (0, 0))
        else:
            # Subtle gradient fallback
            for y in range(0, H, 4):
                alpha = int(40 * y / H)
                pygame.draw.rect(
                    self.surface, (20 + alpha, 20 + alpha, 35 + alpha), (0, y, W, 4)
                )

        # ── Header bar ──
        self._draw_header(W)

        # ── Category tabs ──
        self._draw_tabs(W)

        # ── Game grid (clipped to below header) ──
        clip = pygame.Rect(0, HEADER_H + TAB_BAR_H, W, H - HEADER_H - TAB_BAR_H - 50)
        self.surface.set_clip(clip)

        self._card_rects = []
        if self.cards:
            for i, card in enumerate(self.cards):
                vis_rect = self._visible_rect(card)
                if vis_rect.bottom < HEADER_H + TAB_BAR_H:
                    continue
                if vis_rect.top > H:
                    break
                glow = self._selection_glow if i == self.selected_index else 0.0
                card.draw(self.surface, vis_rect, glow)
                self._card_rects.append((vis_rect.copy(), i))
                # Subtle hover highlight (distinct from the accent selected border)
                if i == self._hover_index and i != self.selected_index:
                    pygame.draw.rect(
                        self.surface,
                        (200, 200, 220),
                        vis_rect,
                        width=1,
                        border_radius=12,
                    )
        else:
            self._draw_empty_state(W, H)

        self.surface.set_clip(None)

        # ── Footer hints ──
        self._draw_footer(W, H)

        # ── Search bar ──
        if self.search_active:
            self._draw_search(W, H)

        # ── Install to Disk button (live mode only) ──
        if self._is_live:
            self._draw_install_button(W)

        # ── Notification ──
        if self._notify_timer > 0:
            self._draw_notification(W, H)

    # ── Sub-draw helpers ──────────────────────────────────────────────────────

    def _draw_install_button(self, W: int):
        """Render the green 'Install to Disk' button in the top-right corner.

        The button is drawn after the header so it overlaps it slightly,
        sitting in the dead space to the right of the clock. It is only
        called when ``self._is_live`` is True.
        """
        btn_w, btn_h = 210, 44
        install_btn = pygame.Rect(W - btn_w - 10, 10, btn_w, btn_h)

        # Hover effect
        mx, my = pygame.mouse.get_pos()
        hovered = install_btn.collidepoint(mx, my)
        bg_col = (50, 220, 110) if hovered else (34, 197, 94)  # brighter on hover

        pygame.draw.rect(self.surface, bg_col, install_btn, border_radius=8)
        # Subtle dark border so it stands out on both light and dark backgrounds
        pygame.draw.rect(
            self.surface, (10, 100, 40), install_btn, width=1, border_radius=8
        )

        text = self.fonts["small"].render("⬇  Install to Disk", True, (0, 0, 0))
        self.surface.blit(text, text.get_rect(center=install_btn.center))

        # Cache the rect for hit-testing in handle_mouse_button
        self._install_btn_rect = install_btn

    def _draw_header(self, W: int):
        # Semi-transparent header background
        surf = pygame.Surface((W, HEADER_H), pygame.SRCALPHA)
        surf.fill((8, 8, 18, 220))
        self.surface.blit(surf, (0, 0))

        # Logo or text
        if self._logo:
            self.surface.blit(self._logo, (GRID_PAD_X, (HEADER_H - 48) // 2))
        else:
            t = self.fonts["title"].render("⬡ OpenGame OS", True, self.P["text"])
            self.surface.blit(t, (GRID_PAD_X, (HEADER_H - t.get_height()) // 2))

        # Clock top-right — shift left when the install button is visible
        clock_offset = 230 if self._is_live else GRID_PAD_X
        now = time.strftime("%H:%M")
        t = self.fonts["body"].render(now, True, self.P["text_dim"])
        self.surface.blit(
            t, (W - t.get_width() - clock_offset, (HEADER_H - t.get_height()) // 2)
        )

        # Divider
        pygame.draw.line(
            self.surface, self.P["accent_dim"], (0, HEADER_H - 1), (W, HEADER_H - 1), 1
        )

    def _draw_tabs(self, W: int):
        top = HEADER_H
        surf = pygame.Surface((W, TAB_BAR_H), pygame.SRCALPHA)
        surf.fill((12, 12, 22, 200))
        self.surface.blit(surf, (0, top))

        tab_w = 150
        spacing = 12
        total = len(CATEGORIES) * tab_w + (len(CATEGORIES) - 1) * spacing
        start_x = (W - total) // 2

        self._tab_rects = []
        for i, cat in enumerate(CATEGORIES):
            x = start_x + i * (tab_w + spacing)
            rect = pygame.Rect(x, top + 6, tab_w, TAB_BAR_H - 12)
            sel = i == self.category_index

            if sel:
                pygame.draw.rect(self.surface, self.P["accent"], rect, border_radius=8)
                tc = self.P["text"]
            else:
                pygame.draw.rect(self.surface, self.P["card_bg"], rect, border_radius=8)
                tc = self.P["text_dim"]

            pygame.draw.rect(
                self.surface,
                self.P["accent"] if sel else self.P["accent_dim"],
                rect,
                width=1,
                border_radius=8,
            )

            label = self.fonts["small"].render(cat, True, tc)
            lx = rect.x + (rect.width - label.get_width()) // 2
            ly = rect.y + (rect.height - label.get_height()) // 2
            self.surface.blit(label, (lx, ly))
            self._tab_rects.append((rect.copy(), i))

    def _draw_empty_state(self, W: int, H: int):
        lines = [
            "No games found.",
            "Add games to ~/.opengameos/games/ or install via Steam/Heroic.",
        ]
        cy = (H + HEADER_H + TAB_BAR_H) // 2
        for i, line in enumerate(lines):
            font = self.fonts["heading"] if i == 0 else self.fonts["body"]
            col = self.P["text"] if i == 0 else self.P["text_dim"]
            t = font.render(line, True, col)
            self.surface.blit(t, (W // 2 - t.get_width() // 2, cy + i * 36))

    def _draw_footer(self, W: int, H: int):
        hints = [
            ("A / Enter", "Launch"),
            ("B / F2", "Settings"),
            ("LB / RB", "Category"),
            ("Y", "Favourite"),
            ("S", "Search"),
            ("F1", "Overlay"),
        ]
        # Append live-mode hint at the end so it only appears when relevant
        if self._is_live:
            hints.append(("F4", "Install"))
        surf = pygame.Surface((W, 50), pygame.SRCALPHA)
        surf.fill((8, 8, 18, 200))
        self.surface.blit(surf, (0, H - 50))

        cx = GRID_PAD_X
        for key, label in hints:
            key_surf = self.fonts["tiny"].render(key, True, self.P["accent"])
            sep_surf = self.fonts["tiny"].render(" → ", True, self.P["text_dim"])
            lab_surf = self.fonts["tiny"].render(label, True, self.P["text_dim"])

            y = H - 50 + (50 - key_surf.get_height()) // 2
            self.surface.blit(key_surf, (cx, y))
            cx += key_surf.get_width()
            self.surface.blit(sep_surf, (cx, y))
            cx += sep_surf.get_width()
            self.surface.blit(lab_surf, (cx, y))
            cx += lab_surf.get_width() + 30

    def _draw_search(self, W: int, H: int):
        box_w, box_h = 600, 56
        bx = (W - box_w) // 2
        by = HEADER_H + TAB_BAR_H + 20

        bg = pygame.Surface((box_w, box_h), pygame.SRCALPHA)
        bg.fill((20, 20, 36, 240))
        self.surface.blit(bg, (bx, by))
        pygame.draw.rect(
            self.surface,
            self.P["accent"],
            (bx, by, box_w, box_h),
            width=2,
            border_radius=10,
        )

        prompt = self.fonts["body"].render(
            "Search: " + self.search_text + "▌", True, self.P["text"]
        )
        self.surface.blit(prompt, (bx + 16, by + (box_h - prompt.get_height()) // 2))

    def _draw_notification(self, W: int, H: int):
        alpha = min(1.0, self._notify_timer) * 220
        surf = pygame.Surface((W, 44), pygame.SRCALPHA)
        surf.fill((30, 30, 60, int(alpha)))
        y = H - 50 - 44 - 8
        self.surface.blit(surf, (0, y))
        t = self.fonts["small"].render(self._notify_text, True, self.P["text"])
        self.surface.blit(
            t, (W // 2 - t.get_width() // 2, y + (44 - t.get_height()) // 2)
        )
