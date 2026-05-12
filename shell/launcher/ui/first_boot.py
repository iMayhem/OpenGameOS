"""
OpenGame OS — First Boot Wizard
Shown on first launch to guide the user through initial setup.

Steps:
  1. Welcome    — logo, tagline, brief description
  2. Display    — detect & list resolutions, let user pick one
  3. Audio      — detect PulseAudio / PipeWire sinks, pick & test
  4. Controller — wait for a controller or skip
  5. Done       — "Enter Launcher" CTA

On completion writes ~/.opengameos/first_boot_done so it only shows once.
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
    K_SPACE,
    K_UP,
)

log = logging.getLogger("launcher.first_boot")

# ── XInput button indices (must match home_screen.py) ────────────────────────
BTN_A = 0
BTN_B = 1
BTN_X = 2  # used to trigger audio test
BTN_LB = 4
BTN_RB = 5

AXIS_LX = 0
AXIS_LY = 1
AXIS_DEAD = 0.4

# ── Layout ────────────────────────────────────────────────────────────────────
HEADER_H = 88  # progress-dot strip
FOOTER_H = 72  # Back / Next button bar
PANEL_PAD = 80  # horizontal inset for content

# ── Step identifiers ──────────────────────────────────────────────────────────
STEP_WELCOME = 0
STEP_DISPLAY = 1
STEP_AUDIO = 2
STEP_CONTROLLER = 3
STEP_DONE = 4
STEP_COUNT = 5

STEP_NAMES = ["Welcome", "Display", "Audio", "Controller", "Done"]

# ── Persistence ───────────────────────────────────────────────────────────────
FIRST_BOOT_FLAG = os.path.expanduser("~/.opengameos/first_boot_done")


# ── System helpers ────────────────────────────────────────────────────────────


def _run(cmd: list[str]) -> str:
    """Run a subprocess safely and return stripped stdout."""
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
        return r.stdout.strip()
    except Exception:
        return ""


def _detect_resolutions() -> list[str]:
    """Query xrandr for available display modes, newest first."""
    raw = _run(["xrandr"])
    modes: list[str] = []
    for line in raw.splitlines():
        parts = line.strip().split()
        if parts and "x" in parts[0] and parts[0][0].isdigit():
            mode = parts[0].split("+")[0]
            if mode not in modes:
                modes.append(mode)
    return modes or ["3840x2160", "2560x1440", "1920x1080", "1280x720"]


def _detect_current_resolution() -> str:
    """Return the currently active xrandr mode, or fall back to display info."""
    raw = _run(["xrandr"])
    for line in raw.splitlines():
        if "*" in line:
            parts = line.strip().split()
            if parts:
                return parts[0]
    info = pygame.display.Info()
    if info.current_w > 0:
        return f"{info.current_w}x{info.current_h}"
    return "1920x1080"


def _detect_audio_sinks() -> list[str]:
    """Return PulseAudio / PipeWire sink names."""
    raw = _run(["pactl", "list", "short", "sinks"])
    sinks: list[str] = []
    for line in raw.splitlines():
        parts = line.split()
        if len(parts) >= 2:
            sinks.append(parts[1])
    return sinks or ["Default (system)", "HDMI Audio", "Analog Stereo"]


# ── Wizard ────────────────────────────────────────────────────────────────────


class FirstBootWizard:
    """
    Five-step first-boot setup wizard.

    Constructor
    -----------
    FirstBootWizard(surface, fonts, state, palette, on_complete_callback)

    ``on_complete_callback`` is invoked (no arguments) when the user finishes
    the wizard so the caller can switch to the home screen.
    """

    def __init__(self, surface, fonts, state, palette: dict, on_complete_callback):
        self.surface = surface
        self.fonts = fonts
        self.state = state
        self.P = palette
        self.on_complete = on_complete_callback

        # ── Step state ──
        self.step: int = STEP_WELCOME

        # Display step
        self._resolutions: list[str] = []
        self._res_index: int = 0
        self._current_res: str = "detecting…"

        # Audio step
        self._audio_sinks: list[str] = []
        self._audio_index: int = 0
        self._audio_testing: bool = False
        self._audio_test_timer: float = 0.0

        # Controller step
        self._ctrl_name: str = ""  # empty string = none detected

        # ── Animation ──
        self._glow: float = 0.0
        self._fade_timer: float = 0.0  # counts down; overlay is shown while > 0

        # ── Background data load ──
        self._loading: bool = True
        threading.Thread(target=self._load_data, daemon=True).start()

        log.info("FirstBootWizard initialised")

    # ── Background data loading ───────────────────────────────────────────────

    def _load_data(self):
        self._resolutions = _detect_resolutions()
        self._current_res = _detect_current_resolution()
        # Pre-select the active resolution
        for i, r in enumerate(self._resolutions):
            if r == self._current_res:
                self._res_index = i
                break
        self._audio_sinks = _detect_audio_sinks()
        self._loading = False

    # ── Navigation helpers ────────────────────────────────────────────────────

    def _advance(self):
        if self.step < STEP_DONE:
            self.step += 1
            self._fade_timer = 0.18
        else:
            self._finish()

    def _retreat(self):
        if self.step > STEP_WELCOME:
            self.step -= 1
            self._fade_timer = 0.18

    def _finish(self):
        """Write the flag file and hand control back to the caller."""
        try:
            os.makedirs(os.path.dirname(FIRST_BOOT_FLAG), exist_ok=True)
            with open(FIRST_BOOT_FLAG, "w") as fh:
                fh.write("done\n")
            log.info("First-boot flag written: %s", FIRST_BOOT_FLAG)
        except OSError as exc:
            log.warning("Could not write first-boot flag: %s", exc)
        self.on_complete()

    # ── Audio test ────────────────────────────────────────────────────────────

    def _test_audio(self):
        if self._audio_testing or not self._audio_sinks:
            return
        self._audio_testing = True
        self._audio_test_timer = 2.5
        sink = self._audio_sinks[self._audio_index]

        def _play():
            try:
                _run(
                    [
                        "paplay",
                        "--device",
                        sink,
                        "/usr/share/sounds/alsa/Front_Center.wav",
                    ]
                )
            except Exception:
                pass

        threading.Thread(target=_play, daemon=True).start()
        log.debug("Audio test triggered on sink: %s", sink)

    # ── Input handlers ────────────────────────────────────────────────────────

    def handle_keydown(self, event):
        key = event.key

        # Escape always goes back
        if key == K_ESCAPE:
            self._retreat()
            return

        if self.step == STEP_WELCOME:
            if key in (K_RETURN, K_SPACE, K_RIGHT):
                self._advance()

        elif self.step == STEP_DISPLAY:
            if key == K_UP:
                self._res_index = max(0, self._res_index - 1)
            elif key == K_DOWN:
                self._res_index = min(len(self._resolutions) - 1, self._res_index + 1)
            elif key in (K_RETURN, K_SPACE):
                self._advance()

        elif self.step == STEP_AUDIO:
            if key == K_UP:
                self._audio_index = max(0, self._audio_index - 1)
            elif key == K_DOWN:
                self._audio_index = min(
                    len(self._audio_sinks) - 1, self._audio_index + 1
                )
            elif key in (K_LEFT, K_RIGHT):
                self._test_audio()
            elif key in (K_RETURN, K_SPACE):
                self._advance()

        elif self.step == STEP_CONTROLLER:
            if key in (K_RETURN, K_SPACE):
                self._advance()  # also acts as Skip

        elif self.step == STEP_DONE:
            if key in (K_RETURN, K_SPACE):
                self._finish()

    def handle_button(self, event):
        btn = event.button

        # B always goes back (except on Welcome)
        if btn == BTN_B and self.step > STEP_WELCOME:
            self._retreat()
            return

        if self.step == STEP_WELCOME:
            if btn == BTN_A:
                self._advance()

        elif self.step == STEP_DISPLAY:
            if btn == BTN_A:
                self._advance()
            elif btn == BTN_LB:
                self._res_index = max(0, self._res_index - 1)
            elif btn == BTN_RB:
                self._res_index = min(len(self._resolutions) - 1, self._res_index + 1)

        elif self.step == STEP_AUDIO:
            if btn == BTN_A:
                self._advance()
            elif btn == BTN_LB:
                self._audio_index = max(0, self._audio_index - 1)
            elif btn == BTN_RB:
                self._audio_index = min(
                    len(self._audio_sinks) - 1, self._audio_index + 1
                )
            elif btn == BTN_X:
                self._test_audio()

        elif self.step == STEP_CONTROLLER:
            if btn == BTN_A:
                self._advance()  # also acts as Skip

        elif self.step == STEP_DONE:
            if btn == BTN_A:
                self._finish()

    def handle_button_up(self, event):
        pass  # reserved

    def handle_axis(self, event):
        if abs(event.value) < AXIS_DEAD:
            return
        dy = 1 if event.value > 0 else -1
        if event.axis == AXIS_LY:
            if self.step == STEP_DISPLAY:
                self._res_index = max(
                    0, min(len(self._resolutions) - 1, self._res_index + dy)
                )
            elif self.step == STEP_AUDIO:
                self._audio_index = max(
                    0, min(len(self._audio_sinks) - 1, self._audio_index + dy)
                )

    def handle_hat(self, event):
        hx, hy = event.value
        if hy != 0:
            # hat +1 = up on device = move index up = decrement
            dy = -hy
            if self.step == STEP_DISPLAY:
                self._res_index = max(
                    0, min(len(self._resolutions) - 1, self._res_index + dy)
                )
            elif self.step == STEP_AUDIO:
                self._audio_index = max(
                    0, min(len(self._audio_sinks) - 1, self._audio_index + dy)
                )
        if hx > 0:
            self._advance()
        elif hx < 0:
            self._retreat()

    # ── Update ────────────────────────────────────────────────────────────────

    def update(self, dt: float):
        # Smooth pulsing glow used across all steps
        self._glow = (math.sin(time.time() * 2.5) + 1.0) / 2.0

        # Step-change fade
        if self._fade_timer > 0:
            self._fade_timer = max(0.0, self._fade_timer - dt)

        # Audio test countdown
        if self._audio_test_timer > 0:
            self._audio_test_timer -= dt
            if self._audio_test_timer <= 0:
                self._audio_testing = False

        # Live controller detection
        if self.step == STEP_CONTROLLER:
            if self.state.controllers:
                js = next(iter(self.state.controllers.values()))
                self._ctrl_name = js.get_name()
            else:
                self._ctrl_name = ""

    # ── Top-level draw ────────────────────────────────────────────────────────

    def draw(self):
        W, H = self.surface.get_size()
        self.surface.fill(self.P["bg"])

        self._draw_bg_ambience(W, H)
        self._draw_header(W)
        self._draw_step_content(W, H)
        self._draw_footer(W, H)

        # Step-change fade overlay
        if self._fade_timer > 0:
            alpha = int(255 * self._fade_timer / 0.18)
            fade = pygame.Surface((W, H), pygame.SRCALPHA)
            fade.fill((10, 10, 20, alpha))
            self.surface.blit(fade, (0, 0))

    # ── Background ────────────────────────────────────────────────────────────

    def _draw_bg_ambience(self, W: int, H: int):
        """Soft scanline gradient + two animated accent glow blobs."""
        t = time.time()

        # Subtle scanlines
        for y in range(0, H, 4):
            v = int(5 + 4 * math.sin(y / H * math.pi))
            pygame.draw.rect(self.surface, (v, v, v + 8), (0, y, W, 4))

        # Glow blobs
        blob = pygame.Surface((W, H), pygame.SRCALPHA)
        a1 = int(18 + 8 * math.sin(t * 0.7))
        pygame.draw.circle(
            blob, (*self.P["accent"], a1), (int(W * 0.25), int(H * 0.35)), int(W * 0.30)
        )
        a2 = int(14 + 6 * math.sin(t * 0.5 + 1.2))
        pygame.draw.circle(
            blob,
            (*self.P["accent_dim"], a2),
            (int(W * 0.78), int(H * 0.65)),
            int(W * 0.26),
        )
        self.surface.blit(blob, (0, 0))

    # ── Header — progress dots ────────────────────────────────────────────────

    def _draw_header(self, W: int):
        surf = pygame.Surface((W, HEADER_H), pygame.SRCALPHA)
        surf.fill((8, 8, 18, 225))
        self.surface.blit(surf, (0, 0))

        dot_r = 10
        dot_gap = 52  # centre-to-centre
        total_span = (STEP_COUNT - 1) * dot_gap
        cx0 = W // 2 - total_span // 2
        cy = HEADER_H // 2 - 8  # leave room for labels below

        # Connecting track
        pygame.draw.line(
            self.surface, self.P["accent_dim"], (cx0, cy), (cx0 + total_span, cy), 1
        )
        # Filled segment up to current step
        if self.step > 0:
            pygame.draw.line(
                self.surface,
                self.P["success"],
                (cx0, cy),
                (cx0 + (self.step - 1) * dot_gap, cy),
                1,
            )

        for i in range(STEP_COUNT):
            cx = cx0 + i * dot_gap

            if i < self.step:
                # Completed — solid success circle with checkmark
                pygame.draw.circle(self.surface, self.P["success"], (cx, cy), dot_r)
                chk = self.fonts["tiny"].render("✓", True, self.P["bg"])
                self.surface.blit(
                    chk, (cx - chk.get_width() // 2, cy - chk.get_height() // 2)
                )

            elif i == self.step:
                # Active — pulsing halo
                halo_r = int(dot_r + 5 * self._glow)
                halo = pygame.Surface((halo_r * 2 + 4, halo_r * 2 + 4), pygame.SRCALPHA)
                pygame.draw.circle(
                    halo,
                    (*self.P["accent"], int(80 * self._glow)),
                    (halo_r + 2, halo_r + 2),
                    halo_r,
                )
                self.surface.blit(halo, (cx - halo_r - 2, cy - halo_r - 2))
                pygame.draw.circle(self.surface, self.P["accent"], (cx, cy), dot_r)
                num = self.fonts["tiny"].render(str(i + 1), True, self.P["bg"])
                self.surface.blit(
                    num, (cx - num.get_width() // 2, cy - num.get_height() // 2)
                )

            else:
                # Upcoming — outlined circle
                pygame.draw.circle(self.surface, self.P["card_bg"], (cx, cy), dot_r)
                pygame.draw.circle(
                    self.surface, self.P["accent_dim"], (cx, cy), dot_r, 2
                )
                num = self.fonts["tiny"].render(str(i + 1), True, self.P["text_dim"])
                self.surface.blit(
                    num, (cx - num.get_width() // 2, cy - num.get_height() // 2)
                )

            # Label below dot
            lbl_col = self.P["text"] if i == self.step else self.P["text_dim"]
            lbl = self.fonts["tiny"].render(STEP_NAMES[i], True, lbl_col)
            self.surface.blit(lbl, (cx - lbl.get_width() // 2, cy + dot_r + 6))

        pygame.draw.line(
            self.surface, self.P["accent_dim"], (0, HEADER_H - 1), (W, HEADER_H - 1), 1
        )

    # ── Step dispatcher ───────────────────────────────────────────────────────

    def _draw_step_content(self, W: int, H: int):
        content_top = HEADER_H + 28
        content_h = H - HEADER_H - FOOTER_H - 28

        if self.step == STEP_WELCOME:
            self._draw_welcome(W, content_top, content_h)
        elif self.step == STEP_DISPLAY:
            self._draw_display(W, content_top, content_h)
        elif self.step == STEP_AUDIO:
            self._draw_audio(W, content_top, content_h)
        elif self.step == STEP_CONTROLLER:
            self._draw_controller(W, content_top, content_h)
        elif self.step == STEP_DONE:
            self._draw_done(W, content_top, content_h)

    # ── Step 1 — Welcome ──────────────────────────────────────────────────────

    def _draw_welcome(self, W: int, top: int, h: int):
        cy = top + h // 2 - 80

        # Glowing logo
        logo_str = "OpenGame OS"
        logo = self.fonts["title"].render(logo_str, True, self.P["accent"])
        lx = W // 2 - logo.get_width() // 2
        ly = cy

        # Glow ghost copies
        glow_a = int(48 + 42 * self._glow)
        for ox, oy in ((-3, 0), (3, 0), (0, -3), (0, 3)):
            gs = self.fonts["title"].render(logo_str, True, self.P["accent"])
            gs.set_alpha(glow_a)
            self.surface.blit(gs, (lx + ox, ly + oy))
        self.surface.blit(logo, (lx, ly))

        # Welcome heading
        heading = self.fonts["heading"].render(
            "Welcome to OpenGame OS", True, self.P["text"]
        )
        self.surface.blit(
            heading, (W // 2 - heading.get_width() // 2, ly + logo.get_height() + 18)
        )
        dy = ly + logo.get_height() + 18 + heading.get_height() + 20

        # Description
        for line in [
            "Your all-in-one gaming console experience on Linux.",
            "We'll walk you through a few quick setup steps.",
        ]:
            t = self.fonts["body"].render(line, True, self.P["text_dim"])
            self.surface.blit(t, (W // 2 - t.get_width() // 2, dy))
            dy += t.get_height() + 8

        dy += 20
        # Pulsing CTA
        cta = self.fonts["body"].render(
            "Press  A / Enter  to begin", True, self.P["text"]
        )
        cta.set_alpha(int(170 + 70 * self._glow))
        self.surface.blit(cta, (W // 2 - cta.get_width() // 2, dy))

    # ── Step 2 — Display Setup ────────────────────────────────────────────────

    def _draw_display(self, W: int, top: int, h: int):
        cy = top

        title = self.fonts["heading"].render("Display Setup", True, self.P["text"])
        self.surface.blit(title, (W // 2 - title.get_width() // 2, cy))
        cy += title.get_height() + 16

        if self._loading:
            dot = "." * (int(time.time() * 3) % 4)
            msg = self.fonts["body"].render(
                f"Detecting display{dot}", True, self.P["text_dim"]
            )
            self.surface.blit(msg, (W // 2 - msg.get_width() // 2, cy + 60))
            return

        # Current resolution badge
        badge_str = f"Current: {self._current_res}"
        badge = self.fonts["small"].render(badge_str, True, self.P["accent"])
        bx = W // 2 - badge.get_width() // 2 - 12
        br = pygame.Rect(bx, cy, badge.get_width() + 24, badge.get_height() + 8)
        pygame.draw.rect(self.surface, self.P["card_bg"], br, border_radius=6)
        pygame.draw.rect(
            self.surface, self.P["accent_dim"], br, width=1, border_radius=6
        )
        self.surface.blit(badge, (bx + 12, cy + 4))
        cy += br.height + 14

        sub = self.fonts["small"].render(
            "Select your preferred resolution  —  ↑↓ to scroll, A / Enter to confirm:",
            True,
            self.P["text_dim"],
        )
        self.surface.blit(sub, (W // 2 - sub.get_width() // 2, cy))
        cy += sub.get_height() + 12

        # Scrollable resolution list
        item_h = 50
        visible = min(7, len(self._resolutions))
        start = max(0, self._res_index - visible // 2)
        start = min(start, max(0, len(self._resolutions) - visible))

        list_w = 380
        lx = (W - list_w) // 2

        # Scroll indicator — top
        if start > 0:
            arr = self.fonts["tiny"].render("▲ more", True, self.P["text_dim"])
            self.surface.blit(arr, (W // 2 - arr.get_width() // 2, cy - 14))

        for i in range(start, start + visible):
            if i >= len(self._resolutions):
                break
            res = self._resolutions[i]
            sel = i == self._res_index
            ry = cy + (i - start) * item_h
            r = pygame.Rect(lx, ry, list_w, item_h - 4)

            bg = self.P["card_hover"] if sel else self.P["card_bg"]
            pygame.draw.rect(self.surface, bg, r, border_radius=8)
            if sel:
                pygame.draw.rect(
                    self.surface, self.P["accent"], r, width=2, border_radius=8
                )

            col = self.P["text"] if sel else self.P["text_dim"]
            lbl = self.fonts["body"].render(res, True, col)
            self.surface.blit(lbl, (r.x + 20, r.y + (r.height - lbl.get_height()) // 2))
            if sel:
                dot = self.fonts["body"].render("▶", True, self.P["accent"])
                self.surface.blit(
                    dot,
                    (
                        r.right - dot.get_width() - 16,
                        r.y + (r.height - dot.get_height()) // 2,
                    ),
                )

        # Scroll indicator — bottom
        if start + visible < len(self._resolutions):
            arr = self.fonts["tiny"].render("▼ more", True, self.P["text_dim"])
            self.surface.blit(
                arr, (W // 2 - arr.get_width() // 2, cy + visible * item_h + 2)
            )

    # ── Step 3 — Audio Setup ──────────────────────────────────────────────────

    def _draw_audio(self, W: int, top: int, h: int):
        cy = top

        title = self.fonts["heading"].render("Audio Setup", True, self.P["text"])
        self.surface.blit(title, (W // 2 - title.get_width() // 2, cy))
        cy += title.get_height() + 20

        if self._loading:
            dot = "." * (int(time.time() * 3) % 4)
            msg = self.fonts["body"].render(
                f"Detecting audio devices{dot}", True, self.P["text_dim"]
            )
            self.surface.blit(msg, (W // 2 - msg.get_width() // 2, cy + 60))
            return

        sub = self.fonts["small"].render(
            "Select your audio output  —  ↑↓ navigate,  X / ← →  to play test tone:",
            True,
            self.P["text_dim"],
        )
        self.surface.blit(sub, (W // 2 - sub.get_width() // 2, cy))
        cy += sub.get_height() + 14

        item_h = 54
        visible = min(6, len(self._audio_sinks))
        start = max(0, self._audio_index - visible // 2)
        start = min(start, max(0, len(self._audio_sinks) - visible))

        list_w = 520
        lx = (W - list_w) // 2

        for i in range(start, start + visible):
            if i >= len(self._audio_sinks):
                break
            sink = self._audio_sinks[i]
            sel = i == self._audio_index
            ay = cy + (i - start) * item_h
            r = pygame.Rect(lx, ay, list_w, item_h - 4)

            bg = self.P["card_hover"] if sel else self.P["card_bg"]
            pygame.draw.rect(self.surface, bg, r, border_radius=8)
            if sel:
                pygame.draw.rect(
                    self.surface, self.P["accent"], r, width=2, border_radius=8
                )

            col = self.P["text"] if sel else self.P["text_dim"]
            name = sink if len(sink) <= 50 else sink[:47] + "…"
            lbl = self.fonts["body"].render(name, True, col)
            self.surface.blit(lbl, (r.x + 20, r.y + (r.height - lbl.get_height()) // 2))
            if sel:
                dot = self.fonts["body"].render("●", True, self.P["accent"])
                self.surface.blit(
                    dot,
                    (
                        r.right - dot.get_width() - 16,
                        r.y + (r.height - dot.get_height()) // 2,
                    ),
                )

        cy += visible * item_h + 18

        # Test-audio status line
        if self._audio_testing:
            test_lbl = "♪  Playing test tone on selected output…"
            test_col = self.P["success"]
        else:
            test_lbl = "Press  X / ← →  to test the selected output"
            test_col = self.P["text_dim"]

        ts = self.fonts["small"].render(test_lbl, True, test_col)
        self.surface.blit(ts, (W // 2 - ts.get_width() // 2, cy))

    # ── Step 4 — Controller ───────────────────────────────────────────────────

    def _draw_controller(self, W: int, top: int, h: int):
        cy = top + h // 2 - 90

        title = self.fonts["heading"].render("Controller Setup", True, self.P["text"])
        self.surface.blit(title, (W // 2 - title.get_width() // 2, cy))
        cy += title.get_height() + 32

        if self._ctrl_name:
            # ── Controller detected ──
            icon = self.fonts["title"].render("🎮", True, self.P["success"])
            self.surface.blit(icon, (W // 2 - icon.get_width() // 2, cy))
            cy += icon.get_height() + 16

            det = self.fonts["body"].render(
                f"Controller detected:  {self._ctrl_name}", True, self.P["success"]
            )
            self.surface.blit(det, (W // 2 - det.get_width() // 2, cy))
            cy += det.get_height() + 20

            hint = self.fonts["small"].render(
                "Press  A / Enter  to continue", True, self.P["text_dim"]
            )
            self.surface.blit(hint, (W // 2 - hint.get_width() // 2, cy))

        else:
            # ── Waiting for controller ──
            icon_alpha = int(120 + 80 * self._glow)
            icon = self.fonts["title"].render("🎮", True, self.P["text_dim"])
            icon.set_alpha(icon_alpha)
            self.surface.blit(icon, (W // 2 - icon.get_width() // 2, cy))
            cy += icon.get_height() + 20

            dots = "." * (int(time.time() * 2) % 4)
            wait = self.fonts["body"].render(
                f"Plug in your controller{dots}", True, self.P["text_dim"]
            )
            self.surface.blit(wait, (W // 2 - wait.get_width() // 2, cy))
            cy += wait.get_height() + 12

            sub = self.fonts["small"].render(
                "Supports USB and Bluetooth  (XInput / DInput / PS4 / PS5)",
                True,
                self.P["text_dim"],
            )
            self.surface.blit(sub, (W // 2 - sub.get_width() // 2, cy))
            cy += sub.get_height() + 28

            # Skip button
            skip_w, skip_h = 200, 44
            skip_r = pygame.Rect(W // 2 - skip_w // 2, cy, skip_w, skip_h)
            pygame.draw.rect(self.surface, self.P["card_bg"], skip_r, border_radius=8)
            pygame.draw.rect(
                self.surface, self.P["accent_dim"], skip_r, width=1, border_radius=8
            )
            skip_lbl = self.fonts["body"].render("Skip  →", True, self.P["text_dim"])
            self.surface.blit(
                skip_lbl,
                (
                    skip_r.x + (skip_r.width - skip_lbl.get_width()) // 2,
                    skip_r.y + (skip_r.height - skip_lbl.get_height()) // 2,
                ),
            )
            cy += skip_h + 8
            skip_hint = self.fonts["tiny"].render(
                "A / Enter  or  click  Next  to skip this step",
                True,
                self.P["text_dim"],
            )
            self.surface.blit(skip_hint, (W // 2 - skip_hint.get_width() // 2, cy))

    # ── Step 5 — Done ─────────────────────────────────────────────────────────

    def _draw_done(self, W: int, top: int, h: int):
        cy = top + h // 2 - 100

        # Pulsing success circle
        circle_r = 46
        glow_a = int(50 + 40 * self._glow)
        glow_s = pygame.Surface((circle_r * 2 + 24, circle_r * 2 + 24), pygame.SRCALPHA)
        pygame.draw.circle(
            glow_s,
            (*self.P["success"], glow_a),
            (circle_r + 12, circle_r + 12),
            circle_r + 12,
        )
        self.surface.blit(glow_s, (W // 2 - circle_r - 12, cy - 12))
        pygame.draw.circle(
            self.surface, self.P["success"], (W // 2, cy + circle_r), circle_r
        )
        chk = self.fonts["heading"].render("✓", True, self.P["bg"])
        self.surface.blit(
            chk, (W // 2 - chk.get_width() // 2, cy + circle_r - chk.get_height() // 2)
        )
        cy += circle_r * 2 + 26

        done_h = self.fonts["heading"].render("You're all set!", True, self.P["text"])
        self.surface.blit(done_h, (W // 2 - done_h.get_width() // 2, cy))
        cy += done_h.get_height() + 14

        sub = self.fonts["body"].render(
            "Your games are waiting.", True, self.P["text_dim"]
        )
        self.surface.blit(sub, (W // 2 - sub.get_width() // 2, cy))
        cy += sub.get_height() + 40

        # Big glowing CTA button
        btn_w, btn_h = 300, 58
        bx = W // 2 - btn_w // 2
        btn_r = pygame.Rect(bx, cy, btn_w, btn_h)

        halo = pygame.Surface((btn_w + 24, btn_h + 24), pygame.SRCALPHA)
        halo_col = (*self.P["accent"], int(55 + 45 * self._glow))
        pygame.draw.rect(halo, halo_col, halo.get_rect(), border_radius=14)
        self.surface.blit(halo, (bx - 12, cy - 12))

        pygame.draw.rect(self.surface, self.P["accent"], btn_r, border_radius=10)
        btn_lbl = self.fonts["heading"].render("Enter Launcher  ▶", True, self.P["bg"])
        self.surface.blit(
            btn_lbl,
            (
                btn_r.x + (btn_r.width - btn_lbl.get_width()) // 2,
                btn_r.y + (btn_r.height - btn_lbl.get_height()) // 2,
            ),
        )

    # ── Footer — Back / step label / Next ────────────────────────────────────

    def _draw_footer(self, W: int, H: int):
        fy = H - FOOTER_H
        surf = pygame.Surface((W, FOOTER_H), pygame.SRCALPHA)
        surf.fill((8, 8, 18, 225))
        self.surface.blit(surf, (0, fy))
        pygame.draw.line(self.surface, self.P["accent_dim"], (0, fy), (W, fy), 1)

        btn_w, btn_h = 140, 44
        by = fy + (FOOTER_H - btn_h) // 2

        # Back (hidden on Welcome)
        if self.step > STEP_WELCOME:
            back_r = pygame.Rect(PANEL_PAD, by, btn_w, btn_h)
            pygame.draw.rect(self.surface, self.P["card_bg"], back_r, border_radius=8)
            pygame.draw.rect(
                self.surface, self.P["accent_dim"], back_r, width=1, border_radius=8
            )
            back_lbl = self.fonts["body"].render("◀  Back", True, self.P["text_dim"])
            self.surface.blit(
                back_lbl,
                (
                    back_r.x + (back_r.width - back_lbl.get_width()) // 2,
                    back_r.y + (back_r.height - back_lbl.get_height()) // 2,
                ),
            )

        # Next / Enter
        is_last = self.step == STEP_DONE
        next_str = "Enter  ▶" if is_last else "Next  ▶"
        next_col = self.P["success"] if is_last else self.P["accent"]
        next_r = pygame.Rect(W - PANEL_PAD - btn_w, by, btn_w, btn_h)
        pygame.draw.rect(self.surface, next_col, next_r, border_radius=8)
        next_lbl = self.fonts["body"].render(next_str, True, self.P["bg"])
        self.surface.blit(
            next_lbl,
            (
                next_r.x + (next_r.width - next_lbl.get_width()) // 2,
                next_r.y + (next_r.height - next_lbl.get_height()) // 2,
            ),
        )

        # Centre — step counter
        step_info = self.fonts["small"].render(
            f"Step {self.step + 1} / {STEP_COUNT}  —  {STEP_NAMES[self.step]}",
            True,
            self.P["text_dim"],
        )
        self.surface.blit(
            step_info,
            (
                W // 2 - step_info.get_width() // 2,
                by + (btn_h - step_info.get_height()) // 2,
            ),
        )
