# OpenGame OS - Quick Start Guide

## Prerequisites

- **Host OS**: Ubuntu 22.04+ or Debian 12+ (bookworm)
- **RAM**: 16GB+ recommended for building
- **Storage**: 50GB+ free space
- **CPU**: 4+ cores recommended

## Step 1: Setup Development Environment

```bash
# Clone and enter the repository
cd "OpenGame OS"

# Install all build dependencies
sudo ./setup-dev-env.sh

# Verify dependencies are installed
make check-deps
```

## Step 2: Build Your First ISO

```bash
# Build the complete ISO (takes 20-40 minutes)
sudo make iso

# The ISO will be created in build/output/
ls -la build/output/*.iso

# For faster rebuilds after changes (uses existing rootfs):
sudo make iso --skip-debootstrap
```

## Step 3: Test in QEMU

```bash
# Boot the ISO in QEMU (requires 4GB+ RAM)
make qemu-test

# Or manually with custom settings:
qemu-system-x86_64 \
  -enable-kvm \
  -m 4G \
  -smp 4 \
  -cdrom build/output/opengame-os-*.iso \
  -boot d \
  -vga virtio \
  -display sdl,gl=on
```

## Step 4: Test the Launcher

```bash
# Test the Python launcher in development mode
cd shell/launcher
source .venv/bin/activate
python3 main.py

# Press F11 for fullscreen, ESC to quit
```

## Step 5: Write to USB (Optional)

```bash
# Find your USB device (BE CAREFUL!)
lsblk

# Write ISO to USB (replace /dev/sdX with your USB device)
sudo dd if=build/output/opengame-os-*.iso of=/dev/sdX bs=4M status=progress && sync
```

## Common Issues & Solutions

### Build Dependencies Missing
```bash
# If make check-deps fails, install manually:
sudo apt-get update
sudo apt-get install debootstrap xorriso grub-pc-bin grub-efi-amd64-bin \
  grub-common mtools squashfs-tools dosfstools gdisk parted \
  qemu-user-static binfmt-support wget curl shellcheck
```

### Python Launcher Issues
```bash
# Install Python dependencies:
cd shell/launcher
python3 -m venv .venv
source .venv/bin/activate
pip install pygame-ce psutil Pillow requests
```

### QEMU Won't Start
```bash
# Install QEMU and OVMF:
sudo apt-get install qemu-system-x86 ovmf

# If KVM acceleration fails, run without it:
qemu-system-x86_64 -m 4G -cdrom build/output/opengame-os-*.iso
```

### Build Fails with Permission Errors
```bash
# Make sure you're running as root for build commands:
sudo make iso

# But NOT for the launcher:
python3 main.py  # (not sudo)
```

## What to Expect

### First Boot (QEMU)
1. GRUB menu appears
2. Select "OpenGame OS (Live)"
3. System boots to launcher
4. You can navigate with keyboard/mouse

### Launcher Features
- **Arrow keys**: Navigate games
- **Enter**: Launch selected game
- **F11**: Toggle fullscreen
- **ESC**: Exit launcher
- **Tab**: Switch categories

### Current Limitations
- Steam games won't work in QEMU (no Steam installed)
- No real games in the live environment
- Audio might not work in QEMU
- Some graphics features disabled in VM

## Next Steps

1. **Test on real hardware** - burn ISO to USB and boot
2. **Install Steam** - add your game library
3. **Configure controllers** - plug in Xbox/PS controllers
4. **Customize settings** - adjust display, audio, etc.
5. **Report issues** - help improve the project

## Getting Help

- **Documentation**: Check `docs/` folder
- **Issues**: Create GitHub issue with logs
- **Logs**: Check `~/.opengameos/launcher.log`
- **Build logs**: Check terminal output during `make iso`

## Development Workflow

```bash
# Make changes to the launcher
cd shell/launcher
# Edit Python files...

# Test changes immediately
python3 main.py

# Rebuild ISO with changes
sudo make iso

# Test in QEMU
make qemu-test
```

## Contributing

1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Test thoroughly
5. Submit a pull request

See `docs/CONTRIBUTING.md` for detailed guidelines.