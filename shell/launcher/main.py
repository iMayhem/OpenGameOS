#!/usr/bin/env python3
"""
OpenGame OS - Game Launcher Shell
Main entry point. Initializes Pygame, loads game library, and runs the main UI loop.

Boot flow:
  systemd / init -> this script -> Pygame fullscreen -> home screen
"""

import logging
import os
import signal
import sys
import traceback

# ── Path bootstrap so sibling packages resolve correctly ─────────────────────
ROOT = os.path.dirname(os.path.abspath(__file__))
if ROOT not in sys.path:
    sys.path.insert(0, ROOT)

import pygame
from core.game_library import GameLibrary
from core.game_runner import GameRunner
from core.system_monitor import SystemMonitor
from pygame.locals import (
    JOYAXISMOTION,
    JOYBUTTONDOWN,
    JOYBUTTONUP,
    JOYDEVICEADDED,
    JOYDEVICEREMOVED,
    JOYHATMOTION,
    K_ESCAPE,
    K_F1,
    K_F4,
    K_F11,
    KEYDOWN,
    KEYUP,
    MOUSEBUTTONDOWN,
    MOUSEBUTTONUP,
    MOUSEMOTION,
    MOUSEWHEEL,
    QUIT,
)
from ui.first_boot import FirstBootWizard
from ui.game_store import GameStore
from ui.home_screen import HomeScreen
from ui.network_screen import NetworkScreen
from ui.overlay import Overlay
from ui.settings_screen import SettingsScreen
from ui.store_screen import StoreScreen

# ── Logging ──────────────────────────────────────────────────────────────────
LOG_PATH = os.path.expanduser("~/.opengameos/launcher.log")
os.makedirs(os.path.dirname(LOG_PATH), exist_ok=True)

logging.basicConfig(
    level=logging.DEBUG,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    handlers=[
        logging.FileHandler(LOG_PATH),
        logging.StreamHandler(sys.stdout),
    ],
)
log = logging.getLogger("launcher.main")

# ── Constants ─────────────────────────────────────────────────────────────────
TARGET_FPS = 60
# XInput / SDL button indices for the overlay combo (Guide + Start).
# pygame-ce exposes these as named constants; plain pygame uses raw integers.
# SDL2 XInput mapping: Guide = 8, Back = 6, Start = 7
# (exact index depends on driver; we use 8 for Guide and 7 for Start as defaults)
OVERLAY_COMBO_GUIDE: int = getattr(pygame, "CONTROLLER_BUTTON_GUIDE", 8)
OVERLAY_COMBO_START: int = getattr(pygame, "CONTROLLER_BUTTON_START", 7)

# Fallback display size when SDL can't detect the display (TTY, headless CI)
FALLBACK_W, FALLBACK_H = 1920, 1080

# ── Colour palette (shared across modules via import) ─────────────────────────
PALETTE = {
    "bg": (10, 10, 20),
    "accent": (99, 102, 241),  # indigo-500
    "accent_dim": (55, 57, 135),
    "text": (240, 240, 255),
    "text_dim": (140, 140, 160),
    "success": (34, 197, 94),
    "warning": (234, 179, 8),
    "danger": (239, 68, 68),
    "card_bg": (22, 22, 38),
    "card_hover": (32, 32, 54),
    "overlay_bg": (5, 5, 15, 200),
}


# ── AppState ──────────────────────────────────────────────────────────────────
class AppState:
    """Tiny shared-state bus passed to every screen."""

    SCREEN_HOME = "home"
    SCREEN_SETTINGS = "settings"
    SCREEN_NETWORK = "network"
    SCREEN_GAME_STORE = "game_store"
    SCREEN_STORE = "store"
    SCREEN_FIRST_BOOT = "first_boot"

    def __init__(self):
        self.current_screen: str = self.SCREEN_HOME
        self.overlay_visible: bool = False
        self.running: bool = True
        self.fullscreen: bool = True
        self.controllers: dict = {}  # joystick_id -> pygame.joystick.Joystick


# ── Controller helpers ────────────────────────────────────────────────────────
def init_controllers(state: AppState) -> None:
    pygame.joystick.init()
    for i in range(pygame.joystick.get_count()):
        js = pygame.joystick.Joystick(i)
        js.init()
        state.controllers[js.get_instance_id()] = js
        log.info(
            "Controller connected: %s (id=%d)", js.get_name(), js.get_instance_id()
        )


