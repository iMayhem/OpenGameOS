# OpenGame OS — Input Stack

## Overview

This document explains the complete journey of a gamepad button press — from
the moment hardware sends an electrical signal to the moment the game code
reads it. Understanding this stack is essential for debugging controller issues,
adding new device support, or tuning input latency.

```
┌─────────────────────────────────────────────────────────────┐
│                     HARDWARE LAYER                          │
│   Controller → USB / Bluetooth → Host Controller / HCI     │
└────────────────────────────┬────────────────────────────────┘
                             │  USB interrupt / BT ACL packet
                             ▼
┌─────────────────────────────────────────────────────────────┐
│                     KERNEL LAYER                            │
│                                                             │
│  USB subsystem / Bluetooth HCI                              │
│       │                                                     │
│       ▼                                                     │
│  HID core (hid.ko)                                          │
│   ├── hid-generic   (catch-all)                             │
│   ├── hid-xpadneo   (Xbox via BT — advanced features)       │
│   ├── xpad          (Xbox wired / wireless receiver)        │
│   ├── hid-sony      (DualShock 3/4, DualSense)              │
│   ├── hid-nintendo  (Switch Pro, Joy-Con)                   │
│   └── hid-steam     (Steam Controller)                      │
│       │                                                     │
│       ├─► /dev/hidraw*   (raw HID reports — byte stream)    │
│       │                                                     │
│       ▼                                                     │
│  input subsystem (input.ko, evdev.ko, joydev.ko)           │
│   ├── /dev/input/event*  (evdev — structured events)        │
│   └── /dev/input/js*     (joydev — legacy joystick API)     │
│                                                             │
└────────────────────────────┬────────────────────────────────┘
                             │
                             ▼
┌─────────────────────────────────────────────────────────────┐
│                     UDEV LAYER                              │
│                                                             │
│  udevd watches kernel uevents.                              │
│  70-ogos-gamepad.rules fires on every new input device:     │
│   • Sets GROUP=input, MODE=0660                             │
│   • Tags with uaccess (logind seat access)                  │
│   • Sets ENV{OGOS_DEVICE_TYPE} for the input manager        │
│   • Disables USB autosuspend (no dropout!)                  │
│   • Calls /usr/lib/ogos/input-hotplug                       │
│                                                             │
└────────────────────────────┬────────────────────────────────┘
                             │
             ┌───────────────┴────────────────┐
             │                                │
             ▼                                ▼
┌────────────────────────┐      ┌─────────────────────────────┐
│   libinput LAYER       │      │  SDL2 / SDL3 DIRECT PATH    │
│                        │      │                             │
│  Reads /dev/input/     │      │  SDL2 (>= 2.26) can read    │
│  event* via evdev.     │      │  /dev/hidraw* directly for  │
│  Normalises axes,      │      │  force-feedback, gyro, LED, │
│  buttons, hat          │      │  and haptic trigger access. │
│  switches across all   │      │  Falls back to evdev for    │
│  controller types      │      │  basic button/axis input.   │
│  into a unified API.   │      │                             │
│                        │      │  SDL's GameController API   │
│  Used by: Wayland      │      │  maps raw axes/buttons to   │
│  compositors,          │      │  a standardised layout      │
│  wlroots, gamescope    │      │  (A/B/X/Y, LT/RT, etc.)    │
└──────────┬─────────────┘      └──────────────┬──────────────┘
           │                                   │
           ▼                                   │
┌─────────────────────────────────────────────────────────────┐
│                   WAYLAND COMPOSITOR LAYER                  │
│   (Gamescope / Sway / Cage)                                 │
│                                                             │
│  The compositor owns the seat (via libseat / logind).       │
│  It reads input events from libinput and distributes them   │
│  to focused Wayland surfaces via the Wayland protocol:      │
│                                                             │
│   wl_seat        — represents a logical input+output set    │
│   wl_pointer     — mouse / touchpad events                  │
│   wl_keyboard    — keyboard events                          │
│   wl_touch       — touchscreen events                       │
│                                                             │
│  Gamepad events are NOT part of the core Wayland protocol.  │
│  They are delivered via:                                    │
│   • zwp_relative_pointer_manager_v1  (for mouse-look)       │
│   • SDL2/SDL3 reading /dev/input directly (bypasses WL)     │
│   • Steam Input API (also reads /dev/input directly)        │
│   • Gamescope's --mangoapp passthrough for HUD              │
│                                                             │
└────────────────────────────┬────────────────────────────────┘
                             │  Wayland protocol events /
                             │  direct evdev read
                             ▼
┌─────────────────────────────────────────────────────────────┐
│                     GAME / APPLICATION LAYER                │
│                                                             │
│  The game reads gamepad input through one of:               │
│                                                             │
│  1. SDL2/SDL3 GameController API  (most common)             │
│     • SDL_GameControllerOpen(index)                         │
│     • SDL_GameControllerGetButton(gc, SDL_CONTROLLER_BUTTON_A)│
│     • Polls or uses SDL_PollEvent() loop                    │
│                                                             │
│  2. Steam Input API                                         │
│     • High-level: SteamController_GetAnalogActionData()     │
│     • Supports gyro, haptics, per-game action mapping       │
│     • Steam translates physical inputs to game "actions"    │
│                                                             │
│  3. evdev direct read (rare in games, common in tools)      │
│     • open("/dev/input/event4", O_RDONLY | O_NONBLOCK)      │
│     • read(fd, &ev, sizeof(struct input_event))             │
│     • Requires input group membership (set by our udev rule)│
│                                                             │
│  4. /dev/input/js* joystick API (legacy, avoid if possible) │
│     • open("/dev/input/js0", O_RDONLY)                      │
│     • struct js_event { time, value, type, number }         │
│     • Lower resolution, no force-feedback support           │
│                                                             │
└─────────────────────────────────────────────────────────────┘
```

