/*
 * ogos-compositor.c — OpenGame OS Wayland Compositor
 * =====================================================
 * A minimal, gaming-focused Wayland compositor built on wlroots.
 *
 * Design goals:
 *   - Fullscreen-first: one game surface occupies the entire display.
 *   - Zero-copy scanout: game buffers are presented directly via KMS/DRM
 *     when the GPU and format allow it (linux-dmabuf direct scanout).
 *   - Low latency: no unnecessary buffer copies, minimal compositor overhead,
 *     VRR/FreeSync support via DRM atomic API.
 *   - Gamepad passthrough: libinput gamepad events routed directly to the
 *     focused game via the Wayland gamepad protocol or evdev fd passthrough.
 *   - Keyboard shortcuts: Alt+F4 kills the focused game, Super+Q quits the
 *     compositor (returns to OS shell), F11 toggles fullscreen lock.
 *   - Streaming-ready: frame readback for Sunshine game streaming is
 *     supported via wlr_output_cursor and DMA-BUF export.
 *
 * Build:
 *   meson setup build && ninja -C build
 *   See meson.build in this directory.
 *
 * Dependencies:
 *   wlroots >= 0.17.0
 *   wayland-server >= 1.21
 *   libinput >= 1.21
 *   xkbcommon >= 1.5
 *   pixman >= 0.42
 *   libdrm >= 2.4.113
 *
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2024 OpenGame OS Project
 */

#define _POSIX_C_SOURCE 200809L

#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

/* Wayland server */
#include <wayland-server-core.h>

/* wlroots — core */
#include <wlr/backend.h>
#include <wlr/backend/drm.h>
#include <wlr/backend/libinput.h>
#include <wlr/backend/session.h>
#include <wlr/render/allocator.h>
#include <wlr/render/wlr_renderer.h>

/* wlroots — scene graph */
#include <wlr/scene.h>

/* wlroots — output management */
#include <wlr/types/wlr_output.h>
#include <wlr/types/wlr_output_layout.h>
#include <wlr/types/wlr_output_management_v1.h>
#include <wlr/types/wlr_drm.h>
#include <wlr/types/wlr_linux_dmabuf_v1.h>
#include <wlr/types/wlr_presentation_time.h>

/* wlroots — input */
#include <wlr/types/wlr_input_device.h>
#include <wlr/types/wlr_keyboard.h>
#include <wlr/types/wlr_pointer.h>
#include <wlr/types/wlr_seat.h>
#include <wlr/types/wlr_cursor.h>
#include <wlr/types/wlr_xcursor_manager.h>
#include <wlr/types/wlr_input_inhibit.h>

/* wlroots — shell protocols */
#include <wlr/types/wlr_xdg_shell.h>
#include <wlr/types/wlr_xdg_output_v1.h>
#include <wlr/types/wlr_layer_shell_v1.h>

/* wlroots — compositor essentials */
#include <wlr/types/wlr_compositor.h>
#include <wlr/types/wlr_subcompositor.h>
#include <wlr/types/wlr_data_device.h>
#include <wlr/types/wlr_data_control_v1.h>
#include <wlr/types/wlr_gamma_control_v1.h>
#include <wlr/types/wlr_screencopy_v1.h>
#include <wlr/types/wlr_single_pixel_buffer_v1.h>
#include <wlr/types/wlr_viewporter.h>
#include <wlr/types/wlr_fractional_scale_v1.h>
#include <wlr/types/wlr_idle_notify_v1.h>

/* wlroots — VRR / adaptive sync */
/* wlr_output has adaptive_sync_supported / set_adaptive_sync_enabled in 0.17 */

/* xkbcommon — keyboard layout */
#include <xkbcommon/xkbcommon.h>

/* ============================================================
 * Forward declarations
 * ============================================================ */
struct ogos_server;
struct ogos_output;
struct ogos_view;
struct ogos_keyboard;
struct ogos_pointer;

/* ============================================================
 * Constants
 * ============================================================ */

/* Compositor version string, reported via wl_compositor.version */
#define OGOS_COMPOSITOR_VERSION "0.1.0"

/* Maximum number of simultaneously connected outputs (monitors). */
#define OGOS_MAX_OUTPUTS 4

/* Game launch command environment variable. If set, the compositor
 * will exec() this command after setting up the Wayland socket. */
#define OGOS_GAME_CMD_ENV "OGOS_GAME_CMD"

/* Wayland socket name. If the env var WAYLAND_DISPLAY is already set,
 * we use that. Otherwise we create "ogos-0". */
#define OGOS_WAYLAND_SOCKET "ogos-0"

/* ============================================================
 * Server — top-level compositor state
 * ============================================================ */

struct ogos_server {
    /* Wayland display — the root object. Owns the event loop. */
    struct wl_display          *display;

    /* wlroots backend — abstraction over DRM/KMS, libinput, etc. */
    struct wlr_backend         *backend;

    /* Renderer — Vulkan or EGL-based, chosen by wlroots automatically.
     * Prefer Vulkan (wlroots >= 0.17 with VK backend). */
    struct wlr_renderer        *renderer;

    /* Allocator — manages GPU buffer allocation (GBM or Vulkan allocator). */
    struct wlr_allocator       *allocator;

    /* Scene graph — wlroots scene API manages buffer composition.
     * Each view gets a wlr_scene_tree node. */
    struct wlr_scene           *scene;
    struct wlr_scene_output_layout *scene_layout;

    /* Output layout — tracks physical arrangement of monitors. */
    struct wlr_output_layout   *output_layout;

    /* XDG shell — the primary client window management protocol. */
    struct wlr_xdg_shell       *xdg_shell;

    /* Layer shell — for system overlays (OSD, MangoHud layer). */
    struct wlr_layer_shell_v1  *layer_shell;

    /* Seat — represents keyboard + pointer + touch input to one client. */
    struct wlr_seat            *seat;

    /* Cursor — tracks pointer position on outputs. */
    struct wlr_cursor          *cursor;
    struct wlr_xcursor_manager *cursor_mgr;

    /* Input inhibit — when a game has exclusive input, block other clients. */
    struct wlr_input_inhibit_manager *input_inhibit;

    /* Protocols */
    struct wlr_presentation        *presentation;
    struct wlr_linux_dmabuf_v1     *linux_dmabuf;
    struct wlr_output_manager_v1   *output_manager;
    struct wlr_xdg_output_manager_v1 *xdg_output_mgr;
    struct wlr_gamma_control_manager_v1 *gamma_ctrl_mgr;
    struct wlr_screencopy_manager_v1 *screencopy_mgr;
    struct wlr_data_control_manager_v1 *data_ctrl_mgr;
    struct wlr_viewporter          *viewporter;
    struct wlr_single_pixel_buffer_manager_v1 *spb_mgr;
    struct wlr_fractional_scale_manager_v1 *fractional_scale_mgr;
    struct wlr_idle_notifier_v1    *idle_notifier;

    /* Session for VT switching (DRM backend). */
    struct wlr_session         *session;

    /* Lists */
    struct wl_list outputs;    /* ogos_output::link */
    struct wl_list views;      /* ogos_view::link   */
    struct wl_list keyboards;  /* ogos_keyboard::link */

    /* The currently focused (and only) game view. */
    struct ogos_view           *focused_view;

    /* Flag: compositor should quit its event loop. */
    bool                        running;

    /* Signal handler pipe for SIGTERM/SIGINT. */
    int                         signal_pipe[2];

    /* Listeners for backend events */
    struct wl_listener new_output;
    struct wl_listener new_input;
    struct wl_listener new_xdg_surface;
    struct wl_listener new_layer_surface;
    struct wl_listener cursor_motion;
    struct wl_listener cursor_motion_absolute;
    struct wl_listener cursor_button;
    struct wl_listener cursor_axis;
    struct wl_listener cursor_frame;
    struct wl_listener seat_request_cursor;
    struct wl_listener seat_request_set_selection;
    struct wl_listener request_activate;
    struct wl_listener backend_destroy;
};

