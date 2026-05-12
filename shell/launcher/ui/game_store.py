"""
OpenGame OS — Game Store Screen
Browse 80+ games, search, filter by genre, view details, and install.
"""

from __future__ import annotations

import math
import os
import subprocess
import threading
import time
from typing import Optional

import pygame
from core.game_database import (
    get_all_games,
    get_by_genre,
    get_genres,
    is_installed,
    search_games,
)
from pygame.locals import (
    K_BACKSPACE,
    K_DOWN,
    K_ESCAPE,
    K_LEFT,
    K_RETURN,
    K_RIGHT,
    K_SPACE,
    K_TAB,
    K_UP,
    KMOD_SHIFT,
)

# ── Controller button indices ─────────────────────────────────────────────────
BTN_A, BTN_B, BTN_X, BTN_Y = 0, 1, 2, 3
BTN_LB, BTN_RB = 4, 5
AXIS_LX, AXIS_LY = 0, 1
AXIS_DEAD = 0.35
REPEAT_DELAY, REPEAT_RATE = 0.4, 0.1

# ── Layout constants ───────────────────────────────────────────────────────────
COLS = 4
CARD_W = 220
CARD_H = 200
CARD_GAP = 16
HEADER_H = 64
TAB_H = 46
FOOTER_H = 40
DETAIL_W = 360  # right-side detail panel width
CORNER = 10


class _InstallState:
    IDLE = "idle"
    INSTALLING = "installing"
    DONE = "done"
    FAILED = "failed"