def handle_controller_added(event: pygame.event.Event, state: AppState) -> None:
    js = pygame.joystick.Joystick(event.device_index)
    js.init()
    state.controllers[js.get_instance_id()] = js
    log.info("Controller added: %s", js.get_name())


def handle_controller_removed(event: pygame.event.Event, state: AppState) -> None:
    iid = event.instance_id
    if iid in state.controllers:
        name = state.controllers[iid].get_name()
        state.controllers[iid].quit()
        del state.controllers[iid]
        log.info("Controller removed: %s", name)


# ── Display / Pygame init ─────────────────────────────────────────────────────
def init_display(state: AppState) -> pygame.Surface:
    """Create the Pygame display, preferring the native desktop resolution."""
    pygame.display.init()

    info = pygame.display.Info()
    w = info.current_w if info.current_w > 0 else FALLBACK_W
    h = info.current_h if info.current_h > 0 else FALLBACK_H

    flags = pygame.FULLSCREEN | pygame.HWSURFACE | pygame.DOUBLEBUF
    try:
        surface = pygame.display.set_mode((w, h), flags)
        log.info("Display: %dx%d fullscreen", w, h)
    except pygame.error:
        # Headless / Wayland fallback — windowed
        surface = pygame.display.set_mode((FALLBACK_W, FALLBACK_H))
        state.fullscreen = False
        log.warning(
            "Fullscreen failed, falling back to windowed %dx%d", FALLBACK_W, FALLBACK_H
        )

    pygame.display.set_caption("OpenGame OS Launcher")

    # Show the mouse cursor for mouse support
    pygame.mouse.set_visible(True)

    return surface


# ── Asset loader ──────────────────────────────────────────────────────────────
def load_fonts(assets_dir: str) -> dict:
    """Load UI fonts.  Falls back to Pygame's built-in font if files missing."""
    font_regular = os.path.join(assets_dir, "fonts", "Inter-Regular.ttf")
    font_bold = os.path.join(assets_dir, "fonts", "Inter-Bold.ttf")

    def _load(path: str, size: int) -> pygame.font.Font:
        if os.path.isfile(path):
            return pygame.font.Font(path, size)
        log.warning("Font not found: %s — using SysFont fallback", path)
        return pygame.font.SysFont("dejavusans", size)

    return {
        "title": _load(font_bold, 36),
        "heading": _load(font_bold, 24),
        "body": _load(font_regular, 18),
        "small": _load(font_regular, 14),
        "tiny": _load(font_regular, 11),
        "hud": _load(font_bold, 16),
    }


# ── Signal handlers ───────────────────────────────────────────────────────────
def _make_signal_handler(state: AppState):
    def handler(signum, frame):
        log.info("Signal %d received — shutting down", signum)
        state.running = False

    return handler


