# OpenGame OS — Cloud Gaming / Streaming Mode

OpenGame OS includes first-class support for **game streaming** using
[Sunshine](https://github.com/LizardByte/Sunshine) as the streaming server and
[Moonlight](https://moonlight-stream.org/) as the client. This turns any OpenGame OS
machine into a personal cloud gaming server — games run locally on the GPU-equipped host,
and the video stream is delivered over the network to any Moonlight-compatible client.

---

## Architecture Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                        HOST MACHINE                              │
│                     (OpenGame OS)                                │
│                                                                  │
│  ┌─────────────┐    ┌─────────────────┐    ┌─────────────────┐  │
│  │  Game        │    │  ogos-compositor │    │    Sunshine     │  │
│  │  Process     │───►│  (Wayland)       │───►│  Stream Server  │  │
│  │  (Vulkan/    │    │                  │    │                 │  │
│  │   DXVK)      │    │  wlr-screencopy  │    │  NVENC/AMF/     │  │
│  └─────────────┘    │  (frame capture) │    │  VAAPI encode   │  │
│                      └─────────────────┘    └────────┬────────┘  │
│                                                       │           │
│                                             H.264/HEVC/AV1       │
│                                             + Opus audio         │
└───────────────────────────────────────────────────────┼──────────┘
                                                        │
                                              Network (LAN/WAN)
                                                        │
                    ┌───────────────────────────────────┼──────────┐
                    │                    CLIENT          │          │
                    │              (Moonlight app)       │          │
                    │                                    ▼          │
                    │  ┌─────────────┐    ┌─────────────────────┐  │
                    │  │  Display     │◄───│  Moonlight          │  │
                    │  │  (TV/phone/ │    │  H.264/HEVC/AV1     │  │
                    │  │   tablet/PC)│    │  decode + render    │  │
                    │  └─────────────┘    └─────────────────────┘  │
                    │  ┌─────────────┐    ┌─────────────────────┐  │
                    │  │  Controller/ │───►│  Input forwarding   │  │
                    │  │  Keyboard   │    │  (UDP to host)      │  │
                    │  └─────────────┘    └─────────────────────┘  │
                    └──────────────────────────────────────────────┘
```

---

## Components

### Sunshine — The Streaming Server

[Sunshine](https://github.com/LizardByte/Sunshine) is the open-source successor to
GeForce Experience's GameStream feature. It runs on the host (the OpenGame OS machine
with the GPU) and:

1. **Captures frames** from the Wayland compositor using the `wlr-screencopy` protocol
2. **Hardware-encodes** them using NVENC (NVIDIA), AMF (AMD), or VA-API (Intel/AMD open)
3. **Transmits** the encoded stream over UDP using the NVHTTP/RTSP protocol suite that
   Moonlight clients understand
4. **Receives input** (keyboard, mouse, gamepad) from Moonlight clients and forwards
   them to the game via uinput virtual devices

Sunshine exposes a **web UI** at `https://<host>:47990/` for configuration, game
library management, and client pairing.

### Moonlight — The Client

[Moonlight](https://moonlight-stream.org/) is the open-source NVIDIA GameStream client.
It runs on the device you want to play on:

| Platform | Client | Notes |
|---|---|---|
| Android | Moonlight Android | Play on phone/tablet over 5 GHz WiFi |
| iOS / iPadOS | Moonlight iOS | Best with MFi controller |
| Apple TV | Moonlight tvOS | HEVC decode, Apple TV 4K recommended |
| Windows PC | Moonlight PC | Secondary PC as thin client |
| Linux PC | Moonlight QT | Another Linux box as client |
| Raspberry Pi | Moonlight Embedded | Dedicated streaming box with Pi 4/5 |
| NVIDIA SHIELD | GameStream built-in | Native Moonlight protocol support |
| Smart TV | Some support wearos/tizen | Varies by manufacturer |

**Minimum recommended client hardware:**
- H.264 1080p60: any device with hardware H.264 decode (nearly all modern devices)
- HEVC 1080p60: any device with hardware HEVC decode (2015+)
- AV1 1080p60: newer devices (2022+) with AV1 decode
- 4K60 HEVC: needs 4K HEVC hardware decode (Apple TV 4K, NVIDIA SHIELD, modern phones)

---

## How It Works — Frame Pipeline

The full path from game GPU render to client display:

### Step 1: Game Renders Frame

The game (native Vulkan, DXVK, or VKD3D-Proton) renders a frame to a `VkImage` and
submits it via `wl_surface.commit` as a DMA-BUF to `ogos-compositor`.

### Step 2: Compositor Presents + Screencopy

`ogos-compositor` presents the frame to the display via DRM/KMS (direct scanout when
possible). Simultaneously, if Sunshine has a screencopy frame listener active, the
compositor delivers a reference to the DMA-BUF to Sunshine via `wlr_screencopy_v1`.

**Zero-copy path (preferred):**
When using `wlr-screencopy` v3 with DMA-BUF export + a hardware encoder that accepts
DMA-BUF input (NVENC, AMF), the GPU buffer is passed directly to the encoder with no
CPU readback. The path is:

```
VkImage (game render)
  → wl_surface DMA-BUF
    → KMS direct scanout (display)
    → wlr-screencopy DMA-BUF export
      → NVENC/AMF/VAAPI DMA-BUF input
        → H.264/HEVC/AV1 bitstream
```

**CPU readback path (fallback):**
If DMA-BUF passthrough is not supported, Sunshine copies the frame to CPU memory
(a full GPU→CPU readback), then passes it to the software encoder or hardware
encoder via CPU memory. This adds ~1–3 ms latency and CPU load.

### Step 3: Hardware Video Encoding

| GPU | Encoder | Codec Support | Encode Latency |
|---|---|---|---|
| NVIDIA RTX 2000+ | NVENC (7th gen) | H.264, HEVC, AV1* | ~1–2ms |
| NVIDIA GTX 1000+ | NVENC (6th gen) | H.264, HEVC | ~2–4ms |
| AMD RX 6000+ (RDNA2) | AMF / VCE | H.264, HEVC | ~2–4ms |
| AMD RX 7000+ (RDNA3) | AMF / VCE | H.264, HEVC, AV1 | ~2–4ms |
| Intel Arc A380+ | QuickSync/MFX | H.264, HEVC, AV1 | ~2–5ms |
| Intel Tiger Lake+ | QuickSync/VAAPI | H.264, HEVC | ~3–6ms |

*AV1 on NVIDIA requires Ada Lovelace (RTX 4000 series)

The encoder outputs an IDR frame at session start (allows the client to decode from
scratch), then P-frames (references previous frame) for subsequent frames. B-frames
are disabled to minimize encode latency.

### Step 4: Network Transmission

Sunshine uses the **NVIDIA GameStream protocol** (reverse-engineered and documented
by the Moonlight team). The protocol uses:

- **RTSP** (TCP 48010): session description and capability negotiation
- **Control channel** (TCP 47984): session management, heartbeat
- **Video stream** (UDP 47989): raw encoded video datagrams with sequence numbers
- **Audio stream** (UDP 48000): Opus audio frames

The video datagrams include **Forward Error Correction (FEC)** Reed-Solomon parity
packets (configurable 0–50%). FEC allows the client to reconstruct lost packets
without requesting retransmission (no round-trip penalty). For LAN streaming with
negligible packet loss, FEC can be set to 0%.

**Recommended network:**
- **LAN:** Gigabit Ethernet or 5 GHz WiFi 6 (802.11ax). Latency: 1–3ms.
  Avoid 2.4 GHz WiFi (too much interference, high latency variability).
- **WAN:** 20+ Mbps symmetric internet connection for 1080p60 HEVC.
  Use a VPN (WireGuard recommended) for security over internet.
- **Latency budget:** total end-to-end latency = game render (2–8ms) + encode (1–4ms)
  + network (1–3ms LAN or 20–50ms WAN) + decode (1–3ms) + display pipeline (1–8ms).
  **LAN total: 6–25ms. WAN total: 25–70ms.**

### Step 5: Client Decodes and Displays

Moonlight receives the encoded video UDP datagrams, reconstructs frames (using FEC),
and hardware-decodes them. On a modern phone, PC, or TV, H.264/HEVC decode is fully
hardware-accelerated. Decoded frames are rendered to the display immediately.

### Step 6: Input Forwarding (Reverse Path)

The Moonlight client captures gamepad, keyboard, and mouse input and sends it over the
control channel (TCP) to Sunshine. Sunshine creates **virtual input devices** via
Linux's `uinput` kernel interface:

- Gamepad: `/dev/input/js0` (Xbox 360-compatible via `xpad` emulation)
- Keyboard: virtual keyboard events forwarded to the Wayland seat via `uinput`
- Mouse: relative pointer events via uinput, delivered to the focused Wayland surface

This means the game receives controller input as if it were a real USB gamepad plugged
into the host — no special game support required.

---

## Setup Instructions

### 1. Install Sunshine on the OpenGame OS Host

**Arch Linux:**
```bash
# From AUR:
yay -S sunshine

# Or from the official Sunshine release:
wget https://github.com/LizardByte/Sunshine/releases/latest/download/sunshine-linux-x86_64.AppImage
chmod +x sunshine-linux-x86_64.AppImage
sudo mv sunshine-linux-x86_64.AppImage /usr/local/bin/sunshine
```

**Debian / Ubuntu:**
```bash
wget https://github.com/LizardByte/Sunshine/releases/latest/download/sunshine-ubuntu-22.04-x86_64.deb
sudo dpkg -i sunshine-ubuntu-22.04-x86_64.deb
```

### 2. Configure Sunshine

Copy the OpenGame OS Sunshine configuration:
```bash
sudo mkdir -p /etc/sunshine
sudo cp /usr/share/opengame-os/streaming/sunshine-config.conf /etc/sunshine/sunshine.conf
```

Or copy from this repository:
```bash
cp graphics/streaming/sunshine-config.conf ~/.config/sunshine/sunshine.conf
```

### 3. Set Up udev Rules for uinput (Gamepad Emulation)

Sunshine needs write access to `/dev/uinput` to create virtual controllers:

```bash
# Create udev rule
cat | sudo tee /etc/udev/rules.d/85-sunshine-uinput.rules << 'EOF'
SUBSYSTEM=="input", KERNEL=="uinput", GROUP="input", MODE="0660"
EOF

# Add your user to the input group
sudo usermod -aG input $USER

# Reload udev
sudo udevadm control --reload-rules
sudo udevadm trigger

# Log out and back in (or reboot) for group membership to take effect
```

### 4. Start Sunshine as a systemd User Service

```bash
# Enable and start the service
systemctl --user enable --now sunshine

# Check status
systemctl --user status sunshine

# View live logs
journalctl --user -u sunshine -f
```

The Sunshine web UI will be available at: **https://localhost:47990/**

Accept the self-signed certificate in your browser (it's automatically generated).

### 5. Set Up the OpenGame OS Integration

Sunshine needs to capture from `ogos-compositor`. Ensure the environment variable
`WAYLAND_DISPLAY` is set to the compositor's socket before Sunshine starts.

This is handled automatically by the systemd session:
- `ogos-compositor` sets `WAYLAND_DISPLAY=ogos-0`
- The Sunshine systemd unit inherits this via `WAYLAND_DISPLAY` in the user environment
- Sunshine's `wlr` capture backend connects to `ogos-0`

To verify: `echo $WAYLAND_DISPLAY` in a terminal started from the gaming session
should print `ogos-0`.

### 6. Pair a Moonlight Client

1. **Install Moonlight** on your client device:
   - Android/iOS: Moonlight on Google Play / App Store
   - PC: https://moonlight-stream.org/

2. **On the Moonlight client:** add a new PC → enter the host's IP address
   (use `ip addr show` on the host to find it, e.g., `192.168.1.100`).

3. **PIN pairing:** Moonlight will display a 4-digit PIN. Enter it in the Sunshine
   web UI at **https://<host>:47990/** → "PIN Pairing" → enter the PIN.

4. **Start a game:** in Moonlight, select the OpenGame OS host → choose a game from
   the library → connect. The game will launch on the host and stream to your device.

---

## Latency Optimization

### LAN Streaming (Best Case)

For minimum latency on a wired Gigabit LAN:

```bash
# In sunshine-config.conf:
codec = hevc            # Better compression than H.264 at same bitrate
encoder = nvenc         # Or amdvce/vaapi for AMD/Intel
nvenc_preset = p1       # Fastest NVENC preset
nvenc_tune = ull        # Ultra-low latency
bitrate = 100000        # 100 Mbps - use the bandwidth available on LAN
fec_percentage = 0      # No FEC needed on reliable LAN
frame_pacing = strict   # Deliver frames immediately
wait_for_vsync = false  # Don't wait for vsync (VRR handles tearing)
```

**Tip:** Set your router's QoS to prioritize UDP traffic from the streaming host on
ports 47989 and 48000. This ensures streaming traffic isn't delayed by other devices.

### WiFi Optimization

```bash
# More conservative settings for WiFi
bitrate = 30000         # 30 Mbps (WiFi 5 GHz is reliable at this rate)
fec_percentage = 10     # 10% FEC for WiFi packet loss tolerance
congestion_control = enabled
```

Set your 5 GHz WiFi channel to a non-congested one (`iw dev wlan0 scan | grep SSID`).
Use WiFi 6 (802.11ax) if available — it has lower latency than WiFi 5.

### NVFBC (NVIDIA Only, Lowest Latency)

On NVIDIA GPUs, `NVFBC` (NVIDIA Frame Buffer Capture) can capture frames directly
from the GPU framebuffer without going through the Wayland compositor screencopy
path. This saves ~1–2ms.

```bash
# In sunshine-config.conf (NVIDIA only):
capture = nvfbc
```

NVFBC requires the NVFBC SDK and is only available on NVIDIA professional/workstation
GPUs (Quadro) by default. GeForce users need a patch or NVFBC unlock tool.

---

## Cloud Gaming over the Internet (WAN)

For streaming outside your home network:

### Option 1: WireGuard VPN (Recommended)

Set up a WireGuard VPN tunnel from the client back to the host:

```bash
# Install WireGuard on host
sudo apt install wireguard

# Generate keys
wg genkey | tee /etc/wireguard/private.key | wg pubkey > /etc/wireguard/public.key

# Configure wg0.conf (see WireGuard documentation)
# Then: systemctl enable --now wg-quick@wg0
```

With WireGuard:
- All streaming traffic is end-to-end encrypted (AES-256-GCM)
- Port forwarding is only needed for WireGuard's UDP port (51820)
- Moonlight connects to the WireGuard tunnel IP (e.g., 10.0.0.1)

### Option 2: UPnP Port Forwarding

For routers that support UPnP, set `upnp = enabled` in `sunshine-config.conf`.
Sunshine will automatically forward the required ports:

| Port | Protocol | Purpose |
|---|---|---|
| 47984 | TCP | Control (session management) |
| 47989 | TCP | Video stream setup |
| 47990 | TCP | Web UI / HTTPS API |
| 48010 | TCP | RTSP session description |
| 47998–48000 | UDP | Audio/video streaming |
| 8000–8010 | UDP | Control |

### WAN Streaming Configuration

```bash
# For WAN, use more conservative settings:
bitrate = 15000          # 15 Mbps for good quality over 20+ Mbps internet
max_video_bitrate = 30000
codec = hevc             # Better bandwidth efficiency than H.264
fec_percentage = 20      # 20% FEC for internet packet loss
congestion_control = enabled
```

---

## Game Library Management

Sunshine's game library is configured via `apps.json`. The OpenGame OS launcher
manages this file automatically, but you can also edit it manually.

Example `apps.json`:

```json
{
  "apps": [
    {
      "name": "Steam",
      "cmd": "steam",
      "image-path": "/usr/share/opengame-os/covers/steam.png",
      "exclude-global-prep-cmd": "false",
      "elevated": "false",
      "auto-detach": "true",
      "wait-all": "true",
      "exit-timeout": "5",
      "prep-cmd": [
        {
          "do": "bash -c 'source /etc/opengame-os/setup-gpu.sh'",
          "undo": "",
          "elevated": "false"
        }
      ]
    },
    {
      "name": "Cyberpunk 2077",
      "cmd": "steam steam://launch/1091500",
      "image-path": "/usr/share/opengame-os/covers/cyberpunk2077.png",
      "auto-detach": "false",
      "wait-all": "true"
    },
    {
      "name": "Desktop",
      "cmd": "",
      "image-path": "",
      "auto-detach": "false"
    }
  ]
}
```

The "Desktop" app (empty `cmd`) streams the full Wayland desktop session, allowing
clients to interact with the full OpenGame OS desktop rather than a specific game.

---

## Audio Setup with PipeWire

OpenGame OS uses PipeWire for audio. For game streaming, create a virtual audio sink
that Sunshine captures from, and route game audio to it:

```bash
# Create a virtual "sunshine" audio sink
pactl load-module module-null-sink \
    sink_name=sunshine \
    sink_properties="device.description=Sunshine Stream"

# Make it the default for applications
pactl set-default-sink sunshine

# In sunshine-config.conf:
# audio_sink = sunshine.monitor
```

For persistent configuration, add this to PipeWire's config:

```bash
# /etc/pipewire/pipewire.conf.d/10-sunshine.conf
context.modules = [
  {   name = libpipewire-module-loopback
      args = {
        node.description = "Sunshine Audio"
        capture.props = {
          node.name = "capture.sunshine"
          audio.position = [ FL FR ]
          stream.dont-remix = true
          node.passive = true
        }
        playback.props = {
          node.name = "sunshine.output"
          audio.position = [ FL FR ]
          media.class = "Audio/Sink"
          node.description = "Sunshine"
        }
      }
  }
]
```

---

## Troubleshooting

### "No video signal" on Moonlight

1. Verify Sunshine is running: `systemctl --user status sunshine`
2. Verify `WAYLAND_DISPLAY` is set: `echo $WAYLAND_DISPLAY` (should be `ogos-0`)
3. Check Sunshine logs: `journalctl --user -u sunshine -n 50`
4. Ensure ogos-compositor is running and exposing wlr-screencopy

### High Latency

1. Check network route: `traceroute <client_ip>` — minimize hops
2. Use wired Ethernet on both host and client
3. Set `nvenc_preset = p1` and `nvenc_tune = ull` for NVIDIA
4. Disable frame pacing jitter smoothing: `frame_pacing = strict`
5. Check if CPU or GPU is throttling: `watch -n 1 sensors`

### Choppy Video / Stuttering

1. Increase bitrate: `bitrate = 50000` (or higher for LAN)
2. Enable FEC for WiFi: `fec_percentage = 10`
3. Check GPU encoder utilization: `nvtop` or `radeontop`
4. Ensure GPU is in performance mode: check `setup-gpu.sh` ran correctly

### Gamepad Not Working

1. Check udev rule: `ls -la /dev/uinput`
2. Check user group: `groups $USER` (should include `input`)
3. Verify uinput module: `lsmod | grep uinput`
4. Check Sunshine gamepad config: `gamepad = enabled` in sunshine-config.conf

---

## File Reference

| File | Purpose |
|---|---|
| `sunshine-config.conf` | Main Sunshine server configuration |
| `apps.json` (generated) | Game library for Moonlight clients |
| `../compositor/ogos-compositor.c` | Wayland compositor with wlr-screencopy support |
| `../drivers/setup-gpu.sh` | GPU setup (sets WAYLAND_DISPLAY, enables hardware encode) |

---

## Further Reading

- [Sunshine Documentation](https://docs.lizardbyte.dev/projects/sunshine/)
- [Moonlight Client Downloads](https://moonlight-stream.org/)
- [NVENC Programming Guide](https://docs.nvidia.com/video-technologies/video-codec-sdk/nvenc-video-encoder-api-prog-guide/)
- [AMD AMF SDK](https://github.com/GPUOpen-LibrariesAndSDKs/AMF)
- [VA-API Documentation](https://intel.github.io/libva/)
- [WireGuard Setup Guide](https://www.wireguard.com/quickstart/)
- [PipeWire Documentation](https://pipewire.pages.freedesktop.org/pipewire/)