---

## Layer Details

### 1. Hardware & Transport

**USB Wired Controllers**

USB HID (Human Interface Device) class devices send interrupt transfer
packets at a rate determined by their `bInterval` descriptor (typically 1 ms
= 1000 Hz for high-performance controllers, 8 ms = 125 Hz for budget ones).
The packet contains a binary report matching the HID report descriptor.

**Bluetooth Controllers**

Bluetooth gamepads use the HID over GATT (BLE) or Classic BT HID profile.
The host's Bluetooth controller (HCI) receives ACL packets and passes them
to the HID layer. Latency depends on the BT connection interval — the Linux
kernel requests 11.25 ms intervals by default; the `hid-xpadneo` driver
can request 7.5 ms for Xbox controllers.

**Radio Frequency (2.4 GHz)**

Xbox 360 wireless controllers and some others use proprietary RF protocols
over a USB receiver dongle. The `xpad` kernel module handles the receiver.

---

### 2. Kernel HID Subsystem

The HID core (`hid.ko`) parses HID report descriptors and passes reports
to driver-specific handlers. Each controller family has a dedicated driver
because controllers deviate from the HID spec in various ways:

| Driver | Handles | Why custom driver? |
|---|---|---|
| `xpad` | Xbox 360/One wired | Uses XInput protocol, not standard HID |
| `hid-xpadneo` | Xbox via Bluetooth | Incomplete Microsoft HID descriptor |
| `hid-sony` | DS3, DS4, DualSense | Sony-proprietary LED, rumble, IMU reports |
| `hid-nintendo` | Switch Pro, Joy-Con | Nintendo calibration data format |
| `hid-steam` | Steam Controller | Valve's HID protocol extensions |
| `hid-generic` | Everything else | Generic HID — works for simple devices |

Each driver registers with the **input subsystem** and creates an
`input_dev` struct describing the axes, buttons, and force-feedback
capabilities. The input subsystem then exposes this as:

- `/dev/input/event*` — evdev node (modern, recommended)
- `/dev/input/js*`    — joydev node (legacy compatibility)
- `/dev/hidraw*`      — raw HID node (for userspace drivers)

---

### 3. udev Rules (`70-ogos-gamepad.rules`)

udev runs as a daemon watching the kernel's uevent netlink socket. When a
new device appears:

1. The kernel emits a `add` uevent with device attributes (VID, PID, etc.).
2. udevd matches the event against rules in `/etc/udev/rules.d/`.
3. Matching rules execute assignments and programs.

**Our rule file does the following:**