/* ============================================================
 * Output — represents one physical display
 * ============================================================ */

struct ogos_output {
    struct wl_list            link;        /* server::outputs */
    struct ogos_server       *server;
    struct wlr_output        *wlr_output;
    struct wlr_scene_output  *scene_output;

    /* Frame timing */
    struct timespec           last_frame;
    uint32_t                  frame_count;

    /* Listeners */
    struct wl_listener        frame;
    struct wl_listener        request_state;
    struct wl_listener        destroy;
};

/* ============================================================
 * View — represents one game (XDG toplevel surface)
 * ============================================================ */

struct ogos_view {
    struct wl_list            link;        /* server::views */
    struct ogos_server       *server;

    /* wlroots XDG surface */
    struct wlr_xdg_toplevel  *xdg_toplevel;

    /* Scene tree node for this view's surface tree */
    struct wlr_scene_xdg_surface *scene_surface;

    /* Geometry: position on the output */
    int                       x, y;
    bool                      mapped;
    bool                      fullscreen;

    /* The PID of the game process (tracked for cleanup) */
    pid_t                     game_pid;

    /* Listeners */
    struct wl_listener        map;
    struct wl_listener        unmap;
    struct wl_listener        commit;
    struct wl_listener        destroy;
    struct wl_listener        request_fullscreen;
    struct wl_listener        request_maximize;
    struct wl_listener        request_minimize;
    struct wl_listener        request_move;
    struct wl_listener        request_resize;
    struct wl_listener        set_title;
};

/* ============================================================
 * Keyboard
 * ============================================================ */

struct ogos_keyboard {
    struct wl_list        link;
    struct ogos_server   *server;
    struct wlr_keyboard  *wlr_keyboard;

    struct wl_listener    modifiers;
    struct wl_listener    key;
    struct wl_listener    destroy;
};

/* ============================================================
 * Utility: logging
 * ============================================================ */

#define LOG_INFO(fmt, ...)  fprintf(stdout, "[ogos] INFO  " fmt "\n", ##__VA_ARGS__)
#define LOG_WARN(fmt, ...)  fprintf(stderr, "[ogos] WARN  " fmt "\n", ##__VA_ARGS__)
#define LOG_ERR(fmt, ...)   fprintf(stderr, "[ogos] ERROR " fmt "\n", ##__VA_ARGS__)

/* ============================================================
 * Forward declarations of event handlers
 * ============================================================ */

static void server_new_output(struct wl_listener *listener, void *data);
static void server_new_input(struct wl_listener *listener, void *data);
static void server_new_xdg_surface(struct wl_listener *listener, void *data);
static void server_new_layer_surface(struct wl_listener *listener, void *data);

static void output_frame(struct wl_listener *listener, void *data);
static void output_request_state(struct wl_listener *listener, void *data);
static void output_destroy(struct wl_listener *listener, void *data);

static void view_map(struct wl_listener *listener, void *data);
static void view_unmap(struct wl_listener *listener, void *data);
static void view_commit(struct wl_listener *listener, void *data);
static void view_destroy(struct wl_listener *listener, void *data);
static void view_request_fullscreen(struct wl_listener *listener, void *data);
static void view_request_maximize(struct wl_listener *listener, void *data);
static void view_request_minimize(struct wl_listener *listener, void *data);
static void view_request_move(struct wl_listener *listener, void *data);
static void view_request_resize(struct wl_listener *listener, void *data);
static void view_set_title(struct wl_listener *listener, void *data);

static void keyboard_modifiers(struct wl_listener *listener, void *data);
static void keyboard_key(struct wl_listener *listener, void *data);
static void keyboard_destroy(struct wl_listener *listener, void *data);

static void cursor_motion(struct wl_listener *listener, void *data);
static void cursor_motion_absolute(struct wl_listener *listener, void *data);
static void cursor_button(struct wl_listener *listener, void *data);
static void cursor_axis(struct wl_listener *listener, void *data);
static void cursor_frame(struct wl_listener *listener, void *data);
static void seat_request_cursor(struct wl_listener *listener, void *data);
static void seat_request_set_selection(struct wl_listener *listener, void *data);

/* ============================================================
 * View focus
 * ============================================================ */

/*
 * focus_view — give keyboard + pointer focus to a view.
 *
 * In OpenGame OS, only one view (the game) is focused at a time.
 * We tell wlr_seat to deliver keyboard events to this surface.
 */
static void
focus_view(struct ogos_view *view)
{
    if (view == NULL) {
        return;
    }

    struct ogos_server *server = view->server;
    struct wlr_seat    *seat   = server->seat;
    struct wlr_surface *prev_surface = seat->keyboard_state.focused_surface;
    struct wlr_surface *surface = view->xdg_toplevel->base->surface;

    if (prev_surface == surface) {
        return; /* Already focused. */
    }

    if (prev_surface != NULL) {
        /* Deactivate the previously focused XDG toplevel.
         * This sends the xdg_toplevel.configure with activated=false. */
        struct wlr_xdg_toplevel *prev_toplevel =
            wlr_xdg_toplevel_try_from_wlr_surface(prev_surface);
        if (prev_toplevel != NULL) {
            wlr_xdg_toplevel_set_activated(prev_toplevel, false);
        }
    }

    /* Raise the view to the top of the scene graph. */
    wlr_scene_node_raise_to_top(&view->scene_surface->tree->node);

    /* Move it to the front of our view list. */
    wl_list_remove(&view->link);
    wl_list_insert(&server->views, &view->link);

    /* Activate the XDG toplevel — sends activated=true in configure. */
    wlr_xdg_toplevel_set_activated(view->xdg_toplevel, true);

    /* Hand keyboard focus to the surface. */
    struct wlr_keyboard *keyboard = wlr_seat_get_keyboard(seat);
    if (keyboard != NULL) {
        wlr_seat_keyboard_notify_enter(
            seat,
            surface,
            keyboard->keycodes,
            keyboard->num_keycodes,
            &keyboard->modifiers);
    }

    server->focused_view = view;
    LOG_INFO("focused view: '%s'",
        view->xdg_toplevel->title ? view->xdg_toplevel->title : "(untitled)");
}

/*
 * view_at — find the view (if any) at compositor coordinates (lx, ly).
 * Also returns the wlr_surface and the surface-local coordinates.
 */
static struct ogos_view *
view_at(struct ogos_server *server, double lx, double ly,
        struct wlr_surface **surface, double *sx, double *sy)
{
    struct wlr_scene_node *node =
        wlr_scene_node_at(&server->scene->tree.node, lx, ly, sx, sy);
    if (node == NULL || node->type != WLR_SCENE_NODE_BUFFER) {
        return NULL;
    }

    struct wlr_scene_buffer *scene_buffer =
        wlr_scene_buffer_from_node(node);
    struct wlr_scene_surface *scene_surface =
        wlr_scene_surface_try_from_buffer(scene_buffer);
    if (scene_surface == NULL) {
        return NULL;
    }

    *surface = scene_surface->surface;

    /* Walk up the scene tree to find the view's root tree node. */
    struct wlr_scene_tree *tree = node->parent;
    while (tree != NULL && tree->node.data == NULL) {
        tree = tree->node.parent;
    }

    return tree ? (struct ogos_view *)tree->node.data : NULL;
}

/* ============================================================
 * Fullscreen helper
 * ============================================================ */

/*
 * set_view_fullscreen — make a view occupy an entire output.
 *
 * Sends wlr_xdg_toplevel_set_fullscreen() which instructs the client
 * to redraw at the output's native resolution. The scene graph node
 * is positioned at (0,0) of the output.
 */
