#!/usr/bin/env bash
# OpenGame OS - Development Environment Setup
set -euo pipefail

echo "Setting up OpenGame OS development environment..."

# Install build dependencies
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
  qemu-efi-aarch64 \
  wget \
  curl \
  rsync \
  shellcheck \
  git \
  make \
  pv \
  xz-utils \
  python3 \
  python3-pip \
  python3-venv

# Install Python dependencies for the launcher
cd shell/launcher
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

echo "✅ Development environment setup complete!"
echo "Run 'make check-deps' to verify installation."