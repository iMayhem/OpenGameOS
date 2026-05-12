# =============================================================================
#  OpenGame OS — Top-Level Makefile
#
#  Common targets:
#    make iso              Build the x86_64 bootable ISO
#    make arm-image        Build an ARM disk image (TARGET=rpi4 by default)
#    make rootfs           Build the base rootfs only (faster iteration)
#    make install          Run the interactive installer
#    make clean            Remove all build outputs
#    make lint             Run shellcheck on all scripts
#    make check-deps       Verify build dependencies are installed
#    make qemu-test        Boot the latest ISO in QEMU/KVM
#    make help             Show this help
#
#  Variables:
#    RELEASE=bookworm      Debian release for the rootfs
#    MIRROR=http://...     Debian mirror URL
#    JOBS=N                Parallel jobs (default: nproc)
#    TARGET=rpi4           ARM target board (for make arm-image)
#    IMAGE_SIZE=8G         ARM image size (for make arm-image)
#    OUTPUT=path/to.iso    Override output path
#    KEEP_ROOTFS=1         Keep rootfs after ISO build (for debugging)
#
#  Examples:
#    sudo make iso
#    sudo make iso MIRROR=http://ftp.us.debian.org/debian JOBS=8
#    sudo make arm-image TARGET=pinebook
#    sudo make clean
# =============================================================================

# ---------------------------------------------------------------------------
# Toolchain / environment
# ---------------------------------------------------------------------------
SHELL       := /bin/bash
.SHELLFLAGS := -euo pipefail -c

# Detect root
EUID := $(shell id -u)

# ---------------------------------------------------------------------------
# Configurable variables (overridable on command line)
# ---------------------------------------------------------------------------
RELEASE    ?= bookworm
MIRROR     ?= http://deb.debian.org/debian
JOBS       ?= $(shell nproc)
TARGET     ?= rpi4
IMAGE_SIZE ?= 8G
KEEP_ROOTFS ?= 0
OS_VERSION ?= 0.1.0

# Paths
SCRIPT_DIR   := $(CURDIR)
BUILD_DIR    := $(SCRIPT_DIR)/build
INSTALLER_DIR := $(SCRIPT_DIR)/installer
OUTPUT_DIR   := $(BUILD_DIR)/output
DOCS_DIR     := $(SCRIPT_DIR)/docs

# Script paths
BUILD_ISO_SH    := $(BUILD_DIR)/build-iso.sh
BUILD_ARM_SH    := $(BUILD_DIR)/build-arm-image.sh
BUILD_ROOTFS_SH := $(BUILD_DIR)/rootfs/build-rootfs.sh
INSTALL_SH      := $(INSTALLER_DIR)/install.sh

# Output paths
ISO_OUTPUT  ?= $(OUTPUT_DIR)/opengame-os-$(shell date +%Y%m%d).iso
ARM_OUTPUT  ?= $(OUTPUT_DIR)/$(TARGET)-opengame-os-$(shell date +%Y%m%d).img