```
OpenGame OS/services/input/gamepad.conf#L1-50
```

Key assignments:
- `GROUP="input"` — all members of the `input` group can open the device
- `MODE="0660"` — owner (root) and group can read/write; world cannot
- `TAG+="uaccess"` — logind will grant the logged-in seat user temporary
  access via an ACL, even if they are not in the `input` group
- `ATTR{power/autosuspend_delay_ms}="-1"` — prevents USB power-saving from
  sleeping the controller mid-game

**To add a new controller:**

```
# Find the VID:PID
lsusb | grep "My Controller"

# Test which rule would match (dry run):
udevadm test /sys/class/input/event5

# Add to gamepad.conf:
SUBSYSTEM=="input", ATTRS{idVendor}=="XXXX", ATTRS{idProduct}=="YYYY", \
    GROUP="input", MODE="0660", TAG+="uaccess", \
    ENV{ID_INPUT_JOYSTICK}="1", ENV{OGOS_DEVICE_TYPE}="my_controller"

# Reload without reboot:
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=input
```

---

### 4. evdev Interface

`evdev` (event device) is the Linux kernel's generic input event API. Each
event is a `struct input_event`:

```
/dev/null/input_event.c#L1-10
struct input_event {
    struct timeval time;   /* kernel timestamp */
    __u16          type;   /* EV_KEY, EV_ABS, EV_REL, EV_SYN, ... */
    __u16          code;   /* BTN_SOUTH, ABS_X, REL_X, SYN_REPORT, ... */
    __s32          value;  /* 1=press/0=release for keys; axis value for ABS */
};
```

**Event types used by gamepads:**

| Type | Constant | Meaning |
|---|---|---|
| 0x00 | `EV_SYN` | Synchronisation — end of one polling frame |
| 0x01 | `EV_KEY` | Button press/release |
| 0x03 | `EV_ABS` | Absolute axis position (stick, trigger) |
| 0x15 | `EV_FF`  | Force-feedback (rumble) |

**Reading evdev in a game (simplified C):**

```
/dev/null/evdev_example.c#L1-20
int fd = open("/dev/input/event4", O_RDONLY | O_NONBLOCK);
struct input_event ev;
while (read(fd, &ev, sizeof(ev)) == sizeof(ev)) {
    if (ev.type == EV_KEY && ev.code == BTN_SOUTH)
        handle_button_a(ev.value);  /* 1=down, 0=up */
    if (ev.type == EV_ABS && ev.code == ABS_X)
        handle_left_stick_x(ev.value);  /* -32768 to +32767 */
}
```

---

### 5. libinput

