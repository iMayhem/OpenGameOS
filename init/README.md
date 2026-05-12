# OpenGame OS — Init & Services Philosophy

## The Core Principle

> **Boot fast. Run lean. Play immediately.**

OpenGame OS is not a general-purpose desktop Linux distribution that has been
"gamed up" with a launcher installed on top. It is a purpose-built gaming
platform whose entire init and service layer is designed around one question:

**"Does this help a game run faster, smoother, or more reliably?"**

If the answer is no, the service does not run.

---

## Boot Architecture Overview

```
Power On
   │
   ▼
UEFI / BIOS firmware
   │  Boots from NVMe / SSD
   ▼
GRUB2 / systemd-boot
   │  Loads compressed kernel + initramfs
   │  Kernel params: quiet splash mitigations=off nowatchdog
   ▼
Linux Kernel (6.x)
   │  Decompresses initramfs into tmpfs
   │  Mounts virtual filesystems (proc, sys, dev)
   │  Runs /init from initramfs
   ▼
ogos-init.sh  ← THIS SCRIPT (init/ogos-init.sh)
   │  Stage 0:  Early device nodes (/dev/null, /dev/kmsg)
   │  Stage 1:  Virtual filesystems (proc, sys, run, tmp, shm, devpts)
   │  Stage 2:  cgroup v2 hierarchy + game.slice
   │  Stage 3:  Kernel parameter tuning (sysctl)
   │  Stage 4:  Module loading (GPU, HID, ALSA)
   │  Stage 5:  Hostname
   │  Stage 6:  udevd + coldplug
   │  Stage 7:  GPU device permissions
   │  Stage 8:  Input device permissions
   │  Stage 9:  Runtime directories + shader cache tmpfs
   │  Stage 10: CPU governor (performance) + IRQ affinity
   │  Stage 11: D-Bus early stub
   │  Stage 12: exec() → systemd (becomes PID 1)
   ▼
systemd (PID 1) takes over
   │
   ├─ sysinit.target
   │   ├── systemd-journald.service
   │   ├── systemd-udevd.service   (already running from init, adopted)
   │   ├── systemd-random-seed.service
   │   └── systemd-tmpfiles-setup.service
   │
   ├─ basic.target
   │   ├── dbus.socket → dbus.service
   │   └── network.target
   │
   ├─ ogos-core.target  ← THE GAMING SYNCHRONISATION POINT
   │   ├── ogos-audio.service      (PipeWire + WirePlumber)
   │   ├── NetworkManager.service
   │   ├── bluetooth.service
   │   └── systemd-resolved.service
   │
   └─ ogos-game-session.service   ← THE GAME SESSION
       │  Runs as user 'gamer' (UID 1000)
       │  Launches wayland-session.sh
       ▼
   Gamescope compositor (VT1, DRM/KMS)
       ▼
   Game launcher shell (Steam / ogos-shell)
       ▼
   GAME RUNNING  🎮
```

---

## What Runs (and Why)

### Always-On Services

These services run from boot to shutdown with no exceptions.

| Service | Binary | Why It Runs |
|---|---|---|
| `systemd` | `/usr/lib/systemd/systemd` | PID 1; service supervision, socket activation |
| `systemd-journald` | built-in | Binary log; `journalctl -f` for live debugging |
| `systemd-udevd` | built-in | Device hotplug (controllers, USB headsets, storage) |
| `systemd-logind` | built-in | Seat management; grants GPU/input access to gamer user |
| `dbus-daemon` | `/usr/bin/dbus-daemon` | IPC bus; required by PipeWire, NetworkManager, BT |
| `ogos-audio.service` | `pipewire` + `wireplumber` | Audio; must be up before game session |
| `NetworkManager` | `/usr/sbin/NetworkManager` | WiFi/Ethernet; online gaming, downloads |
| `ogos-game-session` | `wayland-session.sh` | The game session itself |

### Conditionally Running

| Service | Condition |
|---|---|
| `bluetooth.service` | Started always; active only if BT hardware present |
| `systemd-timesyncd` | Syncs clock; needed for matchmaking, DRM |
| `systemd-resolved` | DNS caching; improves first-connection latency |
| `rtkit-daemon` | Grants RT scheduling to PipeWire audio threads |

---

## What Does NOT Run (and Why)

This is the more important list. OpenGame OS deliberately excludes these
services that almost every other Linux distribution runs by default.

### Desktop Environment / Display Manager

