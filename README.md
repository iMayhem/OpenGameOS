# OpenGameOS

A gaming-focused Linux distribution built for performance, compatibility, and ease of use.

## 🎮 What is OpenGameOS?

OpenGameOS is a specialized Linux distribution designed specifically for gaming. It combines the power and flexibility of Linux with optimizations and tools that make gaming seamless and enjoyable.

## ✨ Key Features

- **Gaming-Optimized Kernel**: Custom kernel with gaming patches (BORE scheduler, low-latency optimizations)
- **Universal Game Compatibility**: Built-in support for Steam, Proton, Wine, and Android games
- **Modern UI**: Clean, controller-friendly launcher built with Python/Pygame
- **Live Boot Ready**: Bootable ISO for testing without installation
- **Hardware Optimized**: Automatic GPU driver setup, audio optimization with PipeWire
- **Network Gaming**: Optimized network stack for online gaming

## 🚀 Quick Start

### Prerequisites
- Ubuntu 22.04+ or Debian 12+ (for building)
- 16GB+ RAM recommended
- 50GB+ free disk space
- Root access for building

### Build Your First ISO

```bash
# Clone the repository
git clone https://github.com/iMayhem/OpenGameOS.git
cd OpenGameOS

# Install build dependencies
sudo ./setup-dev-env.sh

# Build the ISO (takes 20-40 minutes)
sudo make iso

# Test in QEMU
make qemu-test
```

The built ISO will be in `build/output/opengame-os-*.iso`

## 📖 Documentation

- [Quick Start Guide](QUICKSTART.md) - Get up and running quickly
- [Architecture Overview](docs/ARCHITECTURE.md) - Technical details
- [Hardware Compatibility](docs/HARDWARE.md) - Supported hardware
- [Contributing Guide](docs/CONTRIBUTING.md) - How to contribute

## 🎯 Project Goals

1. **Zero-Configuration Gaming**: Games should just work out of the box
2. **Performance First**: Every component optimized for gaming workloads
3. **Universal Compatibility**: Support all major gaming platforms and stores
4. **User-Friendly**: Accessible to both Linux veterans and newcomers
5. **Open Source**: Fully transparent and community-driven

## 🛠 Components

### Core System
- **Kernel**: Linux 6.12+ with gaming patches
- **Init**: systemd with gaming-optimized services
- **Audio**: PipeWire with low-latency configuration
- **Graphics**: Mesa with gaming optimizations, Vulkan support

### Gaming Stack
- **Steam**: Native Steam client with Proton
- **Wine**: Latest Wine with gaming optimizations
- **Android**: Waydroid for Android game compatibility
- **Emulation**: RetroArch for retro gaming

### User Interface
- **Launcher**: Custom Python/Pygame launcher
- **Desktop**: Minimal Wayland session
- **Controller Support**: Full gamepad navigation

## 🏗 Build System

OpenGameOS uses a sophisticated build system based on:
- **debootstrap**: Creates minimal Debian base
- **Custom scripts**: Adds gaming optimizations
- **Live boot**: Creates hybrid BIOS/UEFI ISOs
- **Kernel building**: Automated kernel compilation

## 🤝 Contributing

We welcome contributions! Please see our [Contributing Guide](docs/CONTRIBUTING.md) for details.

### Development Workflow
1. Fork the repository
2. Create a feature branch
3. Make your changes
4. Test thoroughly (especially ISO builds)
5. Submit a pull request

## 📋 System Requirements

### Minimum
- 64-bit x86 processor
- 4GB RAM
- 20GB storage
- DirectX 11 compatible GPU

### Recommended
- Modern multi-core processor
- 16GB+ RAM
- SSD storage
- Dedicated GPU (NVIDIA/AMD)

## 🐛 Known Issues

See our [Issue Tracker](https://github.com/iMayhem/OpenGameOS/issues) for current known issues and feature requests.

## 📄 License

OpenGameOS is released under the [MIT License](LICENSE).

## 🙏 Acknowledgments

- Linux kernel developers
- Debian project
- Steam/Valve for Proton
- Wine project
- All the amazing open source gaming community

---

**Made with ❤️ for the gaming community**