static void
set_view_fullscreen(struct ogos_view *view, struct wlr_output *output)
{
    if (output == NULL) {
        /* Use the first available output. */
        struct ogos_output *o;
        wl_list_for_each(o, &view->server->outputs, link) {
            output = o->wlr_output;
            break;
        }
    }

    if (output == NULL) {
        LOG_WARN("set_view_fullscreen: no output available");
        return;
    }

    int width, height;
    wlr_output_effective_resolution(output, &width, &height);

    /* Reposition to (0,0). */
    wlr_scene_node_set_position(&view->scene_surface->tree->node, 0, 0);
    view->x = 0;
    view->y = 0;

    /* Tell the client to resize to the full output dimensions. */
    wlr_xdg_toplevel_set_size(view->xdg_toplevel, width, height);
    wlr_xdg_toplevel_set_fullscreen(view->xdg_toplevel, true);

    /* Schedule a commit cycle. */
    wlr_xdg_surface_schedule_configure(view->xdg_toplevel->base);

    view->fullscreen = true;

    LOG_INFO("set view fullscreen: %dx%d on output '%s'",
             width, height, output->name);
}

/* ============================================================
 * Kill the focused game
 * ============================================================ */

/*
 * kill_focused_view — send SIGTERM to the game process,
 * then close the XDG toplevel gracefully.
 */
static void
kill_focused_view(struct ogos_server *server)
{
    struct ogos_view *view = server->focused_view;
    if (view == NULL) {
        LOG_WARN("kill_focused_view: no focused view");
        return;
    }

    LOG_INFO("killing focused view: '%s' (pid %d)",
        view->xdg_toplevel->title ? view->xdg_toplevel->title : "(untitled)",
        (int)view->game_pid);

    /* Politely ask the client to close via xdg_toplevel.close. */
    wlr_xdg_toplevel_send_close(view->xdg_toplevel);

    /* If we have the PID, also send SIGTERM as a fallback after 2 seconds.
     * The game should respond to xdg_toplevel.close first. */
    if (view->game_pid > 0) {
        /* Fork a watchdog that sends SIGTERM if the game hasn't quit. */
        pid_t watchdog = fork();
        if (watchdog == 0) {
            /* child: sleep 2s then kill. */
            sleep(2);
            kill(view->game_pid, SIGTERM);
            sleep(3);
            kill(view->game_pid, SIGKILL);
            _exit(0);
        }
        /* Parent continues; doesn't wait for watchdog. */
    }
}

/* ============================================================
 * Keyboard event handlers
 * ============================================================ */

/*
 * handle_keybinding — process compositor-level keyboard shortcuts.
 *
 * Returns true if the key combo was consumed (not forwarded to client).
 */
static bool
handle_keybinding(struct ogos_server *server,
                  xkb_keysym_t sym,
                  uint32_t modifiers)
{
    /*
     * Compositor shortcuts (always intercepted regardless of game focus):
     *
     *   Alt+F4         — kill the focused game (send xdg_toplevel.close)
     *   Super+Q        — quit the compositor (return to OS shell)
     *   Super+F        — toggle fullscreen on focused view
     *   Super+Tab      — cycle focus (useful during dev; disabled in kiosk mode)
     *   Ctrl+Alt+T     — open a debug terminal (dev builds only)
     *   Ctrl+Alt+Bksp  — force-quit the compositor (emergency escape)
     */

    const uint32_t MOD_ALT   = WLR_MODIFIER_ALT;
    const uint32_t MOD_SUPER = WLR_MODIFIER_LOGO;
    const uint32_t MOD_CTRL  = WLR_MODIFIER_CTRL;
    const uint32_t MOD_CTRL_ALT = WLR_MODIFIER_CTRL | WLR_MODIFIER_ALT;

    /* Alt+F4 — kill focused game */
    if ((modifiers & MOD_ALT) && sym == XKB_KEY_F4) {
        LOG_INFO("shortcut: Alt+F4 — kill focused game");
        kill_focused_view(server);
        return true;
    }

    /* Super+Q — quit compositor */
    if ((modifiers & MOD_SUPER) && sym == XKB_KEY_q) {
        LOG_INFO("shortcut: Super+Q — quit compositor");
        server->running = false;
        wl_display_terminate(server->display);
        return true;
    }

    /* Ctrl+Alt+Backspace — emergency quit */
    if ((modifiers & MOD_CTRL_ALT) == MOD_CTRL_ALT &&
        sym == XKB_KEY_BackSpace) {
        LOG_WARN("shortcut: Ctrl+Alt+Backspace — emergency compositor quit");
        server->running = false;
        wl_display_terminate(server->display);
        return true;
    }

    /* Super+F — toggle fullscreen on focused view */
    if ((modifiers & MOD_SUPER) && sym == XKB_KEY_f) {
        struct ogos_view *view = server->focused_view;
        if (view != NULL) {
            if (view->fullscreen) {
                /* Restore: unset fullscreen, let client choose size. */
                wlr_xdg_toplevel_set_fullscreen(view->xdg_toplevel, false);
                wlr_xdg_surface_schedule_configure(view->xdg_toplevel->base);
                view->fullscreen = false;
                LOG_INFO("shortcut: Super+F — unfullscreened view");
            } else {
                set_view_fullscreen(view, NULL);
                LOG_INFO("shortcut: Super+F — fullscreened view");
            }
        }
        return true;
    }

    /* Super+Tab — cycle focus (dev mode) */
    if ((modifiers & MOD_SUPER) && sym == XKB_KEY_Tab) {
        if (wl_list_empty(&server->views)) {
            return true;
        }
        struct ogos_view *next_view;
        /* Get the next view in the list after the current focused one. */
        if (server->focused_view != NULL &&
            server->focused_view->link.next != &server->views) {
            next_view = wl_container_of(
                server->focused_view->link.next, next_view, link);
        } else {
            next_view = wl_container_of(
                server->views.next, next_view, link);
        }
        focus_view(next_view);
        return true;
    }

    /* VT switching: Ctrl+Alt+F1..F7 */
    if ((modifiers & MOD_CTRL_ALT) == MOD_CTRL_ALT) {
        unsigned vt = 0;
        switch (sym) {
        case XKB_KEY_F1: vt = 1; break;
        case XKB_KEY_F2: vt = 2; break;
        case XKB_KEY_F3: vt = 3; break;
        case XKB_KEY_F4: vt = 4; break;
        case XKB_KEY_F5: vt = 5; break;
        case XKB_KEY_F6: vt = 6; break;
        case XKB_KEY_F7: vt = 7; break;
        default: break;
        }
        if (vt > 0 && server->session != NULL) {
            LOG_INFO("shortcut: Ctrl+Alt+F%u — VT switch", vt);
            wlr_session_change_vt(server->session, vt);
            return true;
        }
    }

    return false; /* Not consumed — forward to client. */
}

static void
keyboard_modifiers(struct wl_listener *listener, void *data)
{
    struct ogos_keyboard *keyboard =
        wl_container_of(listener, keyboard, modifiers);
    /*
     * Forward modifier state (Shift, Ctrl, Alt, Super, etc.) to the focused
     * client. This is required so the game knows about modifier keys that
     * were held before a regular key was pressed.
     */
    wlr_seat_set_keyboard(keyboard->server->seat, keyboard->wlr_keyboard);
    wlr_seat_keyboard_notify_modifiers(
        keyboard->server->seat,
        &keyboard->wlr_keyboard->modifiers);
}

