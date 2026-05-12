# OpenGame OS Compositor

`ogos-compositor` is the display server and gaming shell for OpenGame OS. It is a
**Wayland compositor** built on [wlroots](https://gitlab.freedesktop.org/wlroots/wlroots),
the reference implementation library for building Wayland compositors.

---

## Architecture Overview

```
                    ┌─────────────────────────────────┐
                    │        ogos-compositor           │
                    │  (Wayland compositor / gaming    │
                    │   shell, built on wlroots)       │
                    └────────────┬────────────────────┘
                                 │ Wayland protocol (UNIX socket)
                    ┌────────────┴────────────────────┐
                    │         Game process             │
                    │  (native Vulkan / DXVK / Steam) │
                    └────────────┬────────────────────┘
                                 │ linux-dmabuf (zero-copy)
         ┌───────────────────────┴──────────────────────┐
         │                  wlroots                      │
         │  ┌──────────────┐   ┌────────────────────┐   │
         │  │ DRM/KMS back │   │  libinput backend  │   │
         │  │ (GPU output) │   │  (keyboard/mouse/  │   │
         │  └──────┬───────┘   │   gamepad)         │   │
         │         │           └────────────────────┘   │
         └─────────┼────────────────────────────────────┘
                   │ DRM atomic commit
         ┌─────────┴───────────┐
         │  GPU / Display HW   │
         │  (scanout, VRR)     │
         └─────────────────────┘
```

---

## Why wlroots?

### The Problem with Building a Compositor from Scratch

A Wayland compositor must implement dozens of protocol extensions just to be usable
by modern applications:
- `wl_compositor`, `wl_surface`, `wl_subsurface` — core surface management
- `xdg-shell` — window management (toplevels, popups, fullscreen)
- `wl-seat` — keyboard, pointer, touch input aggregation
- `linux-dmabuf` — zero-copy GPU buffer sharing
- `wp-presentation` — frame timing feedback
- `wlr-layer-shell` — system overlay surfaces
- `wlr-output-management` — display configuration
- `wlr-screencopy` — frame capture (for streaming)
- `wp-viewporter`, `wp-fractional-scale`, and many more...

Each of these requires implementing the DRM/KMS kernel interface, libinput event
routing, buffer lifecycle management, and synchronization correctly. Getting this
wrong means tearing, crashes, or security vulnerabilities.

### What wlroots Provides

**wlroots** is a modular compositor toolkit that implements all of the above as
composable C library modules. It is the foundation of:
- **Sway** — the most widely deployed i3-compatible Wayland compositor
- **gamescope** — Valve's gaming compositor (Steam Deck)
- **Hyprland** — modern tiling compositor
- **river**, **wayfire**, **labwc**, and many others

wlroots provides:
- `wlr_backend` — hardware abstraction (DRM/KMS, libinput, Wayland nested, X11 nested)
- `wlr_renderer` — Vulkan or GLES2 rendering backend
- `wlr_allocator` — GBM/DMA-BUF buffer allocation
- `wlr_scene` — scene graph with automatic damage tracking and direct scanout
- All the Wayland protocol implementations listed above

By building on wlroots, `ogos-compositor` gets a production-grade foundation with
~200,000 lines of battle-tested code, allowing the compositor itself to be minimal
— under 1,000 lines of C for a fully functional gaming compositor.

---

## Why Wayland?

### The X11 Problem

X11 (the X Window System) was designed in 1984. Its fundamental architecture has
several properties that are actively harmful to gaming:

1. **No buffer isolation.** Any X11 client can read pixels from any window on the
   same display. This is a security disaster for gaming (cheating, streaming privacy).
   Wayland clients can only see their own buffers.

2. **Synchronous protocol.** X11's request-reply model stalls the client waiting for
   the server to acknowledge window operations. Wayland is fully asynchronous.

3. **The compositor is an afterthought.** In X11, the window manager (e.g., KWin,
   Mutter) is a separate process that redirects window buffers through the X server.
   This adds multiple buffer copies per frame. In Wayland, the compositor IS the
   display server — there is no intermediary.

4. **Tearing by default.** X11 has no native way for a client to know when the
   display's scanout starts. Games had to use `GLX_EXT_swap_control` hacks. Wayland's
   `wp_presentation` protocol gives precise vsync timestamps.

5. **No VRR.** Variable Refresh Rate (FreeSync / G-Sync) is not supported by the
   X11 protocol. It's bolted on via DRM kernel bypass.

### The Wayland Advantage for Gaming

| Feature | X11 | Wayland |
|---|---|---|
| Buffer isolation (security) | No | Yes |
| Zero-copy GPU buffer path | No | Yes (linux-dmabuf) |
| Direct KMS scanout | Compositor workaround | Native |
| VRR / FreeSync | DRM bypass only | Native (wlr_output) |
| Frame timing feedback | No | Yes (wp_presentation) |
| Explicit synchronization | No | Yes (linux-explicit-sync) |
| HDR support | No | Evolving (frog-color-management) |
| Relative pointer (FPS mouse) | XInput workaround | Native (wp_relative_pointer) |
| Pointer lock (FPS cursor) | XFIXES workaround | Native (wp_pointer_constraints) |
| Input isolation | No | Yes (wlr_input_inhibit) |

---

## Fullscreen-First Design

`ogos-compositor` is designed as a **kiosk compositor** — it has exactly one job:
run one game fullscreen with the lowest possible latency.

### What "Fullscreen" Means in Wayland

In Wayland, a client sets the `xdg_toplevel.set_fullscreen` state, which tells the
compositor the surface wants to occupy an entire output. The compositor then:

1. **Sends a `configure` event** with the output's width and height, and the
   `fullscreen` state set.
2. **Waits for the client to `ack_configure`** and commit a buffer at that size.
3. **Attempts direct scanout.**

### Direct Scanout — The Zero-Copy Path

The most important gaming optimization is **KMS direct scanout** (also called
"direct flip" or "unredirection"). When:
- The game's surface buffer covers the entire output
- The buffer format matches the output's scanout format (e.g., `DRM_FORMAT_XRGB8888`)
- No overlapping surfaces (overlays, cursor) require compositing

...then wlroots bypasses the compositor renderer entirely and submits the game's
DMA-BUF directly to the DRM/KMS primary plane via `drmModeAtomicCommit`. The frame
path becomes:

```
Game renders frame (GPU)
  → commits wl_surface with DMA-BUF
    → compositor calls wlr_scene_output_commit()
      → wlroots detects direct scanout eligibility
        → drmModeAtomicCommit (buffer → display primary plane)
          → display hardware scans out frame
```

**The GPU renders once, the frame is displayed. No copies, no compositing pass.**
This is the same path used by exclusive-fullscreen D3D11 games on Windows.

### Why This Matters for Latency

Each unnecessary buffer copy or compositing pass adds frame latency. On a 60 Hz
display, each frame takes 16.67ms to display. Sources of added latency:

| Source | Latency Added |
|---|---|
| Compositor compositing pass | 4–8ms |
| OpenGL→X11 copy (XComposite) | 8–16ms |
| Direct scanout | 0ms |
| VRR (FreeSync, G-Sync) | Eliminates vsync wait |

Direct scanout + VRR is the theoretical minimum latency path on Linux.

`ogos-compositor` implements direct scanout automatically via the wlroots scene
graph: `wlr_scene_output_commit()` checks scanout eligibility on every frame.

---

## VRR / FreeSync / G-Sync

On output setup, the compositor checks `wlr_output->adaptive_sync_supported`
and enables it via `wlr_output_state_set_adaptive_sync_enabled()`. This enables
**Variable Refresh Rate** at the DRM level.

With VRR enabled:
- The display refreshes exactly when the GPU submits a new frame (no vsync wait)
- Frame time variation (jitter) doesn't cause tearing or stuttering
- Games running at 80–140 FPS on a 144 Hz monitor display at their true rate

VRR requires:
- A FreeSync or G-Sync compatible monitor
- `vrr_capable=1` on the DRM connector (check: `cat /sys/class/drm/card0-HDMI-A-1/vrr_capable`)
- AMD: built-in to the RADV/amdgpu driver
- NVIDIA: requires `__GL_VRR_ALLOWED=1` and modesetting driver (not Xwayland)
- Intel: supported on Arc GPUs and Tiger Lake+ with the iris driver

---

## Keyboard Shortcuts

All shortcuts are intercepted by the compositor before being forwarded to the game.
They work even when the game has locked input focus.

| Shortcut | Action |
|---|---|
| `Alt+F4` | Send `xdg_toplevel.close` to the focused game; SIGTERM after 2s timeout |
| `Super+Q` | Quit the compositor (returns to login shell or OS) |
| `Super+F` | Toggle fullscreen on the focused surface |
| `Super+Tab` | Cycle focus between surfaces (dev mode) |
| `Ctrl+Alt+Backspace` | Emergency compositor quit (kills all clients) |
| `Ctrl+Alt+F1`–`F7` | Switch virtual terminal (VT) |

### Implementation

Shortcuts are handled in `handle_keybinding()` in `ogos-compositor.c`. The key
event path is:

```
libinput key event
  → keyboard_key() listener
    → xkb_state_key_get_syms() (translate evdev keycode to XKB keysym)
      → wlr_keyboard_get_modifiers() (get current modifier mask)
        → handle_keybinding() (check against shortcut table)
          → if consumed: handle locally (kill game, quit, VT switch)
          → if not consumed: wlr_seat_keyboard_notify_key() → game
```

The compositor uses `WLR_MODIFIER_ALT`, `WLR_MODIFIER_LOGO` (Super), and
`WLR_MODIFIER_CTRL` bitmasks to match modifier combinations.

---

## Streaming Support (Sunshine)

`ogos-compositor` supports game streaming via the `wlr_screencopy_v1` protocol.
Sunshine (the game streaming server) uses screencopy to capture frames from the
Wayland compositor.

The streaming pipeline:

```
Game renders frame (GPU)
  → wl_surface commit (DMA-BUF)
    → wlroots scene output commit
      → Sunshine screencopy frame callback
        → GPU readback (or zero-copy DMA-BUF export)
          → H.264/HEVC/AV1 encode (NVENC / AMF / VA-API)
            → Network → Moonlight client
```

For lowest streaming latency, Sunshine can use DMA-BUF export instead of CPU
readback. See `../streaming/README.md` and `../streaming/sunshine-config.conf`.

---

## Building

### Dependencies

**Arch Linux / Manjaro:**
```
sudo pacman -S wlroots wayland wayland-protocols xkbcommon pixman libdrm libinput meson ninja
```

**Debian / Ubuntu (24.04+):**
```
sudo apt install libwlroots-dev libwayland-dev wayland-protocols \
                 libxkbcommon-dev libpixman-1-dev libdrm-dev libinput-dev \
                 meson ninja-build pkg-config
```

**Fedora 38+:**
```
sudo dnf install wlroots-devel wayland-devel wayland-protocols-devel \
                 libxkbcommon-devel pixman-devel libdrm-devel libinput-devel \
                 meson ninja-build
```

### Build

```
cd graphics/compositor
meson setup build --buildtype=release -Db_lto=true
ninja -C build
sudo ninja -C build install
```

### Run (nested, for testing)

```
# Set a game to launch:
export OGOS_GAME_CMD="weston-terminal"

# Run nested in an existing Wayland session:
./build/ogos-compositor

# Or run directly on a VT (requires seat access via logind):
sudo ./build/ogos-compositor
```

### Run with a specific game

```
# Direct invocation:
./build/ogos-compositor -- steam steam://launch/440

# Via environment variable:
OGOS_GAME_CMD="steam steam://launch/440" ./build/ogos-compositor
```

---

## File Structure

```
compositor/
├── ogos-compositor.c          Main compositor source (~1000 lines C)
├── meson.build                Meson build definition
├── README.md                  This file
├── ogos-compositor.service.in systemd user service template
├── ogos-compositor.desktop    Wayland session desktop entry
└── ogos-compositor.1.scd      Man page (scdoc format)
```

---

## Protocol Extensions Exposed by the Compositor

| Protocol | Version | Purpose |
|---|---|---|
| `wl_compositor` | 6 | Core surface creation |
| `wl_subcompositor` | 1 | Subsurface management |
| `wl_data_device_manager` | 3 | Clipboard, DnD |
| `xdg_wm_base` | 6 | XDG shell (game windows) |
| `zwlr_layer_shell_v1` | 4 | System overlays (MangoHud) |
| `zwp_linux_dmabuf_v1` | 5 | Zero-copy GPU buffers |
| `wp_presentation` | 1 | Frame timing feedback |
| `zwlr_output_manager_v1` | 4 | Output configuration |
| `zxdg_output_manager_v1` | 3 | Client output query |
| `zwlr_gamma_control_manager_v1` | 1 | Display gamma/brightness |
| `zwlr_screencopy_manager_v1` | 3 | Frame capture (streaming) |
| `zwlr_data_control_manager_v1` | 2 | Clipboard (background) |
| `wp_viewporter` | 1 | Buffer crop/scale |
| `wp_single_pixel_buffer_manager_v1` | 1 | Solid color surfaces |
| `wp_fractional_scale_manager_v1` | 1 | HiDPI fractional scaling |
| `ext_idle_notifier_v1` | 1 | Idle notification |
| `zwlr_input_inhibit_manager_v1` | 1 | Exclusive input for games |

---

## Further Reading

- [wlroots documentation](https://gitlab.freedesktop.org/wlroots/wlroots/-/tree/master/docs)
- [Wayland protocol specification](https://wayland.freedesktop.org/docs/html/)
- [The Wayland Book](https://wayland-book.com/) — Drew DeVault's guide to building compositors
- [wlroots scene graph API](https://gitlab.freedesktop.org/wlroots/wlroots/-/blob/master/include/wlr/scene.h)
- [DRM/KMS documentation](https://drmdb.emersion.fr/) — DRM format and connector database
- [linux-dmabuf protocol](https://wayland.freedesktop.org/docs/html/apa.html#protocol-spec-zwp_linux_dmabuf_v1)
- [gamescope source](https://github.com/ValveSoftware/gamescope) — Valve's production gaming compositor