class GameStore:
    """Main game store screen."""

    def __init__(self, surface, fonts, state, palette):
        self.surface = surface
        self.fonts = fonts
        self.state = state
        self.P = palette
        self.W, self.H = surface.get_size()

        # Data
        self._genres = get_genres()
        self._genre_idx = 0
        self._games: list[dict] = []
        self._sel = 0  # selected card index in visible list
        self._scroll_y = 0.0
        self._target_scroll = 0.0
        self._search = ""
        self._searching = False  # search bar active?

        # Detail panel
        self._detail_game: Optional[dict] = None
        self._show_detail = False

        # Install tracking  {game_id: _InstallState}
        self._install_status: dict[str, str] = {}
        self._install_log: dict[str, str] = {}
        # Download progress  {game_id: {downloaded_mb, total_mb, speed_kbs, pkg_current, pkg_total, pct}}
        self._install_progress: dict[str, dict] = {}

        # Mouse
        self._card_rects: list[tuple] = []
        self._tab_rects: list[tuple] = []
        self._hover_idx = -1
        self._hover_tab = -1
        self._btn_back_rect: Optional[pygame.Rect] = None
        self._btn_install_rect: Optional[pygame.Rect] = None
        self._btn_close_rect: Optional[pygame.Rect] = None
        self._btn_search_rect: Optional[pygame.Rect] = None

        # Axis repeat
        self._ax_x = self._ax_y = 0
        self._ax_timer = 0.0

        # Glow animation
        self._glow = 0.0

        # Notification
        self._notify = ""
        self._notify_t = 0.0

        self._rebuild()

    # ── Data helpers ──────────────────────────────────────────────────────────

    def _rebuild(self):
        genre = self._genres[self._genre_idx]
        if self._search:
            games = search_games(self._search)
        else:
            games = get_by_genre(genre)
        self._games = games
        self._sel = max(0, min(self._sel, len(games) - 1))

    def _notify_set(self, msg: str, duration: float = 3.0):
        self._notify = msg
        self._notify_t = duration

    # ── Input ─────────────────────────────────────────────────────────────────

    def handle_keydown(self, event):
        key = event.key

        # Search bar active — type into it
        if self._searching:
            if key == K_ESCAPE or key == K_RETURN:
                self._searching = False
            elif key == K_BACKSPACE:
                self._search = self._search[:-1]
                self._rebuild()
            elif event.unicode and event.unicode.isprintable():
                self._search += event.unicode
                self._rebuild()
            return

        # Detail panel open
        if self._show_detail:
            if key in (K_ESCAPE, K_BACKSPACE):
                self._show_detail = False
            elif key in (K_RETURN, K_SPACE):
                self._launch_install(self._detail_game)
            return

        # Normal navigation
        if key == K_ESCAPE:
            if self._search:
                self._search = ""
                self._rebuild()
            else:
                self.state.current_screen = self.state.SCREEN_HOME
        elif key == K_UP:
            self._move(-COLS)
        elif key == K_DOWN:
            self._move(COLS)
        elif key == K_LEFT:
            self._move(-1)
        elif key == K_RIGHT:
            self._move(1)
        elif key == K_RETURN or key == K_SPACE:
            self._open_detail()
        elif key == K_TAB:
            shift = bool(event.mod & KMOD_SHIFT)
            self._cycle_tab(-1 if shift else 1)
        elif event.unicode and event.unicode.isprintable() and not self._searching:
            # Start search
            self._searching = True
            self._search = event.unicode
            self._rebuild()

    def handle_button(self, event):
        if self._show_detail:
            if event.button == BTN_A:
                self._launch_install(self._detail_game)
            elif event.button == BTN_B:
                self._show_detail = False
            return
        if event.button == BTN_A:
            self._open_detail()
        elif event.button == BTN_B:
            self.state.current_screen = self.state.SCREEN_HOME
        elif event.button == BTN_LB:
            self._cycle_tab(-1)
        elif event.button == BTN_RB:
            self._cycle_tab(1)

    def handle_button_up(self, event):
        pass

    def handle_axis(self, event):
        if abs(event.value) > AXIS_DEAD:
            if event.axis == AXIS_LX:
                self._ax_x = 1 if event.value > 0 else -1
            elif event.axis == AXIS_LY:
                self._ax_y = 1 if event.value > 0 else -1
        else:
            if event.axis == AXIS_LX:
                self._ax_x = 0
            elif event.axis == AXIS_LY:
                self._ax_y = 0

    def handle_hat(self, event):
        dx, dy = event.value
        if dx:
            self._move(dx)
        if dy:
            self._move(-dy * COLS)

    def handle_mouse_motion(self, x, y):
        self._hover_idx = -1
        self._hover_tab = -1
        for rect, idx in self._card_rects:
            if rect.collidepoint(x, y):
                self._hover_idx = idx
                break
        for rect, ti in self._tab_rects:
            if rect.collidepoint(x, y):
                self._hover_tab = ti
                break

    def handle_mouse_button(self, button, x, y):
        if button != 1:
            return

        # Back button
        if self._btn_back_rect and self._btn_back_rect.collidepoint(x, y):
            if self._show_detail:
                self._show_detail = False
            else:
                self.state.current_screen = self.state.SCREEN_HOME
            return

        # Search button
        if self._btn_search_rect and self._btn_search_rect.collidepoint(x, y):
            self._searching = not self._searching
            return

        # Detail panel buttons
        if self._show_detail:
            if self._btn_install_rect and self._btn_install_rect.collidepoint(x, y):
                self._launch_install(self._detail_game)
                return
            if self._btn_close_rect and self._btn_close_rect.collidepoint(x, y):
                self._show_detail = False
                return

        # Tab bar
        for rect, ti in self._tab_rects:
            if rect.collidepoint(x, y):
                if self._genre_idx != ti:
                    self._genre_idx = ti
                    self._sel = 0
                    self._scroll_y = self._target_scroll = 0
                    self._rebuild()
                return

        # Cards
        for rect, idx in self._card_rects:
            if rect.collidepoint(x, y):
                if self._sel == idx:
                    self._open_detail()
                else:
                    self._sel = idx
                    self._ensure_visible()
                return

    def handle_mouse_wheel(self, dy):
        self._target_scroll = max(0, self._target_scroll - dy * (CARD_H + CARD_GAP))

    # ── Navigation helpers ────────────────────────────────────────────────────

    def _move(self, delta: int):
        n = len(self._games)
        if n == 0:
            return
        self._sel = max(0, min(n - 1, self._sel + delta))
        self._ensure_visible()

    def _cycle_tab(self, d: int):
        self._genre_idx = (self._genre_idx + d) % len(self._genres)
        self._sel = 0
        self._search = ""
        self._searching = False
        self._scroll_y = self._target_scroll = 0
        self._rebuild()

    def _open_detail(self):
        if not self._games:
            return
        self._detail_game = self._games[self._sel]
        self._show_detail = True

    def _ensure_visible(self):
        if not self._games:
            return
        grid_x0 = 24
        cols = self._visible_cols()
        row = self._sel // cols
        y_top = HEADER_H + TAB_H + row * (CARD_H + CARD_GAP) + CARD_GAP
        y_bot = y_top + CARD_H
        view_top = self._target_scroll
        view_bot = view_top + (self.H - HEADER_H - TAB_H - FOOTER_H)
        if y_top < view_top:
            self._target_scroll = max(0, y_top - CARD_GAP)
        elif y_bot > view_bot:
            self._target_scroll = (
                y_bot - (self.H - HEADER_H - TAB_H - FOOTER_H) + CARD_GAP
            )

    def _visible_cols(self) -> int:
        avail = self.W - (DETAIL_W if self._show_detail else 0) - 48
        return max(1, avail // (CARD_W + CARD_GAP))

    # ── Install / Launch ──────────────────────────────────────────────────────

    def _build_apt_cmd(self, pkg: str) -> list:
        """Build the correct apt install command based on available privileges."""
        HELPER = "/usr/local/bin/ogos-install-pkg"

        # 1. Running as root (live ISO after switch_root)
        if os.getuid() == 0:
            return ["apt-get", "install", "-y", pkg]

        # 2. Dedicated NOPASSWD helper (ogos group, installed by install-helper.sh)
        helper_ok = os.path.isfile(HELPER) and os.access(HELPER, os.X_OK)
        if helper_ok:
            no_pw = subprocess.run(
                ["sudo", "-n", HELPER, pkg], capture_output=True, timeout=3
            )
            if no_pw.returncode != 1:  # not a "password required" error
                return ["sudo", HELPER, pkg]

        # 3. Passwordless plain sudo (live OS gamer NOPASSWD:ALL)
        test = subprocess.run(["sudo", "-n", "true"], capture_output=True, timeout=3)
        if test.returncode == 0:
            return ["sudo", "apt-get", "install", "-y", pkg]

        # 4. pkexec with helper (shows polkit GUI dialog)
        if helper_ok:
            return ["pkexec", HELPER, pkg]

        # 5. Last resort — may prompt for password in background (will fail silently)
        return ["sudo", "apt-get", "install", "-y", pkg]

    def _launch_game(self, game: dict):
        """Launch an already-installed game."""
        launch = game.get("launch_cmd") or game.get("install_cmd")
        if not launch:
            self._notify_set("No launch command set for this game")
            return
        try:
            subprocess.Popen([launch] if isinstance(launch, str) else launch)
            self._notify_set(f"Launching {game['name']}...")
        except Exception as e:
            self._notify_set(f"Launch failed: {e}")

    def _launch_install(self, game: Optional[dict]):
        if not game:
            return
        gid = game["id"]
        method = game["install_method"]
        cmd = game["install_cmd"]
        installed = (
            is_installed(gid) or self._install_status.get(gid) == _InstallState.DONE
        )

        # Already installed → launch it
        if installed and method == "apt":
            self._launch_game(game)
            return

        if method == "apt":
            if self._install_status.get(gid) == _InstallState.INSTALLING:
                self._notify_set("Already installing...")
                return
            self._install_status[gid] = _InstallState.INSTALLING
            self._notify_set(f"Installing {game['name']}... (may need password)")
            apt_cmd = self._build_apt_cmd(cmd)

            # Init progress tracking
            self._install_progress[gid] = {
                "downloaded_mb": 0.0,
                "total_mb": 0.0,
                "speed_kbs": 0.0,
                "pkg_current": 0,
                "pkg_total": 0,
                "pct": 0.0,
                "status_line": "Waiting for apt...",
            }

            def _do():
                import re

                prog = self._install_progress[gid]
                try:
                    proc = subprocess.Popen(
                        apt_cmd,
                        stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT,
                        text=True,
                        bufsize=1,
                    )
                    all_output = []
                    for line in proc.stdout:
                        line = line.rstrip()
                        all_output.append(line)

                        # "Get:3 http://... package 1.2 MB [1,234 kB]"
                        m = re.search(
                            r"^Get:(?P<n>\d+)\s.*\s(?P<size>[\d,\.]+)\s*(?P<unit>kB|MB|B)\b",
                            line,
                        )
                        if m:
                            n = int(m.group("n"))
                            raw = float(m.group("size").replace(",", ""))
                            unit = m.group("unit")
                            size_mb = (
                                raw / 1024
                                if unit == "kB"
                                else raw / (1024 * 1024)
                                if unit == "B"
                                else raw
                            )
                            prog["pkg_total"] = max(prog["pkg_total"], n)
                            prog["total_mb"] += size_mb
                            prog["status_line"] = f"Queuing pkg {n}: {size_mb:.1f} MB"

                        # "Fetched 12.3 MB in 5s (2,460 kB/s)"
                        m2 = re.search(
                            r"Fetched\s+([\d\.]+)\s*(kB|MB|B)\s+in\s+[\d\.]+s\s+\(([\d\.]+)\s*(kB|MB)/s\)",
                            line,
                        )
                        if m2:
                            raw = float(m2.group(1))
                            unit = m2.group(2)
                            dl_mb = (
                                raw / 1024
                                if unit == "kB"
                                else raw / (1024 * 1024)
                                if unit == "B"
                                else raw
                            )
                            spd_raw = float(m2.group(3))
                            spd_unit = m2.group(4)
                            prog["downloaded_mb"] = dl_mb
                            prog["speed_kbs"] = (
                                spd_raw if spd_unit == "kB" else spd_raw * 1024
                            )
                            prog["pct"] = 100.0
                            prog["status_line"] = "Installing packages..."

                        # "Setting up package ..."
                        m3 = re.match(r"Setting up (\S+)", line)
                        if m3:
                            prog["pkg_current"] += 1
                            prog["status_line"] = f"Setting up {m3.group(1)}"
                            if prog["pkg_total"] > 0:
                                prog["pct"] = min(
                                    99.0, prog["pkg_current"] / prog["pkg_total"] * 100
                                )

                        # "Unpacking ..."
                        m4 = re.match(r"Unpacking (\S+)", line)
                        if m4:
                            prog["status_line"] = f"Unpacking {m4.group(1)}..."

                    proc.wait(timeout=300)
                    rc = proc.returncode

                    if rc == 0:
                        prog["pct"] = 100.0
                        prog["status_line"] = "Done!"
                        self._install_status[gid] = _InstallState.DONE
                        self._install_log[gid] = "Installed successfully!"
                        self._notify_set(
                            f"✓ {game['name']} installed! Press Enter to launch."
                        )
                        is_installed.cache_clear()
                    else:
                        self._install_status[gid] = _InstallState.FAILED
                        err = "\n".join(all_output[-10:])
                        self._install_log[gid] = err
                        prog["status_line"] = "Failed!"
                        if any(
                            w in err.lower()
                            for w in ["authentication", "password", "denied"]
                        ):
                            self._notify_set(
                                f"✗ Need password — open terminal: sudo apt install {cmd}"
                            )
                        else:
                            self._notify_set(
                                f"✗ Failed — open terminal: sudo apt install {cmd}"
                            )

                except subprocess.TimeoutExpired:
                    self._install_status[gid] = _InstallState.FAILED
                    prog["status_line"] = "Timed out!"
                    self._install_log[gid] = "Timed out after 5 minutes"
                    self._notify_set("✗ Install timed out")
                except Exception as e:
                    self._install_status[gid] = _InstallState.FAILED
                    prog["status_line"] = f"Error: {e}"
                    self._install_log[gid] = str(e)
                    self._notify_set(f"✗ Error: {e}")

            threading.Thread(target=_do, daemon=True).start()

        elif method == "steam":
            try:
                subprocess.Popen(["xdg-open", cmd])
                self._notify_set(f"Opening Steam for {game['name']}...")
            except Exception:
                self._notify_set("Steam not found — install Steam first")

        elif method == "heroic":
            try:
                subprocess.Popen(
                    ["heroic"]
                    if subprocess.run(
                        ["which", "heroic"], capture_output=True
                    ).returncode
                    == 0
                    else ["xdg-open", f"heroic://launch/{cmd}"]
                )
                self._notify_set(f"Opening Heroic for {game['name']}...")
            except Exception:
                self._notify_set("Heroic not found — install Heroic first")

        elif method == "download":
            try:
                subprocess.Popen(["xdg-open", cmd])
                self._notify_set(f"Opening download page for {game['name']}...")
            except Exception:
                self._notify_set("Cannot open browser")

    # ── Update ────────────────────────────────────────────────────────────────

    def update(self, dt: float):
        # Smooth scroll
        self._scroll_y += (self._target_scroll - self._scroll_y) * min(dt * 12, 1.0)

        # Glow pulse
        self._glow = (math.sin(time.time() * 3) + 1) / 2

        # Notification fade
        if self._notify_t > 0:
            self._notify_t = max(0, self._notify_t - dt)

        # Axis repeat
        if self._ax_x or self._ax_y:
            self._ax_timer -= dt
            if self._ax_timer <= 0:
                if self._ax_x:
                    self._move(self._ax_x)
                if self._ax_y:
                    self._move(self._ax_y * COLS)
                self._ax_timer = REPEAT_RATE
        else:
            self._ax_timer = REPEAT_DELAY

    # ── Draw ──────────────────────────────────────────────────────────────────

    def draw(self):
        W, H = self.W, self.H
        surf = self.surface
        surf.fill(self.P["bg"])

        self._card_rects = []
        self._tab_rects = []

        cols = self._visible_cols()
        grid_w = cols * (CARD_W + CARD_GAP) - CARD_GAP
        grid_x0 = (W - (DETAIL_W if self._show_detail else 0) - grid_w) // 2
        clip_top = HEADER_H + TAB_H
        clip_bot = H - FOOTER_H

        # ── Card grid ─────────────────────────────────────────────────────────
        surf.set_clip(pygame.Rect(0, clip_top, W, clip_bot - clip_top))
        for i, game in enumerate(self._games):
            col = i % cols
            row = i // cols
            cx = grid_x0 + col * (CARD_W + CARD_GAP)
            cy = clip_top + CARD_GAP + row * (CARD_H + CARD_GAP) - int(self._scroll_y)
            if cy + CARD_H < clip_top or cy > clip_bot:
                continue
            self._draw_card(surf, cx, cy, game, i)

        surf.set_clip(None)

        # ── Header ────────────────────────────────────────────────────────────
        self._draw_header(surf)

        # ── Tab bar ───────────────────────────────────────────────────────────
        self._draw_tabs(surf)

        # ── Detail panel ──────────────────────────────────────────────────────
        if self._show_detail and self._detail_game:
            self._draw_detail(surf)

        # ── Footer ────────────────────────────────────────────────────────────
        self._draw_footer(surf)

        # ── Notification ──────────────────────────────────────────────────────
        if self._notify and self._notify_t > 0:
            self._draw_notification(surf)

    # ── Draw helpers ──────────────────────────────────────────────────────────

    def _draw_header(self, surf):
        W = self.W
        # Background bar
        pygame.draw.rect(surf, (14, 14, 28), (0, 0, W, HEADER_H))
        pygame.draw.line(surf, self.P["accent_dim"], (0, HEADER_H), (W, HEADER_H))

        # Title
        title = self.fonts["heading"].render("🎮  Game Store", True, self.P["text"])
        surf.blit(title, (20, (HEADER_H - title.get_height()) // 2))

        # Game count
        count_txt = self.fonts["small"].render(
            f"{len(self._games)} games", True, self.P["text_dim"]
        )
        surf.blit(count_txt, (220, (HEADER_H - count_txt.get_height()) // 2))

        # Search bar
        sw, sh = 260, 32
        sx = W - sw - 100
        sy = (HEADER_H - sh) // 2
        s_rect = pygame.Rect(sx, sy, sw, sh)
        border_col = self.P["accent"] if self._searching else self.P["accent_dim"]
        pygame.draw.rect(surf, (20, 20, 36), s_rect, border_radius=6)
        pygame.draw.rect(surf, border_col, s_rect, 2, border_radius=6)
        display_text = (
            (self._search + "|")
            if self._searching
            else (self._search or "Search games...")
        )
        col = self.P["text"] if self._search else self.P["text_dim"]
        stxt = self.fonts["small"].render(display_text[:30], True, col)
        surf.blit(stxt, (sx + 10, sy + (sh - stxt.get_height()) // 2))
        self._btn_search_rect = s_rect

        # Back button
        bw, bh = 70, 32
        bx, by = W - bw - 14, (HEADER_H - bh) // 2
        b_rect = pygame.Rect(bx, by, bw, bh)
        pygame.draw.rect(surf, self.P["card_bg"], b_rect, border_radius=6)
        pygame.draw.rect(surf, self.P["accent_dim"], b_rect, 1, border_radius=6)
        btxt = self.fonts["small"].render("← Back", True, self.P["text_dim"])
        surf.blit(
            btxt,
            (bx + (bw - btxt.get_width()) // 2, by + (bh - btxt.get_height()) // 2),
        )
        self._btn_back_rect = b_rect

    def _draw_tabs(self, surf):
        W = self.W
        y = HEADER_H
        pygame.draw.rect(surf, (10, 10, 22), (0, y, W, TAB_H))
        pygame.draw.line(
            surf, self.P["accent_dim"], (0, y + TAB_H - 1), (W, y + TAB_H - 1)
        )

        x = 12
        self._tab_rects = []
        for ti, genre in enumerate(self._genres):
            label = self.fonts["small"].render(genre, True, self.P["text"])
            tw = label.get_width() + 20
            th = TAB_H - 12
            ty = y + 6
            rect = pygame.Rect(x, ty, tw, th)

            active = ti == self._genre_idx
            hovered = ti == self._hover_tab
            bg = (
                self.P["accent"]
                if active
                else (self.P["card_hover"] if hovered else self.P["card_bg"])
            )
            fg = (
                self.P["bg"]
                if active
                else (self.P["text"] if hovered else self.P["text_dim"])
            )

            pygame.draw.rect(surf, bg, rect, border_radius=5)
            lbl = self.fonts["small"].render(genre, True, fg)
            surf.blit(lbl, (x + 10, ty + (th - lbl.get_height()) // 2))

            self._tab_rects.append((rect, ti))
            x += tw + 6
            if x > W - 20:
                break

    def _draw_card(self, surf, cx, cy, game, idx):
        selected = idx == self._sel
        hovered = idx == self._hover_idx
        gid = game["id"]
        status = self._install_status.get(gid, _InstallState.IDLE)
        installed = is_installed(gid) or status == _InstallState.DONE

        bg = self.P["card_hover"] if (selected or hovered) else self.P["card_bg"]
        pygame.draw.rect(surf, bg, (cx, cy, CARD_W, CARD_H), border_radius=CORNER)

        if selected:
            glow_a = int(80 + self._glow * 80)
            glow_col = (*self.P["accent"], glow_a)
            glow_surf = pygame.Surface((CARD_W + 4, CARD_H + 4), pygame.SRCALPHA)
            pygame.draw.rect(
                glow_surf,
                glow_col,
                (0, 0, CARD_W + 4, CARD_H + 4),
                border_radius=CORNER + 2,
            )
            surf.blit(glow_surf, (cx - 2, cy - 2))
            pygame.draw.rect(surf, bg, (cx, cy, CARD_W, CARD_H), border_radius=CORNER)
            pygame.draw.rect(
                surf,
                self.P["accent"],
                (cx, cy, CARD_W, CARD_H),
                2,
                border_radius=CORNER,
            )
        elif hovered:
            pygame.draw.rect(
                surf,
                self.P["accent_dim"],
                (cx, cy, CARD_W, CARD_H),
                1,
                border_radius=CORNER,
            )

        # Cover area (top 60%)
        cover_h = int(CARD_H * 0.58)
        cover_rect = pygame.Rect(cx, cy, CARD_W, cover_h)
        base_col = game.get("cover_color", (60, 60, 100))
        # Draw gradient manually
        for row in range(cover_h):
            t = row / cover_h
            r = int(base_col[0] * (1 - t * 0.4))
            g = int(base_col[1] * (1 - t * 0.4))
            b = int(base_col[2] * (1 - t * 0.4))
            pygame.draw.line(surf, (r, g, b), (cx, cy + row), (cx + CARD_W, cy + row))

        # Game genre icon / initials on cover
        initials = "".join(w[0].upper() for w in game["name"].split()[:2])
        big = pygame.font.SysFont("dejavusans", 36, bold=True)
        itxt = big.render(initials, True, (255, 255, 255, 120))
        surf.blit(
            itxt,
            (
                cx + (CARD_W - itxt.get_width()) // 2,
                cy + (cover_h - itxt.get_height()) // 2,
            ),
        )

        # Info area
        info_y = cy + cover_h + 6
        # Name
        name = game["name"]
        if len(name) > 18:
            name = name[:17] + "…"
        ntxt = self.fonts["small"].render(name, True, self.P["text"])
        surf.blit(ntxt, (cx + 8, info_y))

        # Rating stars
        stars = "★" * int(game["rating"]) + "☆" * (5 - int(game["rating"]))
        rtxt = self.fonts["tiny"].render(stars[:5], True, self.P["warning"])
        surf.blit(rtxt, (cx + 8, info_y + 18))

        # Install method badge
        method = game["install_method"]
        if installed:
            badge, bc = "✓ Installed", self.P["success"]
        elif status == _InstallState.INSTALLING:
            dots = "." * (int(time.time() * 2) % 4)
            badge, bc = f"Installing{dots}", self.P["warning"]
        elif status == _InstallState.FAILED:
            badge, bc = "✗ Failed", self.P["danger"]
        elif method == "apt":
            badge, bc = "Free", self.P["success"]
        elif method == "steam" and game["free"]:
            badge, bc = "Free Steam", (29, 166, 214)
        elif method == "steam":
            badge, bc = "Steam", (29, 166, 214)
        elif method == "heroic":
            badge, bc = "Epic/GOG", (255, 130, 30)
        else:
            badge, bc = "Download", self.P["accent"]

        btxt = self.fonts["tiny"].render(badge, True, bc)
        bx = cx + CARD_W - btxt.get_width() - 8
        by2 = info_y + 16
        surf.blit(btxt, (bx, by2))

        # Store rect
        self._card_rects.append((pygame.Rect(cx, cy, CARD_W, CARD_H), idx))

    def _draw_detail(self, surf):
        game = self._detail_game
        W, H = self.W, self.H
        gid = game["id"]
        status = self._install_status.get(gid, _InstallState.IDLE)
        installed = is_installed(gid) or status == _InstallState.DONE

        # Panel background
        px = W - DETAIL_W
        panel_rect = pygame.Rect(
            px, HEADER_H + TAB_H, DETAIL_W, H - HEADER_H - TAB_H - FOOTER_H
        )
        pygame.draw.rect(surf, (12, 12, 24), panel_rect)
        pygame.draw.line(
            surf, self.P["accent_dim"], (px, HEADER_H + TAB_H), (px, H - FOOTER_H)
        )

        y = panel_rect.y + 12
        pad = px + 16

        # Close button
        close_rect = pygame.Rect(W - 36, HEADER_H + TAB_H + 8, 28, 28)
        pygame.draw.rect(surf, self.P["card_bg"], close_rect, border_radius=5)
        ctxt = self.fonts["small"].render("✕", True, self.P["text_dim"])
        surf.blit(ctxt, ctxt.get_rect(center=close_rect.center))
        self._btn_close_rect = close_rect

        # Cover block
        cover_h = 130
        base_col = game.get("cover_color", (60, 60, 100))
        for row in range(cover_h):
            t = row / cover_h
            r2 = int(base_col[0] * (1 - t * 0.5))
            g2 = int(base_col[1] * (1 - t * 0.5))
            b2 = int(base_col[2] * (1 - t * 0.5))
            pygame.draw.line(surf, (r2, g2, b2), (px, y + row), (W, y + row))

        # Genre pills on cover
        gx = pad
        gy = y + 10
        for genre in game["genre"][:3]:
            from core.game_database import GENRE_COLORS

            gc = GENRE_COLORS.get(genre, (80, 80, 120))
            gt = self.fonts["tiny"].render(genre, True, (255, 255, 255))
            gw = gt.get_width() + 12
            pygame.draw.rect(surf, gc, (gx, gy, gw, 20), border_radius=4)
            surf.blit(gt, (gx + 6, gy + 2))
            gx += gw + 6

        # Title on cover
        big = self.fonts["heading"]
        ntxt = big.render(game["name"], True, (255, 255, 255))
        surf.blit(ntxt, (pad, y + cover_h - ntxt.get_height() - 10))

        y += cover_h + 12

        # Rating
        stars = "★" * int(game["rating"]) + "☆" * (5 - int(game["rating"]))
        rating_str = f"{stars}  {game['rating']}/5"
        rtxt = self.fonts["small"].render(rating_str, True, self.P["warning"])
        surf.blit(rtxt, (pad, y))
        y += rtxt.get_height() + 4

        # Size
        size_str = f"💾  {game['size_mb']} MB"
        stxt = self.fonts["tiny"].render(size_str, True, self.P["text_dim"])
        surf.blit(stxt, (pad, y))
        y += stxt.get_height() + 10

        # Divider
        pygame.draw.line(surf, self.P["accent_dim"], (pad, y), (W - 16, y))
        y += 10

        # Description (word-wrapped)
        desc = game["description"]
        words = desc.split()
        line, lines = "", []
        max_w = DETAIL_W - 32
        for word in words:
            test = (line + " " + word).strip()
            if self.fonts["small"].size(test)[0] <= max_w:
                line = test
            else:
                if line:
                    lines.append(line)
                line = word
        if line:
            lines.append(line)

        for l in lines[:7]:
            lt = self.fonts["small"].render(l, True, self.P["text"])
            surf.blit(lt, (pad, y))
            y += lt.get_height() + 2
        y += 10

        # Status
        if installed:
            status_col, status_str = self.P["success"], "● Installed"
        elif status == _InstallState.INSTALLING:
            dots = "." * (int(time.time() * 2) % 4)
            status_col, status_str = self.P["warning"], f"⟳ Installing{dots}"
        elif status == _InstallState.FAILED:
            status_col, status_str = self.P["danger"], "✗ Install failed"
        else:
            status_col, status_str = self.P["text_dim"], "○ Not installed"

        statxt = self.fonts["small"].render(status_str, True, status_col)
        surf.blit(statxt, (pad, y))
        y += statxt.get_height() + 6

        # ── Progress block (only while installing) ───────────────────────────
        if status == _InstallState.INSTALLING:
            prog = self._install_progress.get(gid, {})
            pct = prog.get("pct", 0.0)
            dl_mb = prog.get("downloaded_mb", 0.0)
            total_mb = prog.get("total_mb", 0.0)
            speed_kbs = prog.get("speed_kbs", 0.0)
            status_ln = prog.get("status_line", "")
            pkg_cur = prog.get("pkg_current", 0)
            pkg_tot = prog.get("pkg_total", 0)

            bar_w = DETAIL_W - 32
            bar_h = 14
            bar_x = pad

            # Background track
            pygame.draw.rect(
                surf, (30, 30, 50), (bar_x, y, bar_w, bar_h), border_radius=7
            )
            # Fill
            fill_w = int(bar_w * pct / 100)
            if fill_w > 0:
                pygame.draw.rect(
                    surf, self.P["accent"], (bar_x, y, fill_w, bar_h), border_radius=7
                )
            # Percentage text centred on bar
            pct_txt = self.fonts["tiny"].render(f"{pct:.0f}%", True, (255, 255, 255))
            surf.blit(
                pct_txt,
                pct_txt.get_rect(centerx=bar_x + bar_w // 2, centery=y + bar_h // 2),
            )
            y += bar_h + 6

            # Size row  "12.3 MB / 45.0 MB  •  2.4 MB/s"
            if total_mb > 0:
                size_str = f"{dl_mb:.1f} MB / {total_mb:.1f} MB"
            elif dl_mb > 0:
                size_str = f"{dl_mb:.1f} MB downloaded"
            else:
                size_str = "Calculating size..."

            if speed_kbs > 1024:
                speed_str = f"  •  {speed_kbs / 1024:.1f} MB/s"
            elif speed_kbs > 0:
                speed_str = f"  •  {speed_kbs:.0f} KB/s"
            else:
                speed_str = ""

            size_lbl = self.fonts["tiny"].render(
                size_str + speed_str, True, self.P["text_dim"]
            )
            surf.blit(size_lbl, (pad, y))
            y += size_lbl.get_height() + 4

            # Package counter  "Pkg 3 / 8"
            if pkg_tot > 0:
                pkg_str = f"Package {pkg_cur} / {pkg_tot}"
                pk_lbl = self.fonts["tiny"].render(pkg_str, True, self.P["text_dim"])
                surf.blit(pk_lbl, (pad, y))
                y += pk_lbl.get_height() + 4

            # Current status line  "Setting up retroarch..."
            if status_ln:
                sl = status_ln[:42]
                sl_txt = self.fonts["tiny"].render(sl, True, self.P["accent"])
                surf.blit(sl_txt, (pad, y))
                y += sl_txt.get_height() + 4

            y += 4
        else:
            y += 6

        # Action button
        method = game["install_method"]
        if installed and method == "apt":
            btn_label, btn_col = "▶  Launch Game", (20, 140, 60)
        elif status == _InstallState.INSTALLING:
            btn_label, btn_col = "⟳  Installing...", (80, 80, 20)
        elif method == "apt":
            btn_label, btn_col = "⬇  Install Free", self.P["success"]
        elif method == "steam" and game["free"]:
            btn_label, btn_col = "🎮  Get Free on Steam", (29, 100, 180)
        elif method == "steam":
            btn_label, btn_col = "🎮  View on Steam", (29, 100, 180)
        elif method == "heroic":
            btn_label, btn_col = "🎮  Get on Epic/GOG", (180, 80, 20)
        else:
            btn_label, btn_col = "🌐  Download Page", self.P["accent"]

        bw = DETAIL_W - 32
        bh = 44
        bx2 = pad
        btn_r = pygame.Rect(bx2, y, bw, bh)
        pygame.draw.rect(surf, btn_col, btn_r, border_radius=8)
        btxt2 = self.fonts["body"].render(btn_label, True, (255, 255, 255))
        surf.blit(btxt2, btxt2.get_rect(center=btn_r.center))
        self._btn_install_rect = btn_r
        y += bh + 8

        # Error log if failed
        if status == _InstallState.FAILED and gid in self._install_log:
            err = self.fonts["tiny"].render(
                self._install_log[gid][:60], True, self.P["danger"]
            )
            surf.blit(err, (pad, y))

    def _draw_footer(self, surf):
        W, H = self.W, self.H
        pygame.draw.rect(surf, (10, 10, 20), (0, H - FOOTER_H, W, FOOTER_H))
        pygame.draw.line(
            surf, self.P["accent_dim"], (0, H - FOOTER_H), (W, H - FOOTER_H)
        )
        hints = [
            ("↑↓←→", "Navigate"),
            ("Enter", "Details"),
            ("Tab", "Category"),
            ("Type", "Search"),
            ("Esc", "Back"),
        ]
        x = 16
        for key, action in hints:
            kt = self.fonts["tiny"].render(key, True, self.P["accent"])
            at = self.fonts["tiny"].render(f" {action}", True, self.P["text_dim"])
            y = H - FOOTER_H + (FOOTER_H - kt.get_height()) // 2
            surf.blit(kt, (x, y))
            x += kt.get_width()
            surf.blit(at, (x, y))
            x += at.get_width() + 20
            if x > W - 100:
                break

    def _draw_notification(self, surf):
        W, H = self.W, self.H
        alpha = min(1.0, self._notify_t / 0.5)
        bw = min(500, self.fonts["body"].size(self._notify)[0] + 40)
        bh = 44
        bx = (W - bw) // 2
        by = H - FOOTER_H - bh - 10
        ns = pygame.Surface((bw, bh), pygame.SRCALPHA)
        ns.fill((*self.P["accent"], int(220 * alpha)))
        surf.blit(ns, (bx, by))
        ntxt = self.fonts["body"].render(self._notify, True, (255, 255, 255))
        surf.blit(ntxt, ntxt.get_rect(center=(bx + bw // 2, by + bh // 2)))