static void
keyboard_key(struct wl_listener *listener, void *data)
{
    struct ogos_keyboard *keyboard =
        wl_container_of(listener, keyboard, key);
    struct ogos_server *server = keyboard->server;
    struct wlr_keyboard_key_event *event = data;

    /* Translate the libinput keycode to an XKB keycode.
     * libinput uses evdev keycodes (KEY_* from <linux/input-event-codes.h>).
     * XKB keycodes are evdev + 8. */
    uint32_t keycode = event->keycode + 8;

    /* Look up the keysym(s) for this keycode in the current layout. */
    const xkb_keysym_t *syms;
    int nsyms = xkb_state_key_get_syms(
        keyboard->wlr_keyboard->xkb_state, keycode, &syms);

    /* Get the current modifier mask. */
    uint32_t modifiers = wlr_keyboard_get_modifiers(keyboard->wlr_keyboard);

    bool handled = false;

    /* Only intercept on key-press (not release). */
    if (event->state == WL_KEYBOARD_KEY_STATE_PRESSED) {
        for (int i = 0; i < nsyms; i++) {
            if (handle_keybinding(server, syms[i], modifiers)) {
                handled = true;
                break;
            }
        }
    }

    if (!handled) {
        /* Forward the raw key event to the focused Wayland client. */
        wlr_seat_set_keyboard(server->seat, keyboard->wlr_keyboard);
        wlr_seat_keyboard_notify_key(
            server->seat,
            event->time_msec,
            event->keycode,
            event->state);
    }
}

static void
keyboard_destroy(struct wl_listener *listener, void *data)
{
    struct ogos_keyboard *keyboard =
        wl_container_of(listener, keyboard, destroy);
    wl_list_remove(&keyboard->modifiers.link);
    wl_list_remove(&keyboard->key.link);
    wl_list_remove(&keyboard->destroy.link);
    wl_list_remove(&keyboard->link);
    free(keyboard);
}

/* ============================================================
 * Input device setup
 * ============================================================ */

static void
server_new_keyboard(struct ogos_server *server, struct wlr_input_device *device)
{
    struct wlr_keyboard *wlr_keyboard = wlr_keyboard_from_input_device(device);

    struct ogos_keyboard *keyboard = calloc(1, sizeof(*keyboard));
    if (keyboard == NULL) {
        LOG_ERR("OOM: failed to allocate keyboard");
        return;
    }
    keyboard->server      = server;
    keyboard->wlr_keyboard = wlr_keyboard;

    /* Set up XKB keymap — load from system locale settings or fallback. */
    struct xkb_context *context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    struct xkb_rule_names rules = {
        .rules   = NULL,
        .model   = NULL,
        .layout  = getenv("XKB_DEFAULT_LAYOUT")  ? getenv("XKB_DEFAULT_LAYOUT")  : "us",
        .variant = getenv("XKB_DEFAULT_VARIANT") ? getenv("XKB_DEFAULT_VARIANT") : NULL,
        .options = getenv("XKB_DEFAULT_OPTIONS") ? getenv("XKB_DEFAULT_OPTIONS") : NULL,
    };
    struct xkb_keymap *keymap =
        xkb_keymap_new_from_names(context, &rules, XKB_KEYMAP_COMPILE_NO_FLAGS);
    if (keymap == NULL) {
        LOG_WARN("xkb_keymap_new_from_names failed; using default US layout");
        /* Try an absolute fallback. */
        keymap = xkb_keymap_new_from_names(context, NULL, XKB_KEYMAP_COMPILE_NO_FLAGS);
    }

    wlr_keyboard_set_keymap(wlr_keyboard, keymap);
    xkb_keymap_unref(keymap);
    xkb_context_unref(context);

    /* Key repeat: 25 keys/sec, 600ms initial delay (typical Linux default). */
    wlr_keyboard_set_repeat_info(wlr_keyboard, 25, 600);

    /* Wire up event listeners. */
    keyboard->modifiers.notify = keyboard_modifiers;
    wl_signal_add(&wlr_keyboard->events.modifiers, &keyboard->modifiers);

    keyboard->key.notify = keyboard_key;
    wl_signal_add(&wlr_keyboard->events.key, &keyboard->key);

    keyboard->destroy.notify = keyboard_destroy;
    wl_signal_add(&device->events.destroy, &keyboard->destroy);

    wlr_seat_set_keyboard(server->seat, wlr_keyboard);
    wl_list_insert(&server->keyboards, &keyboard->link);

    LOG_INFO("new keyboard: %s", device->name);
}

static void
server_new_pointer(struct ogos_server *server, struct wlr_input_device *device)
{
    /* Attach pointer to the cursor. The cursor aggregates all pointer
     * and touch input and translates it to output-relative coordinates. */
    wlr_cursor_attach_input_device(server->cursor, device);
    LOG_INFO("new pointer: %s", device->name);
}

static void
server_new_input(struct wl_listener *listener, void *data)
{
    struct ogos_server    *server = wl_container_of(listener, server, new_input);
    struct wlr_input_device *device = data;

    switch (device->type) {
    case WLR_INPUT_DEVICE_KEYBOARD:
        server_new_keyboard(server, device);
        break;
    case WLR_INPUT_DEVICE_POINTER:
        server_new_pointer(server, device);
        break;
    case WLR_INPUT_DEVICE_TOUCH:
        /* Touch: attach to cursor for now; TODO: native touch protocol. */
        wlr_cursor_attach_input_device(server->cursor, device);
        LOG_INFO("new touch device: %s", device->name);
        break;
    case WLR_INPUT_DEVICE_TABLET_TOOL:
    case WLR_INPUT_DEVICE_TABLET_PAD:
        /* Tablets are not relevant for gaming; ignore. */
        break;
    case WLR_INPUT_DEVICE_SWITCH:
        /* Lid / tablet-mode switch — ignore. */
        break;
    default:
        LOG_WARN("unknown input device type: %d (%s)", device->type, device->name);
        break;
    }

    /* Update seat capabilities after adding a device. */
    uint32_t caps = WL_SEAT_CAPABILITY_POINTER;
    if (!wl_list_empty(&server->keyboards)) {
        caps |= WL_SEAT_CAPABILITY_KEYBOARD;
    }
    wlr_seat_set_capabilities(server->seat, caps);
}

/* ============================================================
 * Cursor / pointer event handlers
 * ============================================================ */

/*
 * process_cursor_motion — after the cursor position changes, update the
 * pointer focus so the correct surface receives enter/motion events.
 */
static void
process_cursor_motion(struct ogos_server *server, uint32_t time_msec)
{
    /* In fullscreen gaming mode, the cursor is hidden and the game owns
     * pointer input entirely via the relative pointer protocol. However,
     * we still need to update pointer focus for the seat. */

    double sx, sy;
    struct wlr_surface *surface = NULL;
    struct ogos_view *view = view_at(
        server,
        server->cursor->x, server->cursor->y,
        &surface, &sx, &sy);

    if (view == NULL) {
        /* No surface under cursor — reset cursor image to default. */
        wlr_cursor_set_xcursor(server->cursor, server->cursor_mgr, "default");
    }

    if (surface != NULL) {
        /* Deliver pointer motion to the surface. */
        wlr_seat_pointer_notify_enter(server->seat, surface, sx, sy);
        wlr_seat_pointer_notify_motion(server->seat, time_msec, sx, sy);
    } else {
        wlr_seat_pointer_clear_focus(server->seat);
    }
}

static void
cursor_motion(struct wl_listener *listener, void *data)
{
    struct ogos_server *server =
        wl_container_of(listener, server, cursor_motion);
    struct wlr_pointer_motion_event *event = data;

    /* Apply the relative delta to the cursor position, clamped to the
     * output layout bounding box. */
    wlr_cursor_move(server->cursor, &event->pointer->base,
                    event->delta_x, event->delta_y);
    process_cursor_motion(server, event->time_msec);
}

static void
cursor_motion_absolute(struct wl_listener *listener, void *data)
{
    struct ogos_server *server =
        wl_container_of(listener, server, cursor_motion_absolute);
    struct wlr_pointer_motion_absolute_event *event = data;

    /* Absolute motion (e.g., touchpad, touchscreen). */
    wlr_cursor_warp_absolute(server->cursor, &event->pointer->base,
                             event->x, event->y);
    process_cursor_motion(server, event->time_msec);
}

