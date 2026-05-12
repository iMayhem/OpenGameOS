# Contributing to OpenGame OS

Thank you for your interest in contributing! OpenGame OS is a community project and we
welcome contributions of all kinds — code, documentation, testing, hardware reports,
and even bug reports.

---

## Table of Contents

1. [Code of Conduct](#code-of-conduct)
2. [Getting Started](#getting-started)
3. [Development Environment](#development-environment)
4. [Project Structure](#project-structure)
5. [Build & Test](#build--test)
6. [Coding Standards](#coding-standards)
7. [Submitting Changes](#submitting-changes)
8. [Areas That Need Help](#areas-that-need-help)
9. [Reporting Bugs](#reporting-bugs)
10. [Hardware Compatibility Reports](#hardware-compatibility-reports)

---

## Code of Conduct

We follow the [Contributor Covenant v2.1](https://www.contributor-covenant.org/version/2/1/code_of_conduct/).
In short: be respectful, be constructive, be patient. We will not tolerate harassment.

If you experience or witness unacceptable behavior, report it to `conduct@opengame-os.org`.

---

## Getting Started

### Prerequisites

You will need a **Debian 12 (bookworm) or Ubuntu 22.04+** host to build OpenGame OS.  
Other Debian-based distros may work but are not tested.

Minimum host specs for building:
- 4-core CPU (more = faster `mksquashfs` and debootstrap)
- 16 GB RAM (8 GB minimum, more is better)
- 30 GB free disk space for build output

### Fork and clone

1. Fork the repository on GitHub.
2. Clone your fork:
   ```sh
   git clone https://github.com/YOUR_USERNAME/opengame-os.git
   cd opengame-os
   ```
3. Add the upstream remote:
   ```sh
   git remote add upstream https://github.com/opengame-os/opengame-os.git
   ```

---

## Development Environment

### Install build dependencies

```sh
sudo apt-get update
sudo apt-get install -y \
  debootstrap \
  xorriso \
  grub-pc-bin \
  grub-efi-amd64-bin \
  grub-efi-amd64-signed \
  grub-common \
  mtools \
  squashfs-tools \
  dosfstools \
  e2fsprogs \
  parted \
  gdisk \
  qemu-user-static \
  binfmt-support \
  qemu-system-x86 \
  qemu-system-arm \
  ovmf \
  wget \
  curl \
  rsync \
  shellcheck \
  git \
  make \
  pv \
  xz-utils
```

### Verify your environment

```sh
make check-deps
```

This runs a preflight check that verifies all required tools are available.

### QEMU testing (no physical hardware needed)

You can test the ISO in QEMU without writing to real hardware:

```sh
# Test x86_64 ISO in QEMU/KVM (UEFI mode)
make qemu-test

# Or manually:
qemu-system-x86_64 \
  -enable-kvm \
  -m 4G \
  -smp 4 \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE.fd \
  -drive if=pflash,format=raw,file=/tmp/ovmf_vars.fd \
  -cdrom build/output/opengame-os-$(date +%Y%m%d).iso \
  -boot d \
  -vga virtio \
  -display sdl,gl=on
```

---

## Project Structure

```
OpenGame OS/
├── Makefile                    # Top-level build targets
├── LICENSE                     # GPLv2
├── build/
│   ├── build-iso.sh            # x86_64 ISO builder
│   ├── build-arm-image.sh      # ARM disk image builder
│   ├── output/                 # Build artifacts (gitignored)
│   └── rootfs/
│       ├── build-rootfs.sh     # Base rootfs builder (debootstrap)
│       └── packages.txt        # Package list
├── installer/
│   ├── install.sh              # Guided interactive installer
│   └── partitions/
│       ├── gpt-layout.sh       # GPT partition script
│       └── mbr-layout.sh       # MBR partition script
├── docs/
│   ├── README.md               # Main project README
│   ├── ARCHITECTURE.md         # System architecture
│   ├── CONTRIBUTING.md         # This file
│   └── HARDWARE.md             # Supported hardware
└── .github/
    ├── ISSUE_TEMPLATE/
    │   ├── bug_report.md
    │   └── feature_request.md
    └── workflows/
        └── ci.yml
```

**Key rule**: Every build script must be self-contained and runnable independently.
`build-iso.sh` calls `build-rootfs.sh`'s output, but they do not source each other.

---

## Build & Test

### Building the ISO

```sh
# Full build (takes 15-30 minutes depending on hardware and mirror speed)
sudo make iso

# Build with a local Debian mirror (much faster):
sudo make iso MIRROR=http://ftp.us.debian.org/debian

# Build with more compression workers:
sudo make iso JOBS=8

# Keep the rootfs after building (for iterating on chroot changes):
sudo make iso KEEP_ROOTFS=1
```

### Building the ARM image

```sh
# Raspberry Pi 4
sudo make arm-image TARGET=rpi4

# Pinebook Pro
sudo make arm-image TARGET=pinebook

# All supported ARM targets
sudo make arm-image-all
```

### Building just the rootfs (fastest iteration cycle)

```sh
# Build rootfs only (no ISO, no squashfs)
sudo make rootfs

# Build rootfs and pack it as a tarball
sudo make rootfs TARBALL=1
```

### Linting scripts

All shell scripts must pass `shellcheck`:

```sh
make lint
# or manually:
shellcheck build/build-iso.sh build/build-arm-image.sh \
           build/rootfs/build-rootfs.sh \
           installer/install.sh \
           installer/partitions/gpt-layout.sh \
           installer/partitions/mbr-layout.sh
```

### Testing the installer without real hardware

You can test the installer using a loop file as a fake disk:

```sh
# Create a fake 20 GB disk image
truncate -s 20G /tmp/test-disk.img
# Attach it as a loop device
LOOP=$(sudo losetup --find --show /tmp/test-disk.img)
echo "Loop device: ${LOOP}"

# Run the installer targeting the loop device
sudo bash installer/install.sh
# When prompted for disk, enter: ${LOOP}
# e.g.: /dev/loop0

# Clean up
sudo losetup -d "${LOOP}"
```

---

## Coding Standards

### Shell Scripts

All scripts in this project are **Bash** (not sh, not zsh, not dash).
Shebang must be `#!/usr/bin/env bash`.

**Required**:
- `set -euo pipefail` at the top of every script
- `IFS=$'\n\t'` to prevent word-splitting surprises
- All variables must be double-quoted: `"${VAR}"` not `$VAR`
- Error handling: every non-trivial command must either be checked or have `|| true`
- Scripts that require root must check `[[ $EUID -eq 0 ]]`
- Scripts that interact with disks must have cleanup traps
- Color output: check `[[ -t 1 ]]` before using ANSI codes — scripts may be piped

**Style**:
```bash
# Good
DISK="${1:-/dev/sda}"
[[ -b "${DISK}" ]] || die "Not a block device: ${DISK}"

# Bad
DISK=$1
if [ ! -b $DISK ]; then
  echo "Error"
  exit 1
fi
```

**Functions**: use lowercase with underscores. `install_packages()`, not `InstallPackages`.

**Constants**: UPPER_CASE. `DEBIAN_RELEASE="bookworm"`.

**Line length**: soft limit of 100 chars. Long commands should use `\` continuation.

### Commit Messages

Follow [Conventional Commits](https://www.conventionalcommits.org/):

```
<type>(<scope>): <short description>

[optional body]

[optional footer(s)]
```

Types: `feat`, `fix`, `docs`, `refactor`, `test`, `chore`, `build`

Scopes: `iso`, `arm`, `rootfs`, `installer`, `partitions`, `docs`, `ci`

Examples:
```
feat(installer): add unattended mode with config file support
fix(rootfs): correct user group membership for 'render' group
docs(arch): add PipeWire design decision rationale
build(iso): use XZ level 9 for smaller squashfs
chore(deps): update firmware-linux-nonfree version in packages.txt
```

Commit messages must be in the **imperative mood**: "add feature" not "added feature".

### Pull Request Requirements

- [ ] `make lint` passes (no shellcheck errors)
- [ ] `make iso` completes successfully (or ARM build if that's what changed)
- [ ] New features have been tested in QEMU
- [ ] Documentation updated if behavior changes
- [ ] Commit history is clean (squash WIP commits before PR)
- [ ] PR description explains **what** changed and **why**

---

## Submitting Changes

### Workflow

1. Create a feature branch from `main`:
   ```sh
   git checkout main
   git pull upstream main
   git checkout -b feat/your-feature-name
   ```

2. Make your changes. Commit frequently with meaningful messages.

3. Rebase on main before submitting:
   ```sh
   git fetch upstream
   git rebase upstream/main
   ```

4. Push to your fork:
   ```sh
   git push origin feat/your-feature-name
   ```

5. Open a Pull Request on GitHub against `opengame-os/opengame-os:main`.

### PR Review Process

- All PRs require at least **1 review** from a maintainer before merging.
- CI must pass (shellcheck + basic build test).
- Large changes (new build targets, new boot modes) require **2 reviews**.
- Maintainers aim to review within **5 business days**.

### Getting a PR merged faster

- Keep PRs focused. One feature or fix per PR.
- Include before/after QEMU screenshots for UI changes.
- For hardware-specific changes, include `lspci` / `dmesg` output showing it works.

---

## Areas That Need Help

Here are the areas where contributions would have the most impact:

### High Priority

| Area | What's needed | Skills |
|------|--------------|--------|
| NVIDIA driver integration | Automated detection + one-command install | Bash, DKMS |
| Installer TUI | ncurses-based graphical installer | Bash or Python (whiptail/dialog) |
| OTA update system | A/B partition update mechanism | Bash, Python |
| First-boot wizard | Welcome screen + initial setup | Bash, greetd |
| ARM: Radxa Rock 5B | Add board support (RK3588) | ARM, U-Boot, devicetree |
| ARM: Orange Pi 5 | Add board support (RK3588S) | ARM, U-Boot |

### Medium Priority

| Area | What's needed | Skills |
|------|--------------|--------|
| Flatpak integration | Add Flatpak support to packages.txt + greetd session | Bash |
| Waydroid | Android app compatibility | Bash, LXC, Android |
| Controller config GUI | TUI for controller remapping | Python, evdev |
| CI pipeline | GitHub Actions: build ISO on push | YAML, GitHub Actions |
| Test framework | Automated installer tests using QEMU | Bash, QEMU |
| MangoHud defaults | Sensible default config for gaming | Configuration |

### Documentation

| Area | What's needed |
|------|--------------|
| HARDWARE.md | More detailed per-board setup guides |
| Game compatibility | Wiki page for tested games + Proton versions |
| Wine configuration | How to set up Wine prefixes manually |
| Overclocking | AMD CoreCtrl and NVIDIA OC guides |
| Streaming | Sunshine + Moonlight setup for game streaming |

### Testing

If you can test on real hardware, please:
1. File a hardware compatibility report in GitHub Discussions
2. Include: board/CPU/GPU model, what works, what doesn't, dmesg errors
3. Test the installer end-to-end, not just the live environment

---

## Reporting Bugs

Please use the [bug report template](.github/ISSUE_TEMPLATE/bug_report.md).

Before filing a bug:
1. Search existing issues to avoid duplicates
2. Test with the latest release ISO
3. If the bug involves hardware, check if it's a hardware-specific issue or general

For **build system bugs** (build-iso.sh fails), include:
- The full terminal output (redirect to a file: `sudo make iso 2>&1 | tee build.log`)
- Host OS and kernel version: `uname -a`
- Available disk space: `df -h`

For **installer bugs**, include:
- `/var/log/opengame-install.log` (generated by the installer)
- Disk layout before install: `lsblk -f`
- Boot mode: UEFI or BIOS

---

## Hardware Compatibility Reports

Even if you just want to report that OpenGame OS works (or doesn't work) on your hardware,
that's incredibly valuable. Please post in [GitHub Discussions](https://github.com/opengame-os/opengame-os/discussions)
under the "Hardware Compatibility" category.

Include:
```
## Hardware Report

**CPU**: AMD Ryzen 7 5800X3D
**GPU**: AMD RX 6800 XT
**RAM**: 32 GB DDR4-3600
**Storage**: Samsung 970 EVO 1 TB NVMe
**Motherboard**: ASUS ROG Crosshair VIII Hero (X570)
**Network**: Intel I225-V (Ethernet), Intel AX210 (Wi-Fi)
**OpenGame OS version**: 0.1.0 (ISO date 2024-01-15)

**Boot mode**: UEFI (Secure Boot: disabled)

**What works**:
- [x] Boot from ISO
- [x] Install to disk
- [x] AMDGPU driver (vulkan, opengl)
- [x] Steam (native Linux games)
- [x] Steam (Proton, tested with Elden Ring)
- [x] PipeWire audio
- [x] Wi-Fi (ax210)
- [x] Bluetooth (Apple Magic Keyboard)
- [x] Xbox Series controller (USB + BT)

**What doesn't work**:
- [ ] Suspend/resume (system freezes on wake)

**Notes**: Had to disable Resizable BAR in BIOS for Vulkan to initialize correctly.
```

---

## Release Process (for maintainers)

1. Tag the release: `git tag -s v0.x.0 -m "OpenGame OS v0.x.0"`
2. Push tag: `git push upstream v0.x.0`
3. CI builds ISO and ARM images automatically
4. Create GitHub Release, upload ISOs and ARM images
5. Update `docs/README.md` badges and version numbers
6. Announce in Discussions and Matrix

**Version scheme**: `MAJOR.MINOR.PATCH`
- MAJOR: breaking changes (new partition scheme, incompatible installer)
- MINOR: new features (new board support, new component)
- PATCH: bug fixes, package updates

---

## Questions?

Don't hesitate to ask questions in [GitHub Discussions](https://github.com/opengame-os/opengame-os/discussions)
or Matrix at `#opengame-os:matrix.org`. The project is small and we're happy to
help new contributors get started.