| Not Running | Why Not |
|---|---|
| GDM / SDDM / LightDM | Login managers are for multi-user desktops. We autologin directly to the game session. Saves ~0.3–0.8 s. |
| GNOME / KDE / XFCE | Full desktop environments have hundreds of background services. We use Gamescope as our "desktop." |
| Xorg / X11 | Legacy display server. Games use Wayland natively or via XWayland (managed by Gamescope). |
| XDG portals (desktop) | Provided in minimal form by the game launcher; not the full GNOME portal suite. |

### Printing and Scanning

| Not Running | Why Not |
|---|---|
| `cups.service` | Printers are irrelevant to gaming. |
| `avahi-daemon` | mDNS discovery is not needed (LAN multiplayer uses its own discovery). |
| `sane` | No scanners on a game console. |

### Server and Enterprise Services

| Not Running | Why Not |
|---|---|
| `sshd.service` | Disabled by default. Enable manually for dev/debug: `systemctl enable sshd` |
| `httpd` / `nginx` | Web servers have no place on a gaming OS. |
| `postfix` / `exim` | No mail. |
| `nfs-server` | Not a NAS. |
| `ldap` / `sssd` | No enterprise directory integration. |
| `cups` | See above. |
| `snapd` | Package manager daemon. We use Flatpak for sandboxed games + pacman/apt for system packages. |
| `packagekit` | No background update daemon during gaming. Updates happen at shutdown or explicitly. |
| `fwupd` | Firmware updates run at shutdown only, not during gaming. |

### Power Management (Intentionally Reduced)

| Not Running | Replaced With |
|---|---|
| `power-profiles-daemon` | Replaced by CPU governor set to `performance` in `ogos-init.sh`. |
| `tlp.service` | TLP's power saving is the *enemy* of low latency. All its features are disabled in our sysctl config. |
| `thermald` | Intel thermal management daemon. Replaced by kernel DPTF if needed. |

### Virtualisation

| Not Running | Why Not |
|---|---|
| `libvirtd` | No VMs on a gaming OS. |
| `docker` / `containerd` | No containers needed. Games are sandboxed by Flatpak/Proton. |
| `podman` | See above. |

### Multimedia (Redundant with PipeWire)

| Not Running | Why Not |
|---|---|
| `pulseaudio` | Replaced entirely by PipeWire + pipewire-pulse. |
| `jack2` | Replaced by PipeWire + pipewire-jack. |
| GStreamer registry | PipeWire handles media routing. GStreamer plugins load on demand. |

---

## Boot Time Target

**< 3 seconds from power-on to first game frame.**

This is achievable on NVMe-equipped hardware with the following optimisations:

| Phase | Budget | Technique |
|---|---|---|
| Firmware (UEFI) | ~0.5 s | Fast Boot enabled, no POST delay, direct boot entry |
| Bootloader | ~0.1 s | systemd-boot (faster than GRUB2) |
| Kernel decompress + init | ~0.3 s | zstd-compressed kernel + initramfs |
| `ogos-init.sh` (stages 0–12) | ~0.4 s | Sequential, no service wait loops |
| systemd unit startup | ~0.8 s | Parallel activation, pre-built unit cache |
| PipeWire startup | ~0.2 s | Starts before game session |
| Compositor launch | ~0.3 s | Gamescope KMS direct scan-out |
| Game launcher UI | ~0.4 s | Pre-compiled, instant display |
| **Total** | **~3.0 s** | |

### Measuring Boot Time

```
# Full boot timeline (most detailed):
systemd-analyze blame

# Critical path visualisation:
systemd-analyze critical-chain ogos-game-session.service

# SVG boot chart:
systemd-analyze plot > /tmp/ogos-boot.svg && xdg-open /tmp/ogos-boot.svg

# Kernel time before systemd:
dmesg | grep "Freeing unused kernel"
# Look for: "Freeing unused kernel image memory: Xk freed" — time before PID1
```

### Kernel Parameters That Save Boot Time

Applied in `ogos-init.sh` and GRUB/bootloader config:

```
quiet                   # suppress kernel log to console (saves ~80 ms of console I/O)
splash                  # show boot splash instead of scrolling text
mitigations=off         # disable Spectre/Meltdown mitigations (10-30% CPU gain)
                        # WARNING: only safe on single-user gaming hardware
nowatchdog              # disable hardware watchdog (saves ~30 ms)
nmi_watchdog=0          # disable NMI watchdog
rd.systemd.show_status=false  # no status lines during boot
rd.udev.log_priority=3        # reduce udev verbosity
```