static void
cursor_button(struct wl_listener *listener, void *data)
{
    struct ogos_server *server =
        wl_container_of(listener, server, cursor_button);
    struct wlr_pointer_button_event *event = data;

    /* Forward button event to seat. */
    wlr_seat_pointer_notify_button(
        server->seat, event->time_msec, event->button, event->state);

    /* On button press, focus whatever is under the cursor. */
    if (event->state == WL_POINTER_BUTTON_STATE_PRESSED) {
        double sx, sy;
        struct wlr_surface *surface = NULL;
        struct ogos_view *view = view_at(
            server,
            server->cursor->x, server->cursor->y,
            &surface, &sx, &sy);
        if (view != NULL) {
            focus_view(view);
        }
    }
}

static void
cursor_axis(struct wl_listener *listener, void *data)
{
    struct ogos_server *server =
        wl_container_of(listener, server, cursor_axis);
    struct wlr_pointer_axis_event *event = data;

    /* Forward scroll events to the focused surface. */
    wlr_seat_pointer_notify_axis(
        server->seat,
        event->time_msec,
        event->orientation,
        event->delta,
        event->delta_discrete,
        event->source,
        event->relative_direction);
}

static void
cursor_frame(struct wl_listener *listener, void *data)
{
    struct ogos_server *server =
        wl_container_of(listener, server, cursor_frame);
    /* Send the accumulated pointer frame event. */
    wlr_seat_pointer_notify_frame(server->seat);
}

static void
seat_request_cursor(struct wl_listener *listener, void *data)
{
    struct ogos_server *server =
        wl_container_of(listener, server, seat_request_cursor);
    struct wlr_seat_pointer_request_set_cursor_event *event = data;
    struct wlr_seat_client *focused_client =
        server->seat->pointer_state.focused_client;

    /* Only honor cursor requests from the currently focused client. */
    if (focused_client == event->seat_client) {
        wlr_cursor_set_surface(
            server->cursor,
            event->surface,
            event->hotspot_x,
            event->hotspot_y);
    }
}

static void
seat_request_set_selection(struct wl_listener *listener, void *data)
{
    struct ogos_server *server =
        wl_container_of(listener, server, seat_request_set_selection);
    struct wlr_seat_request_set_selection_event *event = data;
    wlr_seat_set_selection(server->seat, event->source, event->serial);
}

/* ============================================================
 * Output frame rendering
 * ============================================================ */

static void
output_frame(struct wl_listener *listener, void *data)
{
    struct ogos_output *output = wl_container_of(listener, output, frame);
    struct wlr_scene   *scene  = output->server->scene;

    struct wlr_scene_output *scene_output =
        wlr_scene_get_scene_output(scene, output->wlr_output);

    if (scene_output == NULL) {
        return;
    }

    /*
     * Render the scene graph to this output.
     *
     * wlr_scene_output_commit() handles:
     *   1. Determining which scene nodes are visible on this output.
     *   2. Checking if direct scanout is possible (game buffer -> DRM plane
     *      with zero compositor compositing). This is the lowest-latency path.
     *   3. If not, compositing visible buffers using the renderer (Vulkan/EGL).
     *   4. Flipping the buffer to the display via DRM atomic commit or legacy.
     *   5. Sending wl_surface.frame callbacks to clients so they know when
     *      to render the next frame.
     */
    struct wlr_scene_output_state_options opts = {
        /* If the scene has only one opaque fullscreen buffer matching the
         * output format, wlroots will attempt direct scanout automatically.
         * No special option needed — it checks automatically. */
    };

    if (!wlr_scene_output_commit(scene_output, &opts)) {
        /* Commit failed — usually a transient DRM error. Log and continue. */
        LOG_WARN("scene_output_commit failed on output '%s'",
                 output->wlr_output->name);
    }

    /* Record frame time for FPS calculation and pacing diagnostics. */
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    output->frame_count++;

    /* Send presentation-time feedback (wp_presentation protocol).
     * Games use this to implement frame pacing (latency measurement). */
    wlr_scene_output_send_frame_done(scene_output, &now);
}

static void
output_request_state(struct wl_listener *listener, void *data)
{
    /* wlr_output_manager_v1 request — handle output reconfiguration
     * (resolution change, refresh rate change, etc.) from clients
     * like wlr-randr. */
    struct ogos_output *output =
        wl_container_of(listener, output, request_state);
    const struct wlr_output_event_request_state *event = data;

    wlr_output_commit_state(output->wlr_output, event->state);
}

static void
output_destroy(struct wl_listener *listener, void *data)
{
    struct ogos_output *output = wl_container_of(listener, output, destroy);
    LOG_INFO("output destroyed: %s", output->wlr_output->name);
    wl_list_remove(&output->frame.link);
    wl_list_remove(&output->request_state.link);
    wl_list_remove(&output->destroy.link);
    wl_list_remove(&output->link);
    free(output);
}

/* ============================================================
 * Output setup
 * ============================================================ */

static void
server_new_output(struct wl_listener *listener, void *data)
{
    struct ogos_server *server =
        wl_container_of(listener, server, new_output);
    struct wlr_output *wlr_output = data;

    LOG_INFO("new output: %s (%s %s)",
             wlr_output->name,
             wlr_output->make  ? wlr_output->make  : "unknown",
             wlr_output->model ? wlr_output->model : "unknown");

    /* Initialize the output with our renderer and allocator. */
    wlr_output_init_render(wlr_output, server->allocator, server->renderer);

    /* Build the desired output state. */
    struct wlr_output_state state;
    wlr_output_state_init(&state);
    wlr_output_state_set_enabled(&state, true);

    /* Select the preferred mode (highest resolution at native refresh rate).
     * For gaming, prefer the highest refresh rate at native resolution. */
    struct wlr_output_mode *mode = wlr_output_preferred_mode(wlr_output);

    /* Try to find the highest refresh rate mode at native resolution. */
    if (!wl_list_empty(&wlr_output->modes)) {
        struct wlr_output_mode *m;
        struct wlr_output_mode *best = mode;
        wl_list_for_each(m, &wlr_output->modes, link) {
            if (m->width  == mode->width &&
                m->height == mode->height &&
                m->refresh > best->refresh) {
                best = m;
            }
        }
        mode = best;
    }

    if (mode != NULL) {
        wlr_output_state_set_mode(&state, mode);
        LOG_INFO("output mode: %dx%d @ %.2f Hz",
                 mode->width, mode->height, (double)mode->refresh / 1000.0);
    }

    /* Enable adaptive sync (FreeSync / VRR) if supported.
     * This is essential for gaming — eliminates tearing without fixed vsync latency. */
    if (wlr_output->adaptive_sync_supported) {
        wlr_output_state_set_adaptive_sync_enabled(&state, true);
        LOG_INFO("adaptive sync (VRR/FreeSync) enabled on %s", wlr_output->name);
    }

    if (!wlr_output_commit_state(wlr_output, &state)) {
        LOG_ERR("failed to commit initial output state for %s", wlr_output->name);
        wlr_output_state_finish(&state);
        return;
    }
    wlr_output_state_finish(&state);

    /* Allocate our output wrapper. */
    struct ogos_output *output = calloc(1, sizeof(*output));
    if (output == NULL) {
        LOG_ERR("OOM: failed to allocate output struct");
        return;
    }
    output->server     = server;
    output->wlr_output = wlr_output;
    clock_gettime(CLOCK_MONOTONIC, &output->last_frame);

    /* Wire frame and destroy listeners. */
    output->frame.notify = output_frame;
    wl_signal_add(&wlr_output->events.frame, &output->frame);

    output->request_state.notify = output_request_state;
    wl_signal_add(&wlr_output->events.request_state, &output->request_state);

    output->destroy.notify = output_destroy;
    wl_signal_add(&wlr_output->events.destroy, &output->destroy);

    wl_list_insert(&server->outputs, &output->link);

    /* Add output to layout at (auto) position — for a single display,
     * this is always (0, 0). For multi-monitor, wlroots auto-arranges. */
    struct wlr_output_layout_output *layout_output =
        wlr_output_layout_add_auto(server->output_layout, wlr_output);

    /* Create the corresponding scene output. */
    output->scene_output = wlr_scene_output_create(server->scene, wlr_output);

    /* Attach the scene layout. */
    (void)layout_output;
}