[libinput](https://wayland.freedesktop.org/libinput/doc/latest/) is a
library that provides a unified input event abstraction used by Wayland
compositors (wlroots, KWin, Mutter) and some display servers.

For **gamepads**, libinput does minimal processing:
- It applies kernel-reported axis calibration (min/max from the `EVIOCGABS` ioctl)
- It normalises axes to floating-point in the range [-1.0, +1.0]
- It forwards button events with a consistent logical mapping

libinput is **not** the primary path for gamepad input in OpenGame OS.
Gamescope and SDL2 both read `/dev/input/event*` directly via evdev,
bypassing libinput, to achieve lower latency and access extended features
(gyroscope, force-feedback) that libinput does not expose.

libinput **is** used for:
- Mouse (pointer motion, buttons, scroll)
- Keyboard (key events, repeat rate, LED control)
- Touchpad (gesture recognition)

---

### 6. Wayland Protocol and Gamepad Forwarding

The core Wayland protocol (`wayland.xml`) defines:
- `wl_pointer` — mouse events
- `wl_keyboard` — keyboard events
- `wl_touch` — touch events

**Gamepads have no standard Wayland protocol interface.**

This is by design: gamepads are considered application-specific input
devices. The application opens `/dev/input/event*` directly. This is why
the `input` group permissions and `uaccess` tag are critical.

Gamescope handles this by:
1. Owning the DRM/KMS seat via libseat.
2. Passing gamepad events through to the nested Wayland session via its
   internal event loop.
3. Intercepting the Steam/OSK button combo (both triggers + both bumpers)
   to show the system overlay without the game seeing it.

---

### 7. SDL2 / SDL3 GameController API

SDL (Simple DirectMedia Layer) is the most common gamepad abstraction used
by game engines. It maps raw evdev axes and buttons to a standardised
layout based on a built-in and user-extensible controller database
(`gamecontrollerdb.txt`).

SDL reads input from `/dev/input/event*` and `/dev/input/js*`. It also
reads `/dev/hidraw*` for enhanced features:

| Feature | Path | API |
|---|---|---|
| Buttons / Axes | `/dev/input/event*` | `SDL_PollEvent` → `SDL_CONTROLLERAXISMOTION` |
| Force Feedback | `/dev/input/event*` | `SDL_GameControllerRumble()` |
| LED Color | `/dev/hidraw*` | `SDL_GameControllerSetLED()` |
| Gyroscope | `/dev/hidraw*` | `SDL_GameControllerGetSensorData()` |
| Haptic Triggers | `/dev/hidraw*` | `SDL_GameControllerSetTriggerEffect()` |
| Touchpad | `/dev/hidraw*` | `SDL_GameControllerGetTouchpadFinger()` |

For SDL to access `/dev/hidraw*`, the user must be in the `input` group OR
have `uaccess` set (which our udev rules handle).

---

## Latency Budget

For a 60 Hz game with a target frame time of 16.67 ms:

| Stage | Typical Latency | Notes |
|---|---|---|
| USB polling interval | 1 ms | At 1000 Hz (high-speed USB) |
| Kernel HID → evdev | < 0.1 ms | Interrupt handler, tasklet |
| udev (permissions) | 0 ms (at hotplug only) | No per-event overhead |
| SDL read + processing | < 0.1 ms | Non-blocking read() |
| Game frame processing | 0–16.67 ms | Depends on frame rate |
| GPU render + display | 0–16.67 ms | Depends on VSync/VRR |
| **Total (best case)** | **~2 ms** | With VRR, no VSync wait |
| **Total (VSync 60Hz)** | **~18 ms** | Half the frame budget |

Bluetooth adds ~7–15 ms depending on connection interval and codec.

---

## Troubleshooting

### Controller not detected

```
# Check if kernel sees the device:
lsusb && ls /dev/input/

# Check what events the controller generates:
sudo evtest /dev/input/event4

# Check if udev matched any rule:
udevadm info --query=all /dev/input/event4 | grep -E "GROUP|MODE|TAG|OGOS"

# Watch for udev events in real time:
udevadm monitor --subsystem-match=input
```

### Permission denied opening /dev/input/event*

```
# Check group membership:
groups   # should include 'input'

# If not, add yourself:
sudo usermod -aG input $USER
# Log out and back in, or: newgrp input

# Check the device permissions:
ls -la /dev/input/event4
# Should show: crw-rw---- 1 root input ...
```

### Gamepad works but rumble/LED/gyro doesn't

These features require HIDRAW access. Check:

```
ls -la /dev/hidraw*
# Should show: crw-rw---- 1 root input ...

# Which hidraw belongs to my controller?
udevadm info /dev/hidraw0 | grep "ATTRS{idVendor}"
```

### Bluetooth gamepad disconnects mid-game

Check USB autosuspend of the Bluetooth adapter:
```
cat /sys/bus/usb/devices/*/power/autosuspend_delay_ms
# Should not be 2000 (the default) for the BT adapter

# Disable autosuspend for BT adapter:
echo -1 | sudo tee /sys/bus/usb/devices/1-1/power/autosuspend_delay_ms
# (replace 1-1 with your BT adapter's USB path — check lsusb -t)
```

---

## Files in This Directory

| File | Purpose |
|---|---|
| `gamepad.conf` | udev rules (deploy to `/etc/udev/rules.d/70-ogos-gamepad.rules`) |
| `README.md` | This document |

## Related OpenGame OS Components

| Component | Location | Role |
|---|---|---|
| Init script | `init/ogos-init.sh` | Loads HID modules, sets early permissions |
| Audio config | `services/audio/` | PipeWire for controller headset audio |
| Display session | `services/display/wayland-session.sh` | Compositor that owns the seat |
| Core target | `services/systemd/ogos-core.target` | Ensures input stack is up before session |