# ---------------------------------------------------------------------------
# Colours (only if stdout is a terminal)
# ---------------------------------------------------------------------------
ifeq ($(shell test -t 1 && echo yes),yes)
  BOLD  := \033[1m
  GREEN := \033[0;32m
  CYAN  := \033[0;36m
  RED   := \033[0;31m
  RESET := \033[0m
else
  BOLD := GREEN := CYAN := RED := RESET :=
endif

# ---------------------------------------------------------------------------
# Default target
# ---------------------------------------------------------------------------
.DEFAULT_GOAL := help

# ---------------------------------------------------------------------------
# Phony targets
# ---------------------------------------------------------------------------
.PHONY: all iso arm-image arm-image-all rootfs install \
        clean clean-rootfs clean-iso clean-arm \
        lint check-deps qemu-test help version

# ---------------------------------------------------------------------------
# Guard: must be root for build targets
# ---------------------------------------------------------------------------
define check-root
	@if [ "$(EUID)" != "0" ]; then \
	  echo -e "$(RED)Error: This target must be run as root (use sudo).$(RESET)"; \
	  exit 1; \
	fi
endef

# Guard: script must exist and be executable
define check-script
	@if [ ! -f "$(1)" ]; then \
	  echo -e "$(RED)Error: Script not found: $(1)$(RESET)"; \
	  exit 1; \
	fi; \
	chmod +x "$(1)"
endef

# ---------------------------------------------------------------------------
# help
# ---------------------------------------------------------------------------
help:
	@echo ""
	@echo -e "$(BOLD)OpenGame OS v$(OS_VERSION) — Build System$(RESET)"
	@echo ""
	@echo -e "$(BOLD)Usage:$(RESET)"
	@echo "  sudo make <target> [VARIABLE=value ...]"
	@echo ""
	@echo -e "$(BOLD)Build targets:$(RESET)"
	@echo "  iso              Build the x86_64 bootable hybrid ISO (BIOS + UEFI)"
	@echo "  arm-image        Build an ARM SD/eMMC image (see TARGET=)"
	@echo "  arm-image-all    Build images for all supported ARM targets"
	@echo "  rootfs           Build the base Debian rootfs (no ISO)"
	@echo ""
	@echo -e "$(BOLD)Installer:$(RESET)"
	@echo "  install          Run the interactive guided installer"
	@echo ""
	@echo -e "$(BOLD)Development:$(RESET)"
	@echo "  lint             Run shellcheck on all scripts"
	@echo "  check-deps       Verify build tools are installed"
	@echo "  qemu-test        Boot the latest built ISO in QEMU/KVM"
	@echo "  qemu-test-arm    Boot the latest ARM image in QEMU (aarch64)"
	@echo ""
	@echo -e "$(BOLD)Cleanup:$(RESET)"
	@echo "  clean            Remove all build outputs"
	@echo "  clean-rootfs     Remove only the rootfs"
	@echo "  clean-iso        Remove only the ISO and ISO staging"
	@echo "  clean-arm        Remove only ARM images"
	@echo ""
	@echo -e "$(BOLD)Variables:$(RESET)"
	@echo "  RELEASE=$(RELEASE)        Debian release codename"
	@echo "  MIRROR=$(MIRROR)"
	@echo "  JOBS=$(JOBS)                  Parallel jobs"
	@echo "  TARGET=$(TARGET)            ARM board target"
	@echo "  IMAGE_SIZE=$(IMAGE_SIZE)       ARM image size"
	@echo "  KEEP_ROOTFS=$(KEEP_ROOTFS)     Keep rootfs after ISO build"
	@echo ""
	@echo -e "$(BOLD)ARM targets available:$(RESET)"
	@echo "  rpi4       Raspberry Pi 4 (BCM2711)"
	@echo "  rpi3       Raspberry Pi 3B/3B+ (BCM2837)"
	@echo "  pinebook   Pinebook Pro (RK3399)"
	@echo "  rock64     ROCK64 / ROCKPro64 (RK3328/RK3399)"
	@echo "  odroid-n2  ODROID-N2+ (S922X)"
	@echo "  generic    Generic AArch64 UEFI"
	@echo ""
	@echo -e "$(BOLD)Examples:$(RESET)"
	@echo "  sudo make iso"
	@echo "  sudo make iso MIRROR=http://ftp.us.debian.org/debian JOBS=8"
	@echo "  sudo make arm-image TARGET=pinebook IMAGE_SIZE=16G"
	@echo "  sudo make clean && sudo make iso"
	@echo ""

# ---------------------------------------------------------------------------
# version
# ---------------------------------------------------------------------------
version:
	@echo "OpenGame OS v$(OS_VERSION)"
	@echo "Build system: GNU Make $(MAKE_VERSION)"
	@echo "Host OS: $(shell uname -srm)"

# ---------------------------------------------------------------------------
# check-deps
# ---------------------------------------------------------------------------
check-deps:
	@echo -e "$(CYAN)Checking build dependencies...$(RESET)"
	@MISSING=""; \
	for tool in debootstrap xorriso grub-mkstandalone mksquashfs \
	            mkdosfs mtools wget curl sgdisk fdisk parted \
	            qemu-aarch64-static shellcheck; do \
	  if ! command -v "$$tool" &>/dev/null; then \
	    MISSING="$$MISSING $$tool"; \
	  fi; \
	done; \
	if [ -n "$$MISSING" ]; then \
	  echo -e "$(RED)Missing tools:$$MISSING$(RESET)"; \
	  echo ""; \
	  echo "Install with:"; \
	  echo "  sudo apt-get install debootstrap xorriso grub-pc-bin grub-efi-amd64-bin \\"; \
	  echo "    grub-common mtools squashfs-tools dosfstools gdisk parted \\"; \
	  echo "    qemu-user-static binfmt-support wget curl shellcheck"; \
	  exit 1; \
	else \
	  echo -e "$(GREEN)All required tools are present.$(RESET)"; \
	fi

# ---------------------------------------------------------------------------
# lint — shellcheck all scripts
# ---------------------------------------------------------------------------
lint:
	@echo -e "$(CYAN)Running shellcheck...$(RESET)"
	@FAILED=0; \
	SCRIPTS="$(BUILD_ISO_SH) \
	         $(BUILD_ARM_SH) \
	         $(BUILD_ROOTFS_SH) \
	         $(INSTALL_SH) \
	         $(INSTALLER_DIR)/partitions/gpt-layout.sh \
	         $(INSTALLER_DIR)/partitions/mbr-layout.sh"; \
	for script in $$SCRIPTS; do \
	  if [ -f "$$script" ]; then \
	    echo -n "  Checking $$script ... "; \
	    if shellcheck -S warning "$$script"; then \
	      echo -e "$(GREEN)OK$(RESET)"; \
	    else \
	      echo -e "$(RED)FAILED$(RESET)"; \
	      FAILED=1; \
	    fi; \
	  else \
	    echo -e "$(RED)  NOT FOUND: $$script$(RESET)"; \
	    FAILED=1; \
	  fi; \
	done; \
	if [ "$$FAILED" = "1" ]; then \
	  echo -e "\n$(RED)Lint failed.$(RESET)"; \
	  exit 1; \
	else \
	  echo -e "\n$(GREEN)All scripts passed shellcheck.$(RESET)"; \
	fi

# ---------------------------------------------------------------------------
# rootfs
# ---------------------------------------------------------------------------
rootfs: check-deps
	$(call check-root)
	$(call check-script,$(BUILD_ROOTFS_SH))
	@echo -e "$(CYAN)Building OpenGame OS rootfs...$(RESET)"
	@mkdir -p "$(OUTPUT_DIR)"
	@TARBALL_FLAG=""; \
	[ "$(KEEP_ROOTFS)" = "1" ] && TARBALL_FLAG="--tarball"; \
	bash "$(BUILD_ROOTFS_SH)" \
	  --output "$(OUTPUT_DIR)/rootfs" \
	  --release "$(RELEASE)" \
	  --mirror  "$(MIRROR)" \
	  $${TARBALL_FLAG}
	@echo -e "$(GREEN)Rootfs build complete.$(RESET)"

# ---------------------------------------------------------------------------
# iso
# ---------------------------------------------------------------------------
iso: check-deps
	$(call check-root)
	$(call check-script,$(BUILD_ISO_SH))
	@echo -e "$(CYAN)Building OpenGame OS ISO (x86_64)...$(RESET)"
	@mkdir -p "$(OUTPUT_DIR)"
	@KEEP_FLAG=""; \
	[ "$(KEEP_ROOTFS)" = "1" ] && KEEP_FLAG="--keep-rootfs"; \
	bash "$(BUILD_ISO_SH)" \
	  --release "$(RELEASE)" \
	  --mirror  "$(MIRROR)" \
	  --output  "$(ISO_OUTPUT)" \
	  --jobs    "$(JOBS)" \
	  $${KEEP_FLAG}
	@echo -e "$(GREEN)ISO build complete: $(ISO_OUTPUT)$(RESET)"

# ---------------------------------------------------------------------------
# arm-image
# ---------------------------------------------------------------------------
arm-image: check-deps
	$(call check-root)
	$(call check-script,$(BUILD_ARM_SH))
	@echo -e "$(CYAN)Building OpenGame OS ARM image for target: $(TARGET)$(RESET)"
	@mkdir -p "$(OUTPUT_DIR)"
	@bash "$(BUILD_ARM_SH)" \
	  --target    "$(TARGET)" \
	  --size      "$(IMAGE_SIZE)" \
	  --release   "$(RELEASE)" \
	  --mirror    "$(MIRROR)" \
	  --output    "$(ARM_OUTPUT)" \
	  --jobs      "$(JOBS)"
	@echo -e "$(GREEN)ARM image build complete: $(ARM_OUTPUT)$(RESET)"

# ---------------------------------------------------------------------------
# arm-image-all — build all supported ARM targets
# ---------------------------------------------------------------------------
ARM_TARGETS := rpi4 rpi3 pinebook rock64 odroid-n2

arm-image-all:
	@echo -e "$(CYAN)Building ARM images for all targets: $(ARM_TARGETS)$(RESET)"
	@for t in $(ARM_TARGETS); do \
	  echo -e "\n$(BOLD)==> Building $$t...$(RESET)"; \
	  $(MAKE) arm-image TARGET=$$t IMAGE_SIZE=$(IMAGE_SIZE) \
	    RELEASE=$(RELEASE) MIRROR=$(MIRROR) JOBS=$(JOBS) || { \
	    echo -e "$(RED)Failed to build $$t$(RESET)"; \
	    exit 1; \
	  }; \
	done
	@echo -e "$(GREEN)All ARM images built.$(RESET)"

# ---------------------------------------------------------------------------
# install — run the interactive installer
# ---------------------------------------------------------------------------
install:
	$(call check-root)
	$(call check-script,$(INSTALL_SH))
	@echo -e "$(CYAN)Starting OpenGame OS installer...$(RESET)"
	@bash "$(INSTALL_SH)"

# ---------------------------------------------------------------------------
# qemu-test — boot latest ISO in QEMU/KVM
# ---------------------------------------------------------------------------
qemu-test:
	@echo -e "$(CYAN)Looking for latest ISO...$(RESET)"
	@LATEST_ISO=$$(ls -t "$(OUTPUT_DIR)"/opengame-os-*.iso 2>/dev/null | head -1); \
	if [ -z "$$LATEST_ISO" ]; then \
	  echo -e "$(RED)No ISO found in $(OUTPUT_DIR). Run 'sudo make iso' first.$(RESET)"; \
	  exit 1; \
	fi; \
	echo -e "$(CYAN)Booting: $$LATEST_ISO$(RESET)"; \
	OVMF_CODE="/usr/share/OVMF/OVMF_CODE.fd"; \
	OVMF_VARS="/tmp/opengame-ovmf-vars.fd"; \
	if [ ! -f "$$OVMF_CODE" ]; then \
	  echo -e "$(RED)OVMF not found. Install: sudo apt-get install ovmf$(RESET)"; \
	  exit 1; \
	fi; \
	[ -f "$$OVMF_VARS" ] || cp /usr/share/OVMF/OVMF_VARS.fd "$$OVMF_VARS"; \
	qemu-system-x86_64 \
	  -enable-kvm \
	  -m 4G \
	  -smp 4 \
	  -drive if=pflash,format=raw,readonly=on,file="$$OVMF_CODE" \
	  -drive if=pflash,format=raw,file="$$OVMF_VARS" \
	  -cdrom "$$LATEST_ISO" \
	  -boot d \
	  -vga virtio \
	  -display sdl,gl=on \
	  -device intel-hda \
	  -device hda-duplex \
	  -usb \
	  -device usb-tablet \
	  -netdev user,id=net0 \
	  -device virtio-net-pci,netdev=net0

# ---------------------------------------------------------------------------
# qemu-test-arm — boot latest ARM image in QEMU aarch64
# ---------------------------------------------------------------------------
qemu-test-arm:
	@echo -e "$(CYAN)Looking for latest ARM image ($(TARGET))...$(RESET)"
	@LATEST_IMG=$$(ls -t "$(OUTPUT_DIR)"/$(TARGET)-opengame-os-*.img 2>/dev/null | head -1); \
	if [ -z "$$LATEST_IMG" ]; then \
	  echo -e "$(RED)No ARM image found for $(TARGET). Run 'sudo make arm-image TARGET=$(TARGET)' first.$(RESET)"; \
	  exit 1; \
	fi; \
	EFI_FD="/usr/share/qemu-efi-aarch64/QEMU_EFI.fd"; \
	if [ ! -f "$$EFI_FD" ]; then \
	  echo -e "$(RED)QEMU EFI firmware not found. Install: sudo apt-get install qemu-efi-aarch64$(RESET)"; \
	  exit 1; \
	fi; \
	echo -e "$(CYAN)Booting: $$LATEST_IMG$(RESET)"; \
	qemu-system-aarch64 \
	  -M virt \
	  -cpu cortex-a57 \
	  -m 2G \
	  -smp 4 \
	  -bios "$$EFI_FD" \
	  -drive if=virtio,file="$$LATEST_IMG",format=raw \
	  -device virtio-gpu-pci \
	  -display sdl \
	  -device intel-hda \
	  -device hda-duplex \
	  -netdev user,id=net0 \
	  -device virtio-net-pci,netdev=net0 \
	  -serial stdio

# ---------------------------------------------------------------------------
# checksums — verify output checksums
# ---------------------------------------------------------------------------
checksums:
	@echo -e "$(CYAN)Verifying checksums in $(OUTPUT_DIR)...$(RESET)"
	@find "$(OUTPUT_DIR)" -name "*.sha256" | while read -r f; do \
	  echo -n "  Checking $$f ... "; \
	  (cd "$$(dirname $$f)" && sha256sum -c "$$(basename $$f)") && \
	    echo -e "$(GREEN)OK$(RESET)" || \
	    echo -e "$(RED)FAILED$(RESET)"; \
	done

# ---------------------------------------------------------------------------
# clean targets
# ---------------------------------------------------------------------------
clean-rootfs:
	$(call check-root)
	@echo -e "$(CYAN)Removing rootfs...$(RESET)"
	@if [ -d "$(OUTPUT_DIR)/rootfs" ]; then \
	  rm -rf "$(OUTPUT_DIR)/rootfs"; \
	  echo -e "$(GREEN)Rootfs removed.$(RESET)"; \
	else \
	  echo "No rootfs found."; \
	fi
	@if [ -d "$(OUTPUT_DIR)/arm-rootfs-$(TARGET)" ]; then \
	  rm -rf "$(OUTPUT_DIR)/arm-rootfs-$(TARGET)"; \
	fi

clean-iso:
	@echo -e "$(CYAN)Removing ISO and ISO staging...$(RESET)"
	@rm -rf "$(OUTPUT_DIR)/iso-staging" \
	        "$(OUTPUT_DIR)/efi-staging" \
	        "$(OUTPUT_DIR)/efi-mnt" \
	        "$(OUTPUT_DIR)"/*.iso \
	        "$(OUTPUT_DIR)"/*.sha256 \
	        "$(OUTPUT_DIR)/core.img" \
	        "$(OUTPUT_DIR)/efiboot.img"
	@echo -e "$(GREEN)ISO artifacts removed.$(RESET)"

clean-arm:
	@echo -e "$(CYAN)Removing ARM images...$(RESET)"
	@rm -f "$(OUTPUT_DIR)"/*.img \
	       "$(OUTPUT_DIR)"/*.img.xz
	@echo -e "$(GREEN)ARM images removed.$(RESET)"

clean:
	$(call check-root)
	@echo -e "$(CYAN)Cleaning all build outputs...$(RESET)"
	@rm -rf "$(OUTPUT_DIR)"
	@echo -e "$(GREEN)Build directory cleaned: $(OUTPUT_DIR)$(RESET)"

# ---------------------------------------------------------------------------
# all — build both ISO and all ARM images
# ---------------------------------------------------------------------------
all: iso arm-image-all
	@echo -e "$(GREEN)All targets built successfully.$(RESET)"