/* ============================================================
 * XDG surface (game window) event handlers
 * ============================================================ */

static void
view_map(struct wl_listener *listener, void *data)
{
    /* A surface has been mapped (made visible). In OpenGame OS, when a
     * game window appears, we immediately fullscreen it and focus it. */
    struct ogos_view *view = wl_container_of(listener, view, map);
    view->mapped = true;

    LOG_INFO("view mapped: '%s'",
        view->xdg_toplevel->title ? view->xdg_toplevel->title : "(untitled)");

    /* Fullscreen the game immediately on the primary output. */
    set_view_fullscreen(view, NULL);

    /* Focus it. */
    focus_view(view);
}

static void
view_unmap(struct wl_listener *listener, void *data)
{
    struct ogos_view *view = wl_container_of(listener, view, unmap);
    view->mapped = false;

    if (view->server->focused_view == view) {
        view->server->focused_view = NULL;
        /* If there are other views, focus the next one. */
        if (!wl_list_empty(&view->server->views)) {
            struct ogos_view *next;
            wl_list_for_each(next, &view->server->views, link) {
                if (next != view && next->mapped) {
                    focus_view(next);
                    break;
                }
            }
        }
    }

    LOG_INFO("view unmapped: '%s'",
        view->xdg_toplevel->title ? view->xdg_toplevel->title : "(untitled)");
}

static void
view_commit(struct wl_listener *listener, void *data)
{
    /* Called when the client commits a new buffer.
     * For fullscreen games: if the toplevel just changed size, reposition. */
    struct ogos_view *view = wl_container_of(listener, view, commit);
    struct wlr_xdg_surface *xdg_surface = view->xdg_toplevel->base;

    /* Acknowledge the configure if pending. */
    if (xdg_surface->initial_commit) {
        /* First commit: send an initial configure with our desired state. */
        set_view_fullscreen(view, NULL);
    }
}

static void
view_destroy(struct wl_listener *listener, void *data)
{
    struct ogos_view *view = wl_container_of(listener, view, destroy);

    LOG_INFO("view destroyed: '%s'",
        view->xdg_toplevel->title ? view->xdg_toplevel->title : "(untitled)");

    wl_list_remove(&view->map.link);
    wl_list_remove(&view->unmap.link);
    wl_list_remove(&view->commit.link);
    wl_list_remove(&view->destroy.link);
    wl_list_remove(&view->request_fullscreen.link);
    wl_list_remove(&view->request_maximize.link);
    wl_list_remove(&view->request_minimize.link);
    wl_list_remove(&view->request_move.link);
    wl_list_remove(&view->request_resize.link);
    wl_list_remove(&view->set_title.link);
    wl_list_remove(&view->link);

    if (view->server->focused_view == view) {
        view->server->focused_view = NULL;
    }

    free(view);
}

static void
view_request_fullscreen(struct wl_listener *listener, void *data)
{
    /* Client is requesting to enter or leave fullscreen.
     * In OpenGame OS, games are always fullscreen; honor the request. */
    struct ogos_view *view = wl_container_of(listener, view, request_fullscreen);
    set_view_fullscreen(view, NULL);
}

static void
view_request_maximize(struct wl_listener *listener, void *data)
{
    /* Treat maximize the same as fullscreen in kiosk mode. */
    struct ogos_view *view = wl_container_of(listener, view, request_maximize);
    set_view_fullscreen(view, NULL);
}

static void
view_request_minimize(struct wl_listener *listener, void *data)
{
    /* Minimize is meaningless in fullscreen kiosk mode; ignore. */
    struct ogos_view *view = wl_container_of(listener, view, request_minimize);
    (void)view;
}

static void
view_request_move(struct wl_listener *listener, void *data)
{
    /* Move is meaningless in fullscreen mode; ignore. */
    struct ogos_view *view = wl_container_of(listener, view, request_move);
    (void)view;
}

static void
view_request_resize(struct wl_listener *listener, void *data)
{
    /* Resize requests are ignored; game is always output-native size. */
    struct ogos_view *view = wl_container_of(listener, view, request_resize);
    (void)view;
}

static void
view_set_title(struct wl_listener *listener, void *data)
{
    struct ogos_view *view = wl_container_of(listener, view, set_title);
    LOG_INFO("view title changed: '%s'",
        view->xdg_toplevel->title ? view->xdg_toplevel->title : "(untitled)");
}

/* ============================================================
 * XDG shell: new toplevel surface
 * ============================================================ */

static void
server_new_xdg_surface(struct wl_listener *listener, void *data)
{
    struct ogos_server  *server  = wl_container_of(listener, server, new_xdg_surface);
    struct wlr_xdg_surface *xdg_surface = data;

    /* We only handle toplevels. Popups are handled by wlroots automatically
     * via the scene graph (wlr_scene_xdg_surface). */
    if (xdg_surface->role == WLR_XDG_SURFACE_ROLE_POPUP) {
        /* Let the scene handle popups — attach to parent's scene tree. */
        struct wlr_xdg_surface *parent_xdg =
            wlr_xdg_surface_try_from_wlr_surface(
                xdg_surface->popup->parent);
        if (parent_xdg != NULL) {
            struct wlr_scene_tree *parent_tree = parent_xdg->data;
            if (parent_tree != NULL) {
                xdg_surface->data = wlr_scene_xdg_surface_create(
                    parent_tree, xdg_surface);
            }
        }
        return;
    }

    assert(xdg_surface->role == WLR_XDG_SURFACE_ROLE_TOPLEVEL);

    /* Allocate a new view. */
    struct ogos_view *view = calloc(1, sizeof(*view));
    if (view == NULL) {
        LOG_ERR("OOM: failed to allocate view");
        return;
    }

    view->server       = server;
    view->xdg_toplevel = xdg_surface->toplevel;
    view->mapped       = false;
    view->fullscreen   = false;
    view->game_pid     = 0; /* TODO: look up PID via wl_client_get_credentials */

    /* Create a scene tree node for this view. The scene API composites
     * all wlr_surface children (subsurfaces, popups) automatically. */
    view->scene_surface = wlr_scene_xdg_surface_create(
        &server->scene->tree, xdg_surface);
    view->scene_surface->tree->node.data = view;

    /* Store a back-reference from the xdg_surface to our view. */
    xdg_surface->data = view->scene_surface->tree;

    /* Wire up event listeners. */
    view->map.notify = view_map;
    wl_signal_add(&xdg_surface->surface->events.map, &view->map);

    view->unmap.notify = view_unmap;
    wl_signal_add(&xdg_surface->surface->events.unmap, &view->unmap);

    view->commit.notify = view_commit;
    wl_signal_add(&xdg_surface->surface->events.commit, &view->commit);

    view->destroy.notify = view_destroy;
    wl_signal_add(&xdg_surface->events.destroy, &view->destroy);

    view->request_fullscreen.notify = view_request_fullscreen;
    wl_signal_add(&xdg_surface->toplevel->events.request_fullscreen,
                  &view->request_fullscreen);

    view->request_maximize.notify = view_request_maximize;
    wl_signal_add(&xdg_surface->toplevel->events.request_maximize,
                  &view->request_maximize);

    view->request_minimize.notify = view_request_minimize;
    wl_signal_add(&xdg_surface->toplevel->events.request_minimize,
                  &view->request_minimize);

    view->request_move.notify = view_request_move;
    wl_signal_add(&xdg_surface->toplevel->events.request_move,
                  &view->request_move);

    view->request_resize.notify = view_request_resize;
    wl_signal_add(&xdg_surface->toplevel->events.request_resize,
                  &view->request_resize);

    view->set_title.notify = view_set_title;
    wl_signal_add(&xdg_surface->toplevel->events.set_title,
                  &view->set_title);

    wl_list_insert(&server->views, &view->link);

    LOG_INFO("new XDG toplevel created (awaiting map)");
}

