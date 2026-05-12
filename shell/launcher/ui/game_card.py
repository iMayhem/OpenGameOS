"""
OpenGame OS — GameCard Widget
Renders a single game card: cover image, title, play button,
compatibility badge (Native / Proton / Wine / Android / Streaming).
"""

from __future__ import annotations

import logging
import os
from typing import TYPE_CHECKING, Optional

import pygame

if TYPE_CHECKING:
    from core.game_library import GameEntry

log = logging.getLogger("launcher.game_card")

# ── Badge colours per compatibility layer ─────────────────────────────────────
BADGE_COLOURS = {
    "native": (34, 197, 94),  # green
    "proton": (99, 102, 241),  # indigo
    "wine": (139, 92, 246),  # violet
    "android": (251, 146, 60),  # orange
    "streaming": (56, 189, 248),  # sky blue
    "unknown": (100, 100, 120),  # grey
}

BADGE_LABELS = {
    "native": "NATIVE",
    "proton": "PROTON",
    "wine": "WINE",
    "android": "ANDROID",
    "streaming": "STREAM",
    "unknown": "?",
}

# Pre-loaded cover cache  {path -> Surface}  shared across all cards
_cover_cache: dict[str, pygame.Surface] = {}

CORNER_RADIUS = 12
COVER_MARGIN = 8
TITLE_PAD = 8
BADGE_PAD = 6
PLAY_BTN_H = 34