---

## cgroup v2 Resource Management

OpenGame OS uses cgroup v2 with three top-level slices:

```
/sys/fs/cgroup/
├── system.slice/          # system services (audio, network, udev)
│   ├── ogos-audio.service   CPUWeight=150  MemoryMin=64M
│   └── NetworkManager.service
│
├── game.slice/            # GAMING — highest priority
│   └── ogos-game-session.service
│       CPUWeight=200       # 2x the default
│       IOWeight=200        # priority I/O for asset streaming
│       MemoryMin=256M      # never reclaim this
│       MemoryLow=1G        # prefer reclaiming system.slice first
│       LimitRTPRIO=99      # game threads can go full SCHED_FIFO
│
└── user.slice/            # background user processes (rarely used)
```

This hierarchy means:
- Under CPU contention, game processes get 200 shares vs. system's 150.
- Under memory pressure, the kernel reclaims from `system.slice` before
  touching `game.slice`.
- Under I/O saturation, game reads are prioritised over system writes.

---

## Security Model

OpenGame OS takes a "gaming console" security model, not a "workstation" model:

### What We Protect

- **Root access**: The gamer user (UID 1000) is unprivileged. `sudo` is
  available but not in the normal gaming path.
- **Kernel tunables**: `ProtectKernelTunables=yes` on most services.
- **Sensitive kernel logs**: `kptr_restrict=1` prevents kernel pointer leaks.
- **Network**: Firewall via nftables with a gaming-optimised ruleset (allow
  outbound all, allow inbound established/related + LAN discovery).
- **Flatpak sandbox**: Games installed via Flatpak run in a Bubblewrap
  namespace with restricted filesystem access.

### What We Do Not Restrict

- **Real-time scheduling**: Games and audio need `SCHED_FIFO`. Restricted
  by ulimits (`LimitRTPRIO`), not prohibited.
- **Direct GPU access**: `/dev/dri/renderD*` is readable by the `video` group.
  This is correct and expected for Vulkan.
- **Direct input access**: `/dev/input/event*` is readable by the `input`
  group. Games need direct evdev access for gamepads.
- **`mitigations=off`**: We disable CPU side-channel mitigations on the
  kernel command line. This gives 10–30% better performance in CPU-intensive
  games. The risk is acceptable for a single-user gaming OS where the gamer
  controls all running code.

---

## Extending the Service Set

### Adding a New System Service

1. Write a `.service` file in `services/systemd/`.
2. Add `WantedBy=ogos-core.target` in the `[Install]` section.
3. Deploy and enable:

   ```
   sudo cp myservice.service /etc/systemd/system/
   sudo systemctl daemon-reload
   sudo systemctl enable --now myservice.service
   ```

4. Check it's in the right cgroup slice and does not eat CPU at idle:

   ```
   systemctl status myservice
   systemd-cgtop
   ```

### Disabling a Service You Don't Need

```
sudo systemctl disable --now bluetooth.service   # if you never use BT
sudo systemctl mask NetworkManager.service       # if wired-only, permanent
```

### Per-Machine Overrides

Machine-specific settings go in:

| File | Purpose |
|---|---|
| `/etc/ogos/sysctl.conf` | Extra sysctl overrides (loaded last by `ogos-init.sh`) |
| `/etc/ogos/session.env` | Environment variables for the game session |
| `/etc/ogos/audio.env` | Environment variables for PipeWire |
| `/etc/udev/rules.d/71-ogos-local.rules` | Local device rules (higher priority than `70-`) |

### Drop-In Overrides for Systemd Units

Never edit the service files directly. Use drop-ins so updates don't
overwrite your changes:

```
sudo systemctl edit ogos-game-session.service
# Creates /etc/systemd/system/ogos-game-session.service.d/override.conf
# Example: change the compositor to sway
# [Service]
# Environment="OGOS_COMPOSITOR=sway"
```

---

## Files in This Directory

| File | Deploy To | Purpose |
|---|---|---|
| `ogos-init.sh` | `/init/ogos-init.sh` (initramfs) | Main init script; PID 1 alternative |
| `README.md` | — | This document |

## Related Directories

| Path | Contents |
|---|---|
| `services/audio/` | PipeWire + WirePlumber config |
| `services/display/` | Wayland session launcher |
| `services/input/` | udev gamepad rules + input stack docs |
| `services/network/` | NetworkManager config |
| `services/systemd/` | systemd units (target, session, audio) |