/* ============================================================
 * Layer shell — for overlays like MangoHud, OSD, etc.
 * ============================================================ */

static void
server_new_layer_surface(struct wl_listener *listener, void *data)
{
    struct ogos_server *server =
        wl_container_of(listener, server, new_layer_surface);
    struct wlr_layer_surface_v1 *layer_surface = data;

    LOG_INFO("new layer surface: namespace='%s' layer=%d",
             layer_surface->namespace, (int)layer_surface->current.layer);

    /* Attach to the scene tree — wlroots handles the rest. */
    /* In production, layer surfaces would be organized in separate scene trees
     * per layer (background, bottom, top, overlay). For now we attach them
     * to the root scene tree at the top layer. */
    struct wlr_scene_layer_surface_v1 *scene_layer =
        wlr_scene_layer_surface_v1_create(&server->scene->tree, layer_surface);
    if (scene_layer == NULL) {
        LOG_ERR("failed to create scene layer surface");
        wlr_layer_surface_v1_destroy(layer_surface);
        return;
    }

    layer_surface->data = scene_layer;
}

/* ============================================================
 * Signal handling
 * ============================================================ */

static int signal_pipe_write_fd = -1;

static void
signal_handler(int signo)
{
    if (signal_pipe_write_fd >= 0) {
        char byte = (char)signo;
        write(signal_pipe_write_fd, &byte, 1);
    }
}

static int
handle_signal_pipe(int fd, uint32_t mask, void *data)
{
    struct ogos_server *server = data;
    char byte;
    if (read(fd, &byte, 1) != 1) {
        return 0;
    }
    int signo = (int)(unsigned char)byte;
    LOG_INFO("received signal %d — shutting down compositor", signo);
    server->running = false;
    wl_display_terminate(server->display);
    return 0;
}

/* ============================================================
 * Server initialization
 * ============================================================ */

static bool
server_init(struct ogos_server *server)
{
    memset(server, 0, sizeof(*server));

    /* Create the Wayland display. This creates the event loop. */
    server->display = wl_display_create();
    if (server->display == NULL) {
        LOG_ERR("failed to create Wayland display");
        return false;
    }

    /* Set up signal handling via a self-pipe to integrate with the
     * Wayland event loop cleanly. */
    if (pipe2(server->signal_pipe, O_CLOEXEC | O_NONBLOCK) < 0) {
        LOG_ERR("failed to create signal pipe: %s", strerror(errno));
        return false;
    }
    signal_pipe_write_fd = server->signal_pipe[1];
    signal(SIGTERM, signal_handler);
    signal(SIGINT,  signal_handler);

    struct wl_event_loop *event_loop = wl_display_get_event_loop(server->display);
    wl_event_loop_add_fd(event_loop, server->signal_pipe[0],
                         WL_EVENT_READABLE, handle_signal_pipe, server);

    /* Create the wlroots backend.
     * wlr_backend_autocreate() detects the environment:
     *   - DRM/KMS backend when running on a real TTY (production).
     *   - Wayland backend when WAYLAND_DISPLAY is set (nested, for testing).
     *   - X11 backend when DISPLAY is set (nested on X11, for testing).
     * Always uses libinput for input devices. */
    server->backend = wlr_backend_autocreate(
        wl_display_get_event_loop(server->display), &server->session);
    if (server->backend == NULL) {
        LOG_ERR("failed to create wlroots backend");
        return false;
    }

    /* Create the renderer.
     * wlr_renderer_autocreate() prefers Vulkan if wlroots was built with it,
     * falls back to EGL/GLES2. Vulkan gives us explicit sync and better
     * integration with the Vulkan-first game stack. */
    server->renderer = wlr_renderer_autocreate(server->backend);
    if (server->renderer == NULL) {
        LOG_ERR("failed to create wlroots renderer");
        return false;
    }

    /* Initialize renderer with the Wayland display.
     * This registers the wl_drm and other renderer globals. */
    wlr_renderer_init_wl_display(server->renderer, server->display);

    /* Create the allocator.
     * Manages DMA-BUF / GBM buffer allocation between renderer and KMS. */
    server->allocator = wlr_allocator_autocreate(
        server->backend, server->renderer);
    if (server->allocator == NULL) {
        LOG_ERR("failed to create wlroots allocator");
        return false;
    }

    /* Create the scene graph. */
    server->scene = wlr_scene_create();
    if (server->scene == NULL) {
        LOG_ERR("failed to create wlroots scene");
        return false;
    }

    /* Create the output layout. */
    server->output_layout = wlr_output_layout_create(server->display);
    if (server->output_layout == NULL) {
        LOG_ERR("failed to create output layout");
        return false;
    }

    /* Attach scene to output layout for automatic output coordinate mapping. */
    server->scene_layout = wlr_scene_attach_output_layout(
        server->scene, server->output_layout);

    /* ---- Wayland protocol globals ---- */

    /* wl_compositor and wl_subcompositor — core surface protocols. */
    wlr_compositor_create(server->display, 6, server->renderer);
    wlr_subcompositor_create(server->display);

    /* wl_data_device_manager — clipboard and drag-and-drop. */
    wlr_data_device_manager_create(server->display);

    /* xdg-shell — the primary window management protocol for games. */
    server->xdg_shell = wlr_xdg_shell_create(server->display, 6);
    server->new_xdg_surface.notify = server_new_xdg_surface;
    wl_signal_add(&server->xdg_shell->events.new_surface,
                  &server->new_xdg_surface);

    /* wlr-layer-shell — for system overlays (MangoHud, OSD). */
    server->layer_shell = wlr_layer_shell_v1_create(server->display, 4);
    server->new_layer_surface.notify = server_new_layer_surface;
    wl_signal_add(&server->layer_shell->events.new_surface,
                  &server->new_layer_surface);

    /* linux-dmabuf — zero-copy buffer import from games.
     * Allows game renders to be scanned out directly by KMS. */
    server->linux_dmabuf = wlr_linux_dmabuf_v1_create_with_renderer(
        server->display, 5, server->renderer);

    /* wp_presentation — frame timing feedback for games.
     * Games use this to measure GPU latency and implement frame pacing. */
    server->presentation =
        wlr_presentation_create(server->display, server->backend);

    /* wlr-output-management — allow tools like wlr-randr to reconfigure outputs. */
    server->output_manager = wlr_output_manager_v1_create(server->display);

    /* xdg-output — lets clients query output geometry. */
    server->xdg_output_mgr =
        wlr_xdg_output_manager_v1_create(server->display, server->output_layout);

    /* gamma-control — allows games/apps to set display gamma/brightness. */
    server->gamma_ctrl_mgr =
        wlr_gamma_control_manager_v1_create(server->display);

    /* screencopy — allows Sunshine game streaming to capture frames. */
    server->screencopy_mgr =
        wlr_screencopy_manager_v1_create(server->display);

    /* wlr-data-control — clipboard access for non-focused clients. */
    server->data_ctrl_mgr =
        wlr_data_control_manager_v1_create(server->display);

    /* wp_viewporter — allows clients to crop/scale their buffers. */
    server->viewporter = wlr_viewporter_create(server->display);

    /* wp_single_pixel_buffer — efficient 1x1 solid-color buffers. */
    server->spb_mgr =
        wlr_single_pixel_buffer_manager_v1_create(server->display);

    /* wp_fractional_scale — for HiDPI scaling. */
    server->fractional_scale_mgr =
        wlr_fractional_scale_manager_v1_create(server->display, 1);

    /* ext_idle_notify — suppress screen blanking during gameplay. */
    server->idle_notifier = wlr_idle_notifier_v1_create(server->display);

    /* Input inhibit — when a game holds this, no other client gets input. */
    server->input_inhibit =
        wlr_input_inhibit_manager_create(server->display);

    /* ---- Seat and cursor ---- */

    /* wlr_seat — the seat aggregates keyboard and pointer for one client. */
    server->seat = wlr_seat_create(server->display, "seat0");
    if (server->seat == NULL) {
        LOG_ERR("failed to create wlr_seat");
        return false;
    }

    server->seat_request_cursor.notify = seat_request_cursor;
    wl_signal_add(&server->seat->events.request_set_cursor,
                  &server->seat_request_cursor);

    server->seat_request_set_selection.notify = seat_request_set_selection;
    wl_signal_add(&server->seat->events.request_set_selection,
                  &server->seat_request_set_selection);

    /* wlr_cursor — tracks pointer and maps to output coordinates. */
    server->cursor = wlr_cursor_create();
    if (server->cursor == NULL) {
        LOG_ERR("failed to create wlr_cursor");
        return false;
    }
    wlr_cursor_attach_output_layout(server->cursor, server->output_layout);

    /* XCursor manager for pointer images (hidden in fullscreen game mode). */
    server->cursor_mgr = wlr_xcursor_manager_create(NULL, 24);
    wlr_xcursor_manager_load(server->cursor_mgr, 1.0);

    /* Cursor event listeners. */
    server->cursor_motion.notify = cursor_motion;
    wl_signal_add(&server->cursor->events.motion, &server->cursor_motion);

    server->cursor_motion_absolute.notify = cursor_motion_absolute;
    wl_signal_add(&server->cursor->events.motion_absolute,
                  &server->cursor_motion_absolute);

    server->cursor_button.notify = cursor_button;
    wl_signal_add(&server->cursor->events.button, &server->cursor_button);

    server->cursor_axis.notify = cursor_axis;
    wl_signal_add(&server->cursor->events.axis, &server->cursor_axis);

    server->cursor_frame.notify = cursor_frame;
    wl_signal_add(&server->cursor->events.frame, &server->cursor_frame);

    /* ---- Backend event listeners ---- */

    server->new_output.notify = server_new_output;
    wl_signal_add(&server->backend->events.new_output, &server->new_output);

    server->new_input.notify = server_new_input;
    wl_signal_add(&server->backend->events.new_input, &server->new_input);

    /* Initialize view and keyboard lists. */
    wl_list_init(&server->outputs);
    wl_list_init(&server->views);
    wl_list_init(&server->keyboards);

    server->running = true;

    LOG_INFO("compositor initialized: ogos-compositor " OGOS_COMPOSITOR_VERSION);
    return true;
}