class GameCard:
    """
    A single game card widget.

    Attributes
    ----------
    rect     : absolute position in the scroll-space (before scroll offset applied)
    entry    : GameEntry from the library
    selected : True when this card has keyboard/controller focus
    """

    def __init__(
        self,
        rect: pygame.Rect,
        entry: "GameEntry",
        default_cover: Optional[pygame.Surface],
        fonts: dict,
        palette: dict,
    ):
        self.rect = rect
        self.entry = entry
        self.fonts = fonts
        self.P = palette
        self.selected = False
        self._default_cover = default_cover
        self._cover = self._load_cover(entry)
        self._title_lines = self._wrap_title(entry.name, rect.width - COVER_MARGIN * 2)

    # ── Cover loading ─────────────────────────────────────────────────────────

    def _load_cover(self, entry: "GameEntry") -> Optional[pygame.Surface]:
        cover_w = self.rect.width - COVER_MARGIN * 2
        cover_h = self.rect.height - COVER_MARGIN * 2 - 80  # reserve bottom for title

        if not entry.cover_path or not os.path.isfile(entry.cover_path):
            return self._default_cover

        cache_key = f"{entry.cover_path}::{cover_w}x{cover_h}"
        if cache_key in _cover_cache:
            return _cover_cache[cache_key]

        try:
            raw = pygame.image.load(entry.cover_path).convert_alpha()
            # Aspect-ratio fill: scale so shortest side fills, then crop
            rw, rh = raw.get_size()
            scale = max(cover_w / rw, cover_h / rh)
            scaled = pygame.transform.smoothscale(
                raw, (int(rw * scale), int(rh * scale))
            )
            # Centre crop
            sx = (scaled.get_width() - cover_w) // 2
            sy = (scaled.get_height() - cover_h) // 2
            surface = pygame.Surface((cover_w, cover_h), pygame.SRCALPHA)
            surface.blit(scaled, (0, 0), (sx, sy, cover_w, cover_h))
            _cover_cache[cache_key] = surface
            return surface
        except Exception as exc:
            log.warning("Failed to load cover '%s': %s", entry.cover_path, exc)
            return self._default_cover

    # ── Title wrapping ────────────────────────────────────────────────────────

    def _wrap_title(self, text: str, max_w: int) -> list[str]:
        """Break title into at most 2 lines that fit within max_w pixels."""
        font = self.fonts["small"]
        words = text.split()
        lines: list[str] = []
        current = ""
        for word in words:
            candidate = (current + " " + word).strip()
            if font.size(candidate)[0] <= max_w:
                current = candidate
            else:
                if current:
                    lines.append(current)
                current = word
                if len(lines) >= 1:  # max 2 lines
                    break
        if current:
            lines.append(current)
        # Truncate last line with ellipsis if needed
        for i, line in enumerate(lines):
            while font.size(line + "…")[0] > max_w and len(line) > 1:
                line = line[:-1]
            if font.size(lines[i])[0] > max_w:
                lines[i] = line + "…"
        return lines[:2]

    # ── Draw ──────────────────────────────────────────────────────────────────

    def draw(self, surface: pygame.Surface, rect: pygame.Rect, glow: float = 0.0):
        """
        Draw the card at *rect* (already scroll-offset-adjusted).

        Parameters
        ----------
        surface : target Pygame surface
        rect    : position to draw at (scroll-adjusted)
        glow    : 0.0 – 1.0  selection glow intensity
        """
        # ── Drop shadow ──
        if self.selected:
            shadow_col = (
                int(self.P["accent"][0] * glow * 0.6),
                int(self.P["accent"][1] * glow * 0.6),
                int(self.P["accent"][2] * glow * 0.6),
            )
            for offset in (8, 5, 3):
                shadow_r = rect.inflate(offset * 2, offset * 2)
                s = pygame.Surface(shadow_r.size, pygame.SRCALPHA)
                alpha = int(60 * glow * (1 - offset / 12))
                pygame.draw.rect(
                    s,
                    (*shadow_col, alpha),
                    (0, 0, *shadow_r.size),
                    border_radius=CORNER_RADIUS + 2,
                )
                surface.blit(s, shadow_r.topleft)

        # ── Card background ──
        bg_col = self.P["card_hover"] if self.selected else self.P["card_bg"]
        pygame.draw.rect(surface, bg_col, rect, border_radius=CORNER_RADIUS)

        # ── Selection border ──
        if self.selected:
            border_alpha = int(180 + 75 * glow)
            border_col = (
                min(255, int(self.P["accent"][0] + 50 * glow)),
                min(255, int(self.P["accent"][1] + 50 * glow)),
                min(255, int(self.P["accent"][2] + 50 * glow)),
            )
            pygame.draw.rect(
                surface, border_col, rect, width=2, border_radius=CORNER_RADIUS
            )
        else:
            pygame.draw.rect(
                surface,
                self.P["accent_dim"],
                rect,
                width=1,
                border_radius=CORNER_RADIUS,
            )

        # ── Cover image ──
        cover_w = rect.width - COVER_MARGIN * 2
        cover_h = rect.height - COVER_MARGIN * 2 - 80
        cover_x = rect.x + COVER_MARGIN
        cover_y = rect.y + COVER_MARGIN

        if self._cover:
            # Clip cover to rounded rectangle
            cover_surf = pygame.Surface((cover_w, cover_h), pygame.SRCALPHA)
            # Draw rounded mask
            mask = pygame.Surface((cover_w, cover_h), pygame.SRCALPHA)
            mask.fill((0, 0, 0, 0))
            pygame.draw.rect(
                mask, (255, 255, 255, 255), (0, 0, cover_w, cover_h), border_radius=8
            )
            # Blit cover then apply mask
            cover_surf.blit(self._cover, (0, 0))
            cover_surf.blit(mask, (0, 0), special_flags=pygame.BLEND_RGBA_MIN)
            surface.blit(cover_surf, (cover_x, cover_y))
        else:
            # Placeholder gradient when no cover
            for dy in range(cover_h):
                t = dy / max(1, cover_h - 1)
                col = (
                    int(30 + t * 20),
                    int(30 + t * 20),
                    int(55 + t * 20),
                )
                pygame.draw.line(
                    surface,
                    col,
                    (cover_x, cover_y + dy),
                    (cover_x + cover_w, cover_y + dy),
                )
            # Centred icon placeholder
            ico = self.fonts["heading"].render("?", True, (80, 80, 120))
            surface.blit(
                ico,
                (
                    cover_x + (cover_w - ico.get_width()) // 2,
                    cover_y + (cover_h - ico.get_height()) // 2,
                ),
            )

        # ── Favourite star (top-right of cover) ──
        if self.entry.favourite:
            star = self.fonts["small"].render("★", True, (251, 191, 36))
            sx = cover_x + cover_w - star.get_width() - 6
            sy = cover_y + 6
            # Dark badge behind star
            pygame.draw.rect(
                surface,
                (0, 0, 0, 160),
                (sx - 4, sy - 2, star.get_width() + 8, star.get_height() + 4),
                border_radius=4,
            )
            surface.blit(star, (sx, sy))

        # ── Compatibility badge (bottom-left of cover) ──
        self._draw_badge(surface, cover_x + 6, cover_y + cover_h - 24)

        # ── Title ──
        title_y = cover_y + cover_h + TITLE_PAD
        for line in self._title_lines:
            t_surf = self.fonts["small"].render(line, True, self.P["text"])
            tx = rect.x + (rect.width - t_surf.get_width()) // 2
            surface.blit(t_surf, (tx, title_y))
            title_y += t_surf.get_height() + 2

        # ── Play button (only when selected) ──
        if self.selected:
            self._draw_play_button(surface, rect, title_y)

    # ── Badge helper ──────────────────────────────────────────────────────────

    def _draw_badge(self, surface: pygame.Surface, x: int, y: int):
        compat = (self.entry.compat or "unknown").lower()
        colour = BADGE_COLOURS.get(compat, BADGE_COLOURS["unknown"])
        label = BADGE_LABELS.get(compat, "?")
        text = self.fonts["tiny"].render(label, True, (255, 255, 255))
        tw, th = text.get_size()
        pad = 4
        bg_r = pygame.Rect(x, y, tw + pad * 2, th + pad)
        pygame.draw.rect(surface, colour, bg_r, border_radius=4)
        surface.blit(text, (x + pad, y + pad // 2))

    # ── Play button helper ────────────────────────────────────────────────────

    def _draw_play_button(
        self, surface: pygame.Surface, card_rect: pygame.Rect, y: int
    ):
        margin = COVER_MARGIN + 4
        btn_w = card_rect.width - margin * 2
        btn_x = card_rect.x + margin
        btn_y = card_rect.bottom - PLAY_BTN_H - 6
        btn_r = pygame.Rect(btn_x, btn_y, btn_w, PLAY_BTN_H)

        pygame.draw.rect(surface, self.P["accent"], btn_r, border_radius=8)
        label = self.fonts["small"].render("▶  Play", True, (255, 255, 255))
        lx = btn_r.x + (btn_r.width - label.get_width()) // 2
        ly = btn_r.y + (btn_r.height - label.get_height()) // 2
        surface.blit(label, (lx, ly))