# ── Main ──────────────────────────────────────────────────────────────────────
def main() -> int:
    log.info("═══ OpenGame OS Launcher starting ═══")

    # ── Core Pygame init ──
    pygame.init()
    pygame.font.init()
    pygame.mixer.init(frequency=44100, size=-16, channels=2, buffer=512)

    state = AppState()

    # ── Signal handling (graceful shutdown from init / systemd) ──
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, _make_signal_handler(state))

    # ── Display ──
    screen = init_display(state)
    W, H = screen.get_size()
    clock = pygame.time.Clock()

    # ── Assets ──
    assets_dir = os.path.join(ROOT, "assets")
    fonts = load_fonts(assets_dir)

    # ── Sub-systems ──
    library = GameLibrary()
    library.scan()

    monitor = SystemMonitor()
    monitor.start()  # background thread

    runner = GameRunner()

    # ── Screens ──
    home_screen = HomeScreen(screen, fonts, library, runner, state, PALETTE)
    settings_screen = SettingsScreen(screen, fonts, state, PALETTE)
    network_screen = NetworkScreen(screen, fonts, state, PALETTE)
    store_screen = StoreScreen(screen, fonts, state, PALETTE)
    game_store = GameStore(screen, fonts, state, PALETTE)

    # First boot wizard — shown only on first run
    FIRST_BOOT_FLAG = os.path.expanduser("~/.opengameos/first_boot_done")
    if not os.path.exists(FIRST_BOOT_FLAG):
        state.current_screen = AppState.SCREEN_FIRST_BOOT

    def on_first_boot_complete():
        state.current_screen = AppState.SCREEN_HOME
        open(FIRST_BOOT_FLAG, "w").close()

    first_boot = FirstBootWizard(screen, fonts, state, PALETTE, on_first_boot_complete)

    overlay = Overlay(screen, fonts, monitor, state, PALETTE)

    # ── Controller hotplug ──
    init_controllers(state)

    # Guide + Start combo detection (per-controller)
    guide_held: set = set()  # joystick ids with guide held
    start_held: set = set()  # joystick ids with start held

    log.info("Entering main loop — resolution %dx%d", W, H)

    # ── Main loop ─────────────────────────────────────────────────────────────
    while state.running:
        dt = clock.tick(TARGET_FPS) / 1000.0  # delta-time in seconds

        # ── Event processing ──────────────────────────────────────────────────
        for event in pygame.event.get():
            # ── Window / system ──
            if event.type == QUIT:
                state.running = False

            # ── Keyboard ──
            elif event.type == KEYDOWN:
                if event.key == K_ESCAPE:
                    if state.current_screen != AppState.SCREEN_HOME:
                        state.current_screen = AppState.SCREEN_HOME
                    else:
                        state.running = False

                elif event.key == K_F1:
                    # Toggle overlay with keyboard shortcut
                    state.overlay_visible = not state.overlay_visible

                elif event.key == K_F4:
                    # Open game store
                    state.current_screen = AppState.SCREEN_GAME_STORE

                elif event.key == K_F11:
                    # Toggle fullscreen
                    if state.fullscreen:
                        pygame.display.set_mode((FALLBACK_W, FALLBACK_H))
                        state.fullscreen = False
                    else:
                        info = pygame.display.Info()
                        pygame.display.set_mode(
                            (info.current_w, info.current_h),
                            pygame.FULLSCREEN | pygame.HWSURFACE | pygame.DOUBLEBUF,
                        )
                        state.fullscreen = True
                    screen = pygame.display.get_surface()
                    W, H = screen.get_size()
                    home_screen.surface = screen
                    settings_screen.surface = screen
                    network_screen.surface = screen
                    store_screen.surface = screen
                    game_store.surface = screen
                    first_boot.surface = screen
                    overlay.surface = screen

                else:
                    # Route key events to the active screen
                    if not state.overlay_visible:
                        if state.current_screen == AppState.SCREEN_HOME:
                            home_screen.handle_keydown(event)
                        elif state.current_screen == AppState.SCREEN_SETTINGS:
                            settings_screen.handle_keydown(event)
                        elif state.current_screen == AppState.SCREEN_NETWORK:
                            network_screen.handle_keydown(event)
                        elif state.current_screen == AppState.SCREEN_STORE:
                            store_screen.handle_keydown(event)
                        elif state.current_screen == AppState.SCREEN_GAME_STORE:
                            game_store.handle_keydown(event)
                        elif state.current_screen == AppState.SCREEN_FIRST_BOOT:
                            first_boot.handle_keydown(event)

            # ── Controller hotplug ──
            elif event.type == JOYDEVICEADDED:
                handle_controller_added(event, state)
            elif event.type == JOYDEVICEREMOVED:
                handle_controller_removed(event, state)

            # ── Controller buttons ──
            elif event.type == JOYBUTTONDOWN:
                iid = event.instance_id

                # Track Guide / Start for overlay combo
                if event.button == OVERLAY_COMBO_GUIDE:
                    guide_held.add(iid)
                if event.button == OVERLAY_COMBO_START:
                    start_held.add(iid)

                # Detect combo: same controller holds both
                if iid in guide_held and iid in start_held:
                    state.overlay_visible = not state.overlay_visible
                    log.debug("Overlay toggled: %s", state.overlay_visible)

                if not state.overlay_visible:
                    if state.current_screen == AppState.SCREEN_HOME:
                        home_screen.handle_button(event)
                    elif state.current_screen == AppState.SCREEN_SETTINGS:
                        settings_screen.handle_button(event)
                    elif state.current_screen == AppState.SCREEN_NETWORK:
                        network_screen.handle_button(event)
                    elif state.current_screen == AppState.SCREEN_STORE:
                        store_screen.handle_button(event)
                    elif state.current_screen == AppState.SCREEN_GAME_STORE:
                        game_store.handle_button(event)
                    elif state.current_screen == AppState.SCREEN_FIRST_BOOT:
                        first_boot.handle_button(event)
                else:
                    overlay.handle_button(event)

            elif event.type == JOYBUTTONUP:
                iid = event.instance_id
                guide_held.discard(iid)
                start_held.discard(iid)

                if not state.overlay_visible:
                    if state.current_screen == AppState.SCREEN_HOME:
                        home_screen.handle_button_up(event)
                    elif state.current_screen == AppState.SCREEN_SETTINGS:
                        settings_screen.handle_button_up(event)
                    elif state.current_screen == AppState.SCREEN_NETWORK:
                        network_screen.handle_button_up(event)
                    elif state.current_screen == AppState.SCREEN_STORE:
                        store_screen.handle_button_up(event)
                    elif state.current_screen == AppState.SCREEN_GAME_STORE:
                        game_store.handle_button_up(event)

            # ── Controller axes (D-pad analog, thumbsticks) ──
            elif event.type == JOYAXISMOTION:
                if not state.overlay_visible:
                    if state.current_screen == AppState.SCREEN_HOME:
                        home_screen.handle_axis(event)
                    elif state.current_screen == AppState.SCREEN_SETTINGS:
                        settings_screen.handle_axis(event)
                    elif state.current_screen == AppState.SCREEN_NETWORK:
                        network_screen.handle_axis(event)
                    elif state.current_screen == AppState.SCREEN_STORE:
                        store_screen.handle_axis(event)
                    elif state.current_screen == AppState.SCREEN_GAME_STORE:
                        game_store.handle_axis(event)
                    elif state.current_screen == AppState.SCREEN_FIRST_BOOT:
                        first_boot.handle_axis(event) if hasattr(
                            first_boot, "handle_axis"
                        ) else None

            elif event.type == JOYHATMOTION:
                if not state.overlay_visible:
                    if state.current_screen == AppState.SCREEN_HOME:
                        home_screen.handle_hat(event)
                    elif state.current_screen == AppState.SCREEN_SETTINGS:
                        settings_screen.handle_hat(event)
                    elif state.current_screen == AppState.SCREEN_NETWORK:
                        network_screen.handle_hat(event)
                    elif state.current_screen == AppState.SCREEN_STORE:
                        store_screen.handle_hat(event)
                    elif state.current_screen == AppState.SCREEN_GAME_STORE:
                        game_store.handle_hat(event)

            # ── Mouse motion ──
            elif event.type == MOUSEMOTION:
                mx, my = event.pos
                if not state.overlay_visible:
                    if state.current_screen == AppState.SCREEN_HOME:
                        home_screen.handle_mouse_motion(mx, my)
                    elif state.current_screen == AppState.SCREEN_SETTINGS:
                        settings_screen.handle_mouse_motion(mx, my)
                    elif state.current_screen == AppState.SCREEN_NETWORK:
                        if hasattr(network_screen, "handle_mouse_motion"):
                            network_screen.handle_mouse_motion(mx, my)
                    elif state.current_screen == AppState.SCREEN_STORE:
                        store_screen.handle_mouse_motion(mx, my)
                    elif state.current_screen == AppState.SCREEN_GAME_STORE:
                        game_store.handle_mouse_motion(mx, my)
                    elif state.current_screen == AppState.SCREEN_FIRST_BOOT:
                        if hasattr(first_boot, "handle_mouse_motion"):
                            first_boot.handle_mouse_motion(mx, my)
                else:
                    if hasattr(overlay, "handle_mouse_motion"):
                        overlay.handle_mouse_motion(mx, my)

            # ── Mouse button down ──
            elif event.type == MOUSEBUTTONDOWN:
                mx, my = event.pos
                btn = event.button
                if not state.overlay_visible:
                    if state.current_screen == AppState.SCREEN_HOME:
                        home_screen.handle_mouse_button(btn, mx, my)
                    elif state.current_screen == AppState.SCREEN_SETTINGS:
                        settings_screen.handle_mouse_button(btn, mx, my)
                    elif state.current_screen == AppState.SCREEN_NETWORK:
                        if hasattr(network_screen, "handle_mouse_button"):
                            network_screen.handle_mouse_button(btn, mx, my)
                    elif state.current_screen == AppState.SCREEN_STORE:
                        store_screen.handle_mouse_button(btn, mx, my)
                    elif state.current_screen == AppState.SCREEN_GAME_STORE:
                        game_store.handle_mouse_button(btn, mx, my)
                    elif state.current_screen == AppState.SCREEN_FIRST_BOOT:
                        if hasattr(first_boot, "handle_mouse_button"):
                            first_boot.handle_mouse_button(btn, mx, my)
                else:
                    if hasattr(overlay, "handle_mouse_button"):
                        overlay.handle_mouse_button(btn, mx, my)

            # ── Mouse button up ──
            elif event.type == MOUSEBUTTONUP:
                mx, my = event.pos
                btn = event.button
                if not state.overlay_visible:
                    if state.current_screen == AppState.SCREEN_HOME:
                        if hasattr(home_screen, "handle_mouse_button_up"):
                            home_screen.handle_mouse_button_up(btn, mx, my)

            # ── Mouse wheel ──
            elif event.type == MOUSEWHEEL:
                dy = event.y
                if not state.overlay_visible:
                    if state.current_screen == AppState.SCREEN_HOME:
                        if hasattr(home_screen, "handle_mouse_wheel"):
                            home_screen.handle_mouse_wheel(dy)
                    elif state.current_screen == AppState.SCREEN_SETTINGS:
                        if hasattr(settings_screen, "handle_mouse_wheel"):
                            settings_screen.handle_mouse_wheel(dy)
                    elif state.current_screen == AppState.SCREEN_NETWORK:
                        if hasattr(network_screen, "handle_mouse_wheel"):
                            network_screen.handle_mouse_wheel(dy)
                    elif state.current_screen == AppState.SCREEN_STORE:
                        if hasattr(store_screen, "handle_mouse_wheel"):
                            store_screen.handle_mouse_wheel(dy)
                    elif state.current_screen == AppState.SCREEN_GAME_STORE:
                        game_store.handle_mouse_wheel(dy)

        # ── Update ────────────────────────────────────────────────────────────
        if state.current_screen == AppState.SCREEN_HOME:
            home_screen.update(dt)
        elif state.current_screen == AppState.SCREEN_SETTINGS:
            settings_screen.update(dt)
        elif state.current_screen == AppState.SCREEN_NETWORK:
            network_screen.update(dt)
        elif state.current_screen == AppState.SCREEN_STORE:
            store_screen.update(dt)
        elif state.current_screen == AppState.SCREEN_GAME_STORE:
            game_store.update(dt)
        elif state.current_screen == AppState.SCREEN_FIRST_BOOT:
            first_boot.update(dt)

        if state.overlay_visible:
            overlay.update(dt)

        # ── Render ────────────────────────────────────────────────────────────
        screen.fill(PALETTE["bg"])

        if state.current_screen == AppState.SCREEN_HOME:
            home_screen.draw()
        elif state.current_screen == AppState.SCREEN_SETTINGS:
            settings_screen.draw()
        elif state.current_screen == AppState.SCREEN_NETWORK:
            network_screen.draw()
        elif state.current_screen == AppState.SCREEN_STORE:
            store_screen.draw()
        elif state.current_screen == AppState.SCREEN_GAME_STORE:
            game_store.draw()
        elif state.current_screen == AppState.SCREEN_FIRST_BOOT:
            first_boot.draw()

        if state.overlay_visible:
            overlay.draw()

        pygame.display.flip()

    # ── Shutdown ──────────────────────────────────────────────────────────────
    log.info("Shutting down…")
    monitor.stop()
    for js in state.controllers.values():
        js.quit()
    pygame.quit()
    log.info("Launcher exited cleanly.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        log.critical("Unhandled exception:\n%s", traceback.format_exc())
        pygame.quit()
        sys.exit(1)