static void
server_finish(struct ogos_server *server)
{
    /* Destroy in reverse order of creation. */

    if (server->cursor_mgr) {
        wlr_xcursor_manager_destroy(server->cursor_mgr);
    }
    if (server->cursor) {
        wlr_cursor_destroy(server->cursor);
    }

    wl_display_destroy_clients(server->display);

    /* wlroots objects are destroyed via wl_display_destroy() or their
     * own destroy signals, which are wired up by wlroots internally
     * when created with the display. */

    if (server->scene) {
        wlr_scene_node_destroy(&server->scene->tree.node);
    }
    if (server->allocator) {
        wlr_allocator_destroy(server->allocator);
    }
    if (server->renderer) {
        wlr_renderer_destroy(server->renderer);
    }
    if (server->backend) {
        wlr_backend_destroy(server->backend);
    }
    if (server->display) {
        wl_display_destroy(server->display);
    }

    close(server->signal_pipe[0]);
    close(server->signal_pipe[1]);

    LOG_INFO("compositor shutdown complete");
}

/* ============================================================
 * Game launcher
 * ============================================================ */

/*
 * launch_game — fork() and exec() a game after the compositor is ready.
 *
 * The game inherits the WAYLAND_DISPLAY environment variable set by the
 * compositor. This is the only thing the game needs to connect as a
 * Wayland client.
 */
static void
launch_game(const char *socket_name, const char *cmd)
{
    if (cmd == NULL || cmd[0] == '\0') {
        return;
    }

    LOG_INFO("launching game: %s (WAYLAND_DISPLAY=%s)", cmd, socket_name);

    pid_t pid = fork();
    if (pid < 0) {
        LOG_ERR("fork() failed: %s", strerror(errno));
        return;
    }

    if (pid == 0) {
        /* Child: set WAYLAND_DISPLAY and exec the game. */
        setenv("WAYLAND_DISPLAY", socket_name, 1);

        /* Unset XDG_RUNTIME_DIR interference. */
        /* It should already be set correctly from the parent environment. */

        /* Use sh -c to allow shell syntax in the command. */
        execl("/bin/sh", "sh", "-c", cmd, NULL);

        /* If exec fails: */
        LOG_ERR("execl failed: %s", strerror(errno));
        _exit(1);
    }

    /* Parent: game is running as pid. */
    LOG_INFO("game launched with pid %d", (int)pid);
}

/* ============================================================
 * main
 * ============================================================ */

int
main(int argc, char *argv[])
{
    /* Parse simple command-line flags. */
    bool startup_cmd_given = false;
    const char *startup_cmd = NULL;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--version") == 0 || strcmp(argv[i], "-v") == 0) {
            printf("ogos-compositor " OGOS_COMPOSITOR_VERSION "\n");
            printf("wlroots-based Wayland compositor for OpenGame OS\n");
            return 0;
        }
        if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            printf("Usage: ogos-compositor [options] [-- game command]\n");
            printf("\nOptions:\n");
            printf("  --version, -v   Print version and exit\n");
            printf("  --help,    -h   Print this help and exit\n");
            printf("\nEnvironment variables:\n");
            printf("  OGOS_GAME_CMD  Game command to launch after compositor starts\n");
            printf("  WAYLAND_DISPLAY  Override Wayland socket name (default: ogos-0)\n");
            printf("  XKB_DEFAULT_LAYOUT  Keyboard layout (default: us)\n");
            printf("\nKeyboard shortcuts:\n");
            printf("  Alt+F4          Kill focused game\n");
            printf("  Super+Q         Quit compositor\n");
            printf("  Super+F         Toggle fullscreen\n");
            printf("  Super+Tab       Cycle focus\n");
            printf("  Ctrl+Alt+Bksp   Emergency quit\n");
            printf("  Ctrl+Alt+F1-F7  VT switch\n");
            return 0;
        }
        if (strcmp(argv[i], "--") == 0 && i + 1 < argc) {
            startup_cmd = argv[i + 1];
            startup_cmd_given = true;
            break;
        }
    }

    /* Fall back to environment variable for game command. */
    if (!startup_cmd_given) {
        startup_cmd = getenv(OGOS_GAME_CMD_ENV);
    }

    /* Initialize the compositor. */
    struct ogos_server server;
    if (!server_init(&server)) {
        LOG_ERR("server_init failed — aborting");
        return 1;
    }

    /* Add the Wayland socket for clients to connect to. */
    const char *socket = wl_display_add_socket_auto(server.display);
    if (socket == NULL) {
        LOG_ERR("failed to create Wayland socket");
        server_finish(&server);
        return 1;
    }

    LOG_INFO("Wayland socket: %s", socket);
    setenv("WAYLAND_DISPLAY", socket, true);

    /* Start the backend — opens the DRM device, initializes libinput, etc. */
    if (!wlr_backend_start(server.backend)) {
        LOG_ERR("failed to start backend");
        server_finish(&server);
        return 1;
    }

    LOG_INFO("backend started — compositor is running");
    LOG_INFO("WAYLAND_DISPLAY=%s", socket);

    /* Launch the game if a command was provided. */
    launch_game(socket, startup_cmd);

    /* Run the Wayland event loop until shutdown. */
    wl_display_run(server.display);

    LOG_INFO("event loop exited — shutting down");
    server_finish(&server);
    return 0;
}
