#!/usr/bin/env python3
# =============================================================================
#  OpenGame OS — Graphical Installer
#  File: /opt/ogos-installer/graphical-installer.py
#
#  A Pygame-based installer that guides the user through:
#    Page 1 — Welcome & system requirements check
#    Page 2 — Disk selection with erasure warning
#    Page 3 — User account & locale setup
#    Page 4 — Installation progress (background thread)
#    Page 5 — Done / reboot
#
#  Launched from:
#    • GRUB "Install OpenGame OS to Disk" entry  (ogos-installer flag)
#    • Launcher home screen "Install to Disk" button  (live mode only)
#
#  Dependencies:
#    apt install python3-pygame  (or: pip install pygame)
#    Runtime tools: sgdisk, mkfs.ext4, mkswap, mount, unsquashfs / rsync,
#                   grub-install, arch-chroot / chroot
# =============================================================================

from __future__ import annotations

import json
import logging
import math
import os
import re
import subprocess
import sys
import threading
import time
from typing import Optional

import pygame
from pygame.locals import (
    K_BACKSPACE,
    K_DOWN,
    K_ESCAPE,
    K_F4,
    K_RETURN,
    K_TAB,
    K_UP,
    KEYDOWN,
    KMOD_SHIFT,
    MOUSEBUTTONDOWN,
    MOUSEMOTION,
    QUIT,
)

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    handlers=[
        logging.StreamHandler(sys.stderr),
        logging.FileHandler("/tmp/ogos-installer.log", mode="w"),
    ],
)
log = logging.getLogger("ogos.installer")

# ---------------------------------------------------------------------------
# Colour palette — identical to the launcher's PALETTE in main.py
# ---------------------------------------------------------------------------
PALETTE = {
    "bg": (10, 10, 20),
    "accent": (99, 102, 241),  # indigo-500
    "accent_dim": (55, 57, 135),
    "text": (240, 240, 255),
    "text_dim": (140, 140, 160),
    "success": (34, 197, 94),
    "warning": (234, 179, 8),
    "danger": (239, 68, 68),
    "card_bg": (22, 22, 38),
    "card_hover": (32, 32, 54),
    "overlay_bg": (5, 5, 15),
}

# ---------------------------------------------------------------------------
# Display / layout
# ---------------------------------------------------------------------------
TARGET_W, TARGET_H = 1280, 800
FPS = 60

PAGE_WELCOME = 1
PAGE_DISK = 2
PAGE_USER = 3
PAGE_PROGRESS = 4
PAGE_DONE = 5

# Common timezones shown in the picker
COMMON_TIMEZONES = [
    "UTC",
    "America/New_York",
    "America/Chicago",
    "America/Denver",
    "America/Los_Angeles",
    "America/Sao_Paulo",
    "Europe/London",
    "Europe/Paris",
    "Europe/Berlin",
    "Europe/Moscow",
    "Asia/Dubai",
    "Asia/Kolkata",
    "Asia/Shanghai",
    "Asia/Tokyo",
    "Asia/Singapore",
    "Australia/Sydney",
    "Pacific/Auckland",
]

# Installation steps shown on Page 4
INSTALL_STEPS = [
    "Partitioning disk",
    "Formatting EFI partition",
    "Formatting swap partition",
    "Formatting root partition",
    "Mounting target filesystem",
    "Copying system files",
    "Installing bootloader",
    "Configuring hostname",
    "Creating user account",
    "Writing /etc/fstab",
    "Generating initramfs",
    "Finalising installation",
]


# =============================================================================
# Helper: run a subprocess and stream output to a log list
# =============================================================================
def run_cmd(
    args: list[str],
    log_lines: list[str],
    check: bool = True,
    **kwargs,
) -> subprocess.CompletedProcess:
    """Run *args* and append each stdout/stderr line to *log_lines*."""
    log.info("CMD: %s", " ".join(str(a) for a in args))
    log_lines.append("$ " + " ".join(str(a) for a in args))
    try:
        result = subprocess.run(
            args,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            check=False,
            **kwargs,
        )
        for line in result.stdout.splitlines():
            log_lines.append(line)
            log.debug("  %s", line)
        if check and result.returncode != 0:
            msg = f"Command failed (exit {result.returncode}): {' '.join(str(a) for a in args)}"
            log_lines.append("ERROR: " + msg)
            raise RuntimeError(msg)
        return result
    except FileNotFoundError:
        msg = f"Command not found: {args[0]}"
        log_lines.append("ERROR: " + msg)
        raise RuntimeError(msg)


# =============================================================================
# Font loader
# =============================================================================
def load_fonts() -> dict:
    """Return a dict of pygame Font objects matching the launcher's font sizes."""
    pygame.font.init()
    # Try to find a system font that supports Unicode.
    candidates = [
        "dejavusans",
        "liberationsans",
        "notosans",
        "ubuntu",
        "freesans",
        "arial",
    ]
    font_name = None
    for c in candidates:
        if pygame.font.match_font(c):
            font_name = c
            break

    def f(size: int) -> pygame.font.Font:
        if font_name:
            return pygame.font.SysFont(font_name, size)
        return pygame.font.Font(None, size)

    return {
        "title": f(52),
        "heading": f(34),
        "body": f(22),
        "small": f(18),
        "tiny": f(15),
    }


# =============================================================================
# UI Widgets
# =============================================================================


class Button:
    """A simple rounded-rectangle button."""

    def __init__(
        self,
        rect: pygame.Rect,
        label: str,
        color,
        text_color,
        font: pygame.font.Font,
        disabled: bool = False,
        border_radius: int = 10,
    ):
        self.rect = rect
        self.label = label
        self.color = color
        self.text_color = text_color
        self.font = font
        self.disabled = disabled
        self.border_radius = border_radius
        self._hover = False

    def draw(self, surface: pygame.Surface):
        col = self.color
        if self.disabled:
            col = tuple(max(0, c - 60) for c in col[:3])
        elif self._hover:
            col = tuple(min(255, c + 30) for c in col[:3])
        pygame.draw.rect(surface, col, self.rect, border_radius=self.border_radius)
        txt = self.font.render(self.label, True, self.text_color)
        surface.blit(txt, txt.get_rect(center=self.rect.center))

    def handle_motion(self, x: int, y: int):
        self._hover = self.rect.collidepoint(x, y) and not self.disabled

    def handle_click(self, x: int, y: int) -> bool:
        return (not self.disabled) and self.rect.collidepoint(x, y)


class TextInput:
    """Single-line text input field."""

    def __init__(
        self,
        rect: pygame.Rect,
        placeholder: str,
        font: pygame.font.Font,
        palette: dict,
        masked: bool = False,
        max_len: int = 64,
    ):
        self.rect = rect
        self.placeholder = placeholder
        self.font = font
        self.P = palette
        self.masked = masked
        self.max_len = max_len
        self.text = ""
        self.active = False
        self._cursor_visible = True
        self._cursor_timer = 0.0

    def handle_keydown(self, event: pygame.event.Event) -> bool:
        """Process a KEYDOWN event. Returns True if consumed."""
        if not self.active:
            return False
        if event.key == K_BACKSPACE:
            self.text = self.text[:-1]
        elif event.key in (K_RETURN, K_TAB, K_ESCAPE):
            self.active = False
        elif event.unicode and event.unicode.isprintable():
            if len(self.text) < self.max_len:
                self.text += event.unicode
        return True

    def handle_click(self, x: int, y: int) -> bool:
        self.active = self.rect.collidepoint(x, y)
        return self.active

    def update(self, dt: float):
        if self.active:
            self._cursor_timer += dt
            if self._cursor_timer >= 0.5:
                self._cursor_timer = 0.0
                self._cursor_visible = not self._cursor_visible

    def draw(self, surface: pygame.Surface, label: str = ""):
        # Draw label above the box
        if label:
            lbl = self.font.render(label, True, self.P["text_dim"])
            surface.blit(lbl, (self.rect.x, self.rect.y - lbl.get_height() - 4))

        # Box background
        bg_col = self.P["card_hover"] if self.active else self.P["card_bg"]
        pygame.draw.rect(surface, bg_col, self.rect, border_radius=8)
        border_col = self.P["accent"] if self.active else self.P["accent_dim"]
        pygame.draw.rect(surface, border_col, self.rect, width=2, border_radius=8)

        # Text content
        display = ("•" * len(self.text)) if self.masked else self.text
        if display:
            txt_surf = self.font.render(display, True, self.P["text"])
        else:
            txt_surf = self.font.render(self.placeholder, True, self.P["text_dim"])
        x_off = self.rect.x + 12
        y_off = self.rect.y + (self.rect.height - txt_surf.get_height()) // 2
        surface.blit(txt_surf, (x_off, y_off))

        # Cursor
        if self.active and self._cursor_visible and display:
            cur_x = x_off + txt_surf.get_width() + 2
            pygame.draw.line(
                surface,
                self.P["text"],
                (cur_x, y_off + 2),
                (cur_x, y_off + txt_surf.get_height() - 2),
                2,
            )


class Checkbox:
    """A simple tick-box widget."""

    def __init__(
        self, rect: pygame.Rect, label: str, font: pygame.font.Font, palette: dict
    ):
        self.rect = rect  # The box itself (square)
        self.label = label
        self.font = font
        self.P = palette
        self.checked = False
        self._hover = False

    def handle_motion(self, x: int, y: int):
        full = pygame.Rect(
            self.rect.x, self.rect.y, self.rect.width + 600, self.rect.height
        )
        self._hover = full.collidepoint(x, y)

    def handle_click(self, x: int, y: int) -> bool:
        full = pygame.Rect(
            self.rect.x, self.rect.y, self.rect.width + 600, self.rect.height
        )
        if full.collidepoint(x, y):
            self.checked = not self.checked
            return True
        return False

    def draw(self, surface: pygame.Surface):
        box_col = self.P["accent"] if self.checked else self.P["card_bg"]
        pygame.draw.rect(surface, box_col, self.rect, border_radius=4)
        border_col = (
            self.P["accent"] if (self.checked or self._hover) else self.P["accent_dim"]
        )
        pygame.draw.rect(surface, border_col, self.rect, width=2, border_radius=4)
        if self.checked:
            chk = self.font.render("✓", True, self.P["bg"])
            surface.blit(chk, chk.get_rect(center=self.rect.center))
        lbl = self.font.render(self.label, True, self.P["text"])
        surface.blit(
            lbl, (self.rect.right + 12, self.rect.centery - lbl.get_height() // 2)
        )


# =============================================================================
# Disk listing
# =============================================================================


def list_disks() -> list[dict]:
    """
    Return a list of block devices using lsblk.
    Each entry: {"name": "sda", "path": "/dev/sda", "size": "500G",
                 "model": "Samsung SSD 870", "type": "disk", "mounted": False}
    """
    try:
        result = subprocess.run(
            ["lsblk", "-J", "-o", "NAME,SIZE,TYPE,MODEL,MOUNTPOINT"],
            capture_output=True,
            text=True,
            check=True,
        )
        data = json.loads(result.stdout)
        disks = []
        for dev in data.get("blockdevices", []):
            if dev.get("type") != "disk":
                continue
            # Check if any child partition is mounted
            mounted = False
            for child in dev.get("children", []):
                if child.get("mountpoint"):
                    mounted = True
                    break
            disks.append(
                {
                    "name": dev.get("name", ""),
                    "path": "/dev/" + dev.get("name", ""),
                    "size": dev.get("size", "?"),
                    "model": (dev.get("model") or "Unknown model").strip(),
                    "type": dev.get("type", "disk"),
                    "mounted": mounted,
                }
            )
        return disks
    except Exception as exc:
        log.error("lsblk failed: %s", exc)
        return []


# =============================================================================
# System requirements check
# =============================================================================


def check_requirements() -> list[tuple[str, bool, str]]:
    """
    Returns a list of (label, passed, detail) tuples.
    """
    checks = []

    # RAM >= 2 GB
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    kb = int(line.split()[1])
                    gb = kb / 1024 / 1024
                    ok = gb >= 1.8  # allow slight under-reporting
                    checks.append(
                        (
                            "RAM (need 2 GB+)",
                            ok,
                            f"{gb:.1f} GB detected",
                        )
                    )
                    break
    except Exception:
        checks.append(("RAM (need 2 GB+)", False, "Could not read /proc/meminfo"))

    # Disk >= 20 GB (we check if ANY non-USB disk with >=20 GB exists)
    disks = list_disks()
    big_disk = any(
        _parse_size_gb(d["size"]) >= 18  # allow slight under-reporting
        for d in disks
    )
    checks.append(
        (
            "Disk (need 20 GB+)",
            big_disk,
            f"{len(disks)} disk(s) found" if disks else "No disks detected",
        )
    )

    # UEFI boot mode
    uefi = os.path.isdir("/sys/firmware/efi")
    checks.append(
        (
            "UEFI firmware",
            uefi,
            "UEFI detected" if uefi else "Legacy BIOS (GRUB will use MBR mode)",
        )
    )

    # Running as root
    root = os.geteuid() == 0
    checks.append(
        (
            "Running as root",
            root,
            "OK" if root else "Please run with sudo",
        )
    )

    return checks


def _parse_size_gb(size_str: str) -> float:
    """Parse '500G', '1T', '256M' etc. into a float GB value."""
    size_str = size_str.strip().upper()
    match = re.match(r"^([\d.]+)\s*([KMGT]?)$", size_str)
    if not match:
        return 0.0
    val = float(match.group(1))
    unit = match.group(2)
    mult = {"K": 1 / 1024 / 1024, "M": 1 / 1024, "G": 1.0, "T": 1024.0}.get(unit, 1.0)
    return val * mult


# =============================================================================
# Installation worker (background thread)
# =============================================================================


class InstallWorker(threading.Thread):
    """
    Runs the full installation in a background thread so the UI stays
    responsive during the long copy step.

    Progress is communicated via:
      self.progress   — float 0.0–1.0
      self.step_label — human-readable current step
      self.log_lines  — list of output lines (last 200 kept)
      self.done       — True when finished (success or failure)
      self.success    — True only if no errors
      self.error_msg  — set to an error string on failure
    """

    def __init__(
        self,
        disk: str,
        username: str,
        password: str,
        hostname: str,
        timezone: str,
        squashfs_path: str,
    ):
        super().__init__(daemon=True)
        self.disk = disk
        self.username = username
        self.password = password
        self.hostname = hostname
        self.timezone = timezone
        self.squashfs_path = squashfs_path

        self.progress = 0.0
        self.step_label = "Waiting…"
        self.log_lines: list[str] = []
        self.done = False
        self.success = False
        self.error_msg = ""

    # ------------------------------------------------------------------
    # Internal helpers
    # ------------------------------------------------------------------
    def _step(self, label: str, progress: float):
        self.step_label = label
        self.progress = progress
        log.info("STEP [%.0f%%] %s", progress * 100, label)

    def _run(self, args: list[str], check: bool = True, **kw):
        run_cmd(args, self.log_lines, check=check, **kw)
        # Trim log to last 200 lines
        if len(self.log_lines) > 200:
            self.log_lines = self.log_lines[-200:]

    def _write_file(self, path: str, content: str):
        self.log_lines.append(f"WRITE {path}")
        with open(path, "w") as fh:
            fh.write(content)

    # ------------------------------------------------------------------
    # Main installation sequence
    # ------------------------------------------------------------------
    def run(self):
        try:
            self._install()
            self.success = True
            self.step_label = "Installation complete!"
            self.progress = 1.0
        except Exception as exc:
            log.exception("Installation failed")
            self.success = False
            self.error_msg = str(exc)
            self.step_label = f"ERROR: {exc}"
        finally:
            self.done = True

    def _install(self):
        disk = self.disk
        uefi = os.path.isdir("/sys/firmware/efi")

        # Derive partition names (NVMe uses 'p' separator)
        def part(n: int) -> str:
            if "nvme" in disk or "mmcblk" in disk:
                return f"{disk}p{n}"
            return f"{disk}{n}"

        efi_part = part(1)  # 512 MB EFI (UEFI) or /boot (BIOS)
        swap_part = part(2)  # 4 GB swap
        root_part = part(3)  # remainder → root

        # ── Step 1: Partition ────────────────────────────────────────────
        self._step("Partitioning disk", 0.02)
        if uefi:
            self._run(
                [
                    "sgdisk",
                    "-Z",
                    disk,  # Zap all existing data
                    "-n",
                    "1:0:+512M",
                    "-t",
                    "1:ef00",  # EFI System Partition
                    "-n",
                    "2:0:+4G",
                    "-t",
                    "2:8200",  # Linux swap
                    "-n",
                    "3:0:0",
                    "-t",
                    "3:8300",  # Linux root (rest of disk)
                    disk,
                ]
            )
        else:
            # BIOS/MBR layout with a dedicated /boot partition
            self._run(
                [
                    "sgdisk",
                    "-Z",
                    disk,
                    "-n",
                    "1:0:+512M",
                    "-t",
                    "1:8300",  # /boot (ext4)
                    "-n",
                    "2:0:+4G",
                    "-t",
                    "2:8200",  # swap
                    "-n",
                    "3:0:0",
                    "-t",
                    "3:8300",  # root
                    disk,
                ]
            )
            # Set boot flag for MBR compatibility
            self._run(["parted", "-s", disk, "set", "1", "boot", "on"], check=False)

        # Wait for the kernel to re-read the partition table
        self._run(["partprobe", disk], check=False)
        time.sleep(1)

        # ── Step 2: Format EFI / boot ────────────────────────────────────
        self._step("Formatting EFI partition (FAT32)", 0.10)
        if uefi:
            self._run(["mkfs.fat", "-F32", "-n", "EFI", efi_part])
        else:
            self._run(["mkfs.ext4", "-L", "boot", "-F", efi_part])

        # ── Step 3: Format swap ──────────────────────────────────────────
        self._step("Formatting swap partition", 0.15)
        self._run(["mkswap", "-L", "swap", swap_part])
        self._run(["swapon", swap_part], check=False)

        # ── Step 4: Format root ──────────────────────────────────────────
        self._step("Formatting root partition (ext4)", 0.20)
        self._run(["mkfs.ext4", "-L", "ogos-root", "-F", root_part])

        # ── Step 5: Mount target ─────────────────────────────────────────
        self._step("Mounting target filesystem", 0.25)
        os.makedirs("/target", exist_ok=True)
        self._run(["mount", root_part, "/target"])

        if uefi:
            os.makedirs("/target/boot/efi", exist_ok=True)
            self._run(["mount", efi_part, "/target/boot/efi"])
        else:
            os.makedirs("/target/boot", exist_ok=True)
            self._run(["mount", efi_part, "/target/boot"])

        # ── Step 6: Copy system files ────────────────────────────────────
        self._step("Copying system files (this may take a while…)", 0.30)

        if os.path.isfile(self.squashfs_path):
            # Primary method: unsquashfs extracts directly to /target
            self._run(
                [
                    "unsquashfs",
                    "-f",  # force (overwrite if exists)
                    "-d",
                    "/target",  # destination
                    self.squashfs_path,
                ]
            )
        else:
            # Fallback: rsync from the live root filesystem
            log.warning("squashfs not found, falling back to rsync")
            self.log_lines.append("WARNING: squashfs not found — using rsync fallback")
            self._run(
                [
                    "rsync",
                    "-aAX",
                    "--info=progress2",
                    "--exclude=/proc/*",
                    "--exclude=/sys/*",
                    "--exclude=/tmp/*",
                    "--exclude=/run/*",
                    "--exclude=/dev/*",
                    "--exclude=/media/*",
                    "--exclude=/mnt/*",
                    "--exclude=/target",
                    "/",
                    "/target/",
                ]
            )

        self._step("System files copied", 0.70)

        # ── Step 7: Bind-mount virtual filesystems for chroot ────────────
        self._step("Preparing chroot environment", 0.72)
        for bind in ("/dev", "/dev/pts", "/proc", "/sys", "/run"):
            tgt = "/target" + bind
            os.makedirs(tgt, exist_ok=True)
            self._run(["mount", "--bind", bind, tgt], check=False)

        # ── Step 8: Install bootloader ───────────────────────────────────
        self._step("Installing GRUB bootloader", 0.75)
        if uefi:
            self._run(
                [
                    "grub-install",
                    "--target=x86_64-efi",
                    "--efi-directory=/target/boot/efi",
                    "--boot-directory=/target/boot",
                    "--bootloader-id=OpenGameOS",
                    "--recheck",
                    disk,
                ]
            )
        else:
            self._run(
                [
                    "grub-install",
                    "--target=i386-pc",
                    "--boot-directory=/target/boot",
                    "--recheck",
                    disk,
                ]
            )

        # Generate grub.cfg inside the chroot
        self._run(
            [
                "chroot",
                "/target",
                "grub-mkconfig",
                "-o",
                "/boot/grub/grub.cfg",
            ],
            check=False,
        )

        # ── Step 9: Configure hostname ───────────────────────────────────
        self._step("Configuring hostname", 0.80)
        self._write_file("/target/etc/hostname", self.hostname + "\n")
        hosts_content = (
            f"127.0.0.1   localhost\n"
            f"127.0.1.1   {self.hostname}\n"
            f"::1         localhost ip6-localhost ip6-loopback\n"
        )
        self._write_file("/target/etc/hosts", hosts_content)

        # ── Step 10: Create user account ─────────────────────────────────
        self._step("Creating user account", 0.83)
        # Create the user (ignore error if already exists from squashfs)
        self._run(
            [
                "chroot",
                "/target",
                "useradd",
                "-m",
                "-s",
                "/bin/bash",
                "-G",
                "sudo,audio,video,plugdev,netdev,games",
                self.username,
            ],
            check=False,
        )

        # Set password via chpasswd (handles special chars safely)
        chpasswd_input = f"{self.username}:{self.password}\nroot:{self.password}\n"
        try:
            subprocess.run(
                ["chroot", "/target", "chpasswd"],
                input=chpasswd_input,
                text=True,
                check=True,
                capture_output=True,
            )
            self.log_lines.append("Passwords set successfully.")
        except Exception as exc:
            self.log_lines.append(f"WARNING: chpasswd failed: {exc}")

        # ── Step 11: Write /etc/fstab ────────────────────────────────────
        self._step("Writing /etc/fstab", 0.87)
        root_uuid = self._get_uuid(root_part)
        swap_uuid = self._get_uuid(swap_part)
        efi_uuid = self._get_uuid(efi_part)

        if uefi:
            fstab = (
                f"# /etc/fstab — generated by OpenGame OS installer\n"
                f"UUID={root_uuid}  /           ext4  errors=remount-ro  0  1\n"
                f"UUID={efi_uuid}   /boot/efi   vfat  umask=0077          0  1\n"
                f"UUID={swap_uuid}  none        swap  sw                  0  0\n"
                f"tmpfs             /tmp        tmpfs defaults,nosuid,nodev 0 0\n"
            )
        else:
            fstab = (
                f"# /etc/fstab — generated by OpenGame OS installer\n"
                f"UUID={root_uuid}  /      ext4  errors=remount-ro  0  1\n"
                f"UUID={efi_uuid}   /boot  ext4  defaults            0  2\n"
                f"UUID={swap_uuid}  none   swap  sw                  0  0\n"
                f"tmpfs             /tmp   tmpfs defaults,nosuid,nodev 0 0\n"
            )
        self._write_file("/target/etc/fstab", fstab)

        # ── Step 12: Timezone & locale ───────────────────────────────────
        self._step("Configuring timezone and locale", 0.90)
        tz_path = f"/usr/share/zoneinfo/{self.timezone}"
        if os.path.exists(f"/target{tz_path}"):
            self._run(["ln", "-sf", tz_path, "/target/etc/localtime"])
        self._write_file("/target/etc/timezone", self.timezone + "\n")

        locale_path = "/target/etc/locale.gen"
        if os.path.exists(locale_path):
            try:
                with open(locale_path) as fh:
                    content = fh.read()
                content = content.replace("# en_US.UTF-8 UTF-8", "en_US.UTF-8 UTF-8")
                self._write_file(locale_path, content)
            except Exception:
                pass
        self._run(["chroot", "/target", "locale-gen"], check=False)

        # ── Step 13: Generate initramfs ──────────────────────────────────
        self._step("Generating initramfs", 0.93)
        self._run(
            [
                "chroot",
                "/target",
                "update-initramfs",
                "-u",
                "-k",
                "all",
            ],
            check=False,
        )

        # ── Cleanup: unmount ─────────────────────────────────────────────
        self._step("Unmounting and cleaning up", 0.97)
        for bind in reversed(["/dev/pts", "/dev", "/proc", "/sys", "/run"]):
            self._run(["umount", "-lf", f"/target{bind}"], check=False)

        if uefi:
            self._run(["umount", "/target/boot/efi"], check=False)
        else:
            self._run(["umount", "/target/boot"], check=False)
        self._run(["umount", "/target"], check=False)
        self._run(["swapoff", swap_part], check=False)

    def _get_uuid(self, partition: str) -> str:
        """Return the UUID of *partition*, or the device path as fallback."""
        try:
            result = subprocess.run(
                ["blkid", "-s", "UUID", "-o", "value", partition],
                capture_output=True,
                text=True,
                check=True,
            )
            uuid = result.stdout.strip()
            if uuid:
                return uuid
        except Exception:
            pass
        return partition  # fallback


# =============================================================================
# Page renderers
# =============================================================================


def _draw_bg(surface: pygame.Surface, P: dict):
    """Shared dark gradient background."""
    W, H = surface.get_size()
    surface.fill(P["bg"])
    # Subtle vertical gradient overlay
    grad = pygame.Surface((W, H), pygame.SRCALPHA)
    for y in range(0, H, 3):
        a = int(18 * y / H)
        pygame.draw.rect(
            grad, (P["accent"][0], P["accent"][1], P["accent"][2], a), (0, y, W, 3)
        )
    surface.blit(grad, (0, 0))


def _draw_header(
    surface: pygame.Surface, fonts: dict, P: dict, title: str, page: int, total: int = 5
):
    """Top bar with title and page indicator dots."""
    W = surface.get_width()
    bar = pygame.Surface((W, 80), pygame.SRCALPHA)
    bar.fill((8, 8, 18, 230))
    surface.blit(bar, (0, 0))

    # Title
    t = fonts["heading"].render(title, True, P["text"])
    surface.blit(t, (40, (80 - t.get_height()) // 2))

    # Page dots
    dot_r = 6
    dot_gap = 22
    total_w = (total - 1) * dot_gap + dot_r * 2
    ox = W - 40 - total_w
    oy = 40
    for i in range(1, total + 1):
        cx = ox + (i - 1) * dot_gap + dot_r
        if i < page:
            pygame.draw.circle(surface, P["success"], (cx, oy), dot_r)
        elif i == page:
            pygame.draw.circle(surface, P["accent"], (cx, oy), dot_r)
            pygame.draw.circle(surface, P["text"], (cx, oy), dot_r, 2)
        else:
            pygame.draw.circle(surface, P["card_bg"], (cx, oy), dot_r)
            pygame.draw.circle(surface, P["accent_dim"], (cx, oy), dot_r, 2)

    # Divider
    pygame.draw.line(surface, P["accent_dim"], (0, 79), (W, 79), 1)


# =============================================================================
# Main Installer class
# =============================================================================


class Installer:
    """
    Top-level Pygame installer application.
    Manages page transitions and input routing.
    """

    def __init__(self):
        pygame.init()
        info = pygame.display.Info()
        w = min(TARGET_W, info.current_w)
        h = min(TARGET_H, info.current_h)
        self.screen = pygame.display.set_mode(
            (w, h),
            pygame.RESIZABLE | pygame.SCALED,
        )
        pygame.display.set_caption("OpenGame OS Installer")
        self.clock = pygame.Clock()
        self.fonts = load_fonts()
        self.P = PALETTE

        self.page = PAGE_WELCOME
        self.running = True

        # Shared data filled in across pages
        self.selected_disk: Optional[dict] = None  # from Page 2
        self.username: str = ""  # from Page 3
        self.password: str = ""
        self.hostname: str = "opengameos"
        self.timezone: str = "UTC"

        # Worker (Page 4)
        self.worker: Optional[InstallWorker] = None

        # ── Page 1 state ──
        self._req_checks: list[tuple[str, bool, str]] = []
        self._req_loaded = False

        # ── Page 2 state ──
        self._disks: list[dict] = []
        self._disks_loaded = False
        self._disk_hover = -1
        self._disk_scroll = 0
        self._erase_cb: Optional[Checkbox] = None
        W, H = self.screen.get_size()
        self._erase_cb = Checkbox(
            pygame.Rect(40, H - 130, 24, 24),
            "I understand this will permanently erase ALL data on the selected disk.",
            self.fonts["small"],
            self.P,
        )

        # ── Page 3 state ──
        W, H = self.screen.get_size()
        field_w = 520
        cx = (W - field_w) // 2
        self._fields = {
            "username": TextInput(
                pygame.Rect(cx, 160, field_w, 46),
                "gamer",
                self.fonts["body"],
                self.P,
            ),
            "password": TextInput(
                pygame.Rect(cx, 260, field_w, 46),
                "Enter password",
                self.fonts["body"],
                self.P,
                masked=True,
            ),
            "confirm": TextInput(
                pygame.Rect(cx, 360, field_w, 46),
                "Re-enter password",
                self.fonts["body"],
                self.P,
                masked=True,
            ),
            "hostname": TextInput(
                pygame.Rect(cx, 460, field_w, 46),
                "opengameos",
                self.fonts["body"],
                self.P,
            ),
        }
        self._fields["hostname"].text = "opengameos"
        self._tz_open = False
        self._tz_hover = -1
        self._tz_index = 0  # selected index in COMMON_TIMEZONES

        # ── Buttons (shared) ──
        btn_w, btn_h = 160, 48
        self._btn_next = Button(
            pygame.Rect(W - btn_w - 40, H - btn_h - 20, btn_w, btn_h),
            "Next →",
            self.P["accent"],
            self.P["text"],
            self.fonts["body"],
        )
        self._btn_back = Button(
            pygame.Rect(40, H - btn_h - 20, btn_w, btn_h),
            "← Back",
            self.P["card_hover"],
            self.P["text_dim"],
            self.fonts["body"],
        )
        self._btn_reboot = Button(
            pygame.Rect(W // 2 - btn_w - 10, H - btn_h - 60, btn_w, btn_h),
            "Reboot Now",
            self.P["success"],
            self.P["bg"],
            self.fonts["body"],
        )
        self._btn_quit = Button(
            pygame.Rect(W // 2 + 10, H - btn_h - 60, btn_w, btn_h),
            "Close",
            self.P["card_hover"],
            self.P["text_dim"],
            self.fonts["body"],
        )

    # ------------------------------------------------------------------
    # Main loop
    # ------------------------------------------------------------------
    def run(self):
        while self.running:
            dt = self.clock.tick(FPS) / 1000.0
            self._handle_events()
            self._update(dt)
            self._draw()
            pygame.display.flip()
        pygame.quit()

    # ------------------------------------------------------------------
    # Event handling
    # ------------------------------------------------------------------
    def _handle_events(self):
        W, H = self.screen.get_size()
        for event in pygame.event.get():
            if event.type == QUIT:
                self.running = False

            elif event.type == KEYDOWN:
                if event.key == K_ESCAPE:
                    if self.page in (PAGE_WELCOME, PAGE_DISK, PAGE_USER):
                        self._go_back()
                elif event.key == K_F4:
                    self.running = False
                elif self.page == PAGE_USER:
                    # Consume keydown for text fields
                    consumed = False
                    for field in self._fields.values():
                        if field.handle_keydown(event):
                            consumed = True
                            break
                    if not consumed and event.key == K_RETURN:
                        self._go_next()
                elif event.key == K_RETURN:
                    self._go_next()

            elif event.type == MOUSEMOTION:
                x, y = event.pos
                self._btn_next.handle_motion(x, y)
                self._btn_back.handle_motion(x, y)
                if self.page == PAGE_DONE:
                    self._btn_reboot.handle_motion(x, y)
                    self._btn_quit.handle_motion(x, y)
                if self.page == PAGE_DISK and self._erase_cb:
                    self._erase_cb.handle_motion(x, y)
                    # Disk row hover
                    self._disk_hover = -1
                    for i, disk in enumerate(self._disks):
                        row_y = 130 + i * 80 - self._disk_scroll
                        row_r = pygame.Rect(40, row_y, W - 80, 70)
                        if row_r.collidepoint(x, y):
                            self._disk_hover = i

            elif event.type == MOUSEBUTTONDOWN:
                x, y = event.pos
                if event.button == 1:
                    self._handle_click(x, y)
                elif event.button == 4:
                    self._disk_scroll = max(0, self._disk_scroll - 30)
                elif event.button == 5:
                    self._disk_scroll += 30

    def _handle_click(self, x: int, y: int):
        W, H = self.screen.get_size()

        # Next / Back are always present (except Page 4 & 5)
        if self.page not in (PAGE_PROGRESS, PAGE_DONE):
            if self._btn_next.handle_click(x, y) and not self._btn_next.disabled:
                self._go_next()
                return
            if self.page > PAGE_WELCOME and self._btn_back.handle_click(x, y):
                self._go_back()
                return

        if self.page == PAGE_DISK:
            # Click disk row
            for i, disk in enumerate(self._disks):
                row_y = 130 + i * 80 - self._disk_scroll
                row_r = pygame.Rect(40, row_y, W - 80, 70)
                if row_r.collidepoint(x, y):
                    self.selected_disk = disk
            # Checkbox
            if self._erase_cb:
                self._erase_cb.handle_click(x, y)

        elif self.page == PAGE_USER:
            for field in self._fields.values():
                field.handle_click(x, y)
            # Timezone dropdown toggle
            tz_box = pygame.Rect(40 + 520 + 40, 460, 280, 46)
            if tz_box.collidepoint(x, y):
                self._tz_open = not self._tz_open
                return
            if self._tz_open:
                # Click timezone list item
                for i, tz in enumerate(COMMON_TIMEZONES):
                    item_r = pygame.Rect(40 + 520 + 40, 512 + i * 30, 280, 28)
                    if item_r.collidepoint(x, y):
                        self._tz_index = i
                        self.timezone = COMMON_TIMEZONES[i]
                        self._tz_open = False
                        return
                self._tz_open = False

        elif self.page == PAGE_DONE:
            if self._btn_reboot.handle_click(x, y):
                subprocess.run(["reboot"])
            elif self._btn_quit.handle_click(x, y):
                self.running = False

    # ------------------------------------------------------------------
    # Page transitions
    # ------------------------------------------------------------------
    def _go_next(self):
        if self.page == PAGE_WELCOME:
            if not self._req_loaded:
                return
            self.page = PAGE_DISK
            if not self._disks_loaded:
                self._disks = list_disks()
                self._disks_loaded = True

        elif self.page == PAGE_DISK:
            if self.selected_disk and self._erase_cb and self._erase_cb.checked:
                self.page = PAGE_USER

        elif self.page == PAGE_USER:
            err = self._validate_user_page()
            if err:
                return  # TODO: show inline error
            self.username = self._fields["username"].text or "gamer"
            self.password = self._fields["password"].text
            self.hostname = self._fields["hostname"].text or "opengameos"
            self.timezone = COMMON_TIMEZONES[self._tz_index]
            self.page = PAGE_PROGRESS
            self._start_installation()

    def _go_back(self):
        if self.page == PAGE_DISK:
            self.page = PAGE_WELCOME
        elif self.page == PAGE_USER:
            self.page = PAGE_DISK
        elif self.page == PAGE_WELCOME:
            self.running = False

    def _validate_user_page(self) -> Optional[str]:
        u = self._fields["username"].text
        p = self._fields["password"].text
        c = self._fields["confirm"].text
        if not u:
            return "Username is required."
        if not re.match(r"^[a-z_][a-z0-9_-]{0,31}$", u):
            return "Invalid username."
        if len(p) < 6:
            return "Password must be at least 6 characters."
        if p != c:
            return "Passwords do not match."
        return None

    def _start_installation(self):
        """Detect squashfs path and start the worker thread."""
        squashfs = self._find_squashfs()
        disk_path = self.selected_disk["path"] if self.selected_disk else "/dev/sda"
        self.worker = InstallWorker(
            disk=disk_path,
            username=self.username,
            password=self.password,
            hostname=self.hostname,
            timezone=self.timezone,
            squashfs_path=squashfs,
        )
        self.worker.start()

    def _find_squashfs(self) -> str:
        candidates = [
            "/run/live/medium/live/filesystem.squashfs",
            "/lib/live/mount/medium/live/filesystem.squashfs",
            "/cdrom/live/filesystem.squashfs",
            "/media/cdrom/live/filesystem.squashfs",
            "/run/live/medium/casper/filesystem.squashfs",
        ]
        for c in candidates:
            if os.path.isfile(c):
                return c
        return candidates[0]  # worker will handle missing file gracefully

    # ------------------------------------------------------------------
    # Update
    # ------------------------------------------------------------------
    def _update(self, dt: float):
        W, H = self.screen.get_size()

        # Lazy-load requirements
        if self.page == PAGE_WELCOME and not self._req_loaded:
            self._req_checks = check_requirements()
            self._req_loaded = True

        # Update text field cursors
        if self.page == PAGE_USER:
            for field in self._fields.values():
                field.update(dt)

        # Next-button disabled states
        if self.page == PAGE_DISK:
            ok = (self.selected_disk is not None) and (
                self._erase_cb is not None and self._erase_cb.checked
            )
            self._btn_next.disabled = not ok

        elif self.page == PAGE_USER:
            self._btn_next.disabled = bool(self._validate_user_page())

        else:
            self._btn_next.disabled = False

        # Advance to Done page when worker finishes
        if self.page == PAGE_PROGRESS and self.worker and self.worker.done:
            self.page = PAGE_DONE

    # ------------------------------------------------------------------
    # Draw dispatch
    # ------------------------------------------------------------------
    def _draw(self):
        _draw_bg(self.screen, self.P)
        if self.page == PAGE_WELCOME:
            self._draw_welcome()
        elif self.page == PAGE_DISK:
            self._draw_disk()
        elif self.page == PAGE_USER:
            self._draw_user()
        elif self.page == PAGE_PROGRESS:
            self._draw_progress()
        elif self.page == PAGE_DONE:
            self._draw_done()

    # ------------------------------------------------------------------
    # Page 1 — Welcome
    # ------------------------------------------------------------------
    def _draw_welcome(self):
        W, H = self.screen.get_size()
        _draw_header(
            self.screen, self.fonts, self.P, "Install OpenGame OS", PAGE_WELCOME
        )

        # Big title
        title = self.fonts["title"].render(
            "Install OpenGame OS", True, self.P["accent"]
        )
        self.screen.blit(title, (W // 2 - title.get_width() // 2, 100))

        sub = self.fonts["body"].render(
            "Let's check your system before we begin.", True, self.P["text_dim"]
        )
        self.screen.blit(sub, (W // 2 - sub.get_width() // 2, 160))

        # Requirements checklist
        if not self._req_loaded:
            loading = self.fonts["body"].render(
                "Checking system…", True, self.P["text_dim"]
            )
            self.screen.blit(loading, (W // 2 - loading.get_width() // 2, 240))
        else:
            y = 220
            for label, passed, detail in self._req_checks:
                # Box
                box = pygame.Rect(W // 2 - 300, y, 600, 52)
                bg_col = (20, 40, 20) if passed else (40, 20, 20)
                pygame.draw.rect(self.screen, bg_col, box, border_radius=8)
                border_col = self.P["success"] if passed else self.P["danger"]
                pygame.draw.rect(self.screen, border_col, box, width=1, border_radius=8)

                # Icon
                icon = "✓" if passed else "✗"
                icon_col = self.P["success"] if passed else self.P["danger"]
                ic = self.fonts["body"].render(icon, True, icon_col)
                self.screen.blit(ic, (box.x + 14, box.y + (52 - ic.get_height()) // 2))

                # Label + detail
                lbl = self.fonts["body"].render(label, True, self.P["text"])
                self.screen.blit(lbl, (box.x + 46, box.y + 6))
                det = self.fonts["tiny"].render(detail, True, self.P["text_dim"])
                self.screen.blit(det, (box.x + 46, box.y + 28))

                y += 62

            # Minimum requirements note
            note = self.fonts["tiny"].render(
                "Minimum: 20 GB disk space  •  2 GB RAM  •  UEFI or BIOS boot",
                True,
                self.P["text_dim"],
            )
            self.screen.blit(note, (W // 2 - note.get_width() // 2, y + 10))

        # Next button
        self._btn_next.rect.topleft = (W - 200, H - 68)
        self._btn_next.label = "Continue →"
        self._btn_next.draw(self.screen)

    # ------------------------------------------------------------------
    # Page 2 — Disk Selection
    # ------------------------------------------------------------------
    def _draw_disk(self):
        W, H = self.screen.get_size()
        _draw_header(
            self.screen, self.fonts, self.P, "Select Installation Disk", PAGE_DISK
        )

        # ── RED WARNING BANNER ──
        warn_rect = pygame.Rect(20, 88, W - 40, 36)
        pygame.draw.rect(self.screen, (120, 10, 10), warn_rect, border_radius=6)
        pygame.draw.rect(
            self.screen, self.P["danger"], warn_rect, width=2, border_radius=6
        )
        warn_text = self.fonts["small"].render(
            "  ⚠  ALL DATA ON THE SELECTED DISK WILL BE PERMANENTLY ERASED — THIS CANNOT BE UNDONE  ⚠",
            True,
            (255, 180, 180),
        )
        self.screen.blit(warn_text, warn_text.get_rect(center=warn_rect.center))

        # ── Disk list ──
        clip_rect = pygame.Rect(0, 130, W, H - 200)
        self.screen.set_clip(clip_rect)

        for i, disk in enumerate(self._disks):
            row_y = 130 + i * 80 - self._disk_scroll
            if row_y + 70 < 130 or row_y > H - 70:
                continue
            row_r = pygame.Rect(40, row_y, W - 80, 70)

            selected = (
                self.selected_disk is not None
                and self.selected_disk["path"] == disk["path"]
            )
            hovered = i == self._disk_hover

            if selected:
                bg = (30, 30, 65)
                border = self.P["accent"]
            elif hovered:
                bg = self.P["card_hover"]
                border = self.P["accent_dim"]
            else:
                bg = self.P["card_bg"]
                border = (40, 40, 60)

            pygame.draw.rect(self.screen, bg, row_r, border_radius=10)
            pygame.draw.rect(self.screen, border, row_r, width=2, border_radius=10)

            # Disk icon (simple rect stand-in for an SSD/HDD graphic)
            icon_r = pygame.Rect(row_r.x + 14, row_r.y + 10, 36, 48)
            pygame.draw.rect(self.screen, (50, 50, 80), icon_r, border_radius=4)
            pygame.draw.rect(self.screen, border, icon_r, width=1, border_radius=4)
            ic = self.fonts["tiny"].render("💽", True, self.P["text_dim"])
            self.screen.blit(ic, ic.get_rect(center=icon_r.center))

            # Model & path
            model = self.fonts["body"].render(disk["model"][:46], True, self.P["text"])
            self.screen.blit(model, (row_r.x + 62, row_r.y + 8))

            path_size = self.fonts["small"].render(
                f"{disk['path']}   •   {disk['size']}",
                True,
                self.P["text_dim"],
            )
            self.screen.blit(path_size, (row_r.x + 62, row_r.y + 34))

            # Mounted warning
            if disk["mounted"]:
                mw = self.fonts["tiny"].render("⚠ IN USE", True, self.P["warning"])
                self.screen.blit(
                    mw,
                    (
                        row_r.right - mw.get_width() - 16,
                        row_r.y + (70 - mw.get_height()) // 2,
                    ),
                )

            # Selection indicator
            if selected:
                sel = self.fonts["small"].render("✓ Selected", True, self.P["success"])
                self.screen.blit(
                    sel,
                    (
                        row_r.right - sel.get_width() - 16,
                        row_r.y + (70 - sel.get_height()) // 2,
                    ),
                )

        self.screen.set_clip(None)

        if not self._disks:
            empty = self.fonts["body"].render(
                "No disks detected. Please check your hardware.",
                True,
                self.P["danger"],
            )
            self.screen.blit(empty, (W // 2 - empty.get_width() // 2, 200))

        # ── Erase checkbox ──
        if self._erase_cb:
            self._erase_cb.rect.topleft = (40, H - 130)
            self._erase_cb.draw(self.screen)

        # Buttons
        self._btn_back.rect.topleft = (40, H - 68)
        self._btn_next.rect.topleft = (W - 200, H - 68)
        self._btn_next.label = "Next →"
        self._btn_back.draw(self.screen)
        self._btn_next.draw(self.screen)

    # ------------------------------------------------------------------
    # Page 3 — User Setup
    # ------------------------------------------------------------------
    def _draw_user(self):
        W, H = self.screen.get_size()
        _draw_header(self.screen, self.fonts, self.P, "Create Your Account", PAGE_USER)

        field_w = 520
        cx = (W - field_w) // 2

        # Reposition fields to handle different screen sizes
        self._fields["username"].rect = pygame.Rect(cx, 140, field_w, 46)
        self._fields["password"].rect = pygame.Rect(cx, 240, field_w, 46)
        self._fields["confirm"].rect = pygame.Rect(cx, 340, field_w, 46)
        self._fields["hostname"].rect = pygame.Rect(cx, 440, field_w, 46)

        labels = {
            "username": "Username",
            "password": "Password",
            "confirm": "Confirm Password",
            "hostname": "Computer Name (hostname)",
        }
        for key, field in self._fields.items():
            field.draw(self.screen, label=labels[key])

        # ── Timezone picker ──
        tz_lbl = self.fonts["small"].render("Timezone", True, self.P["text_dim"])
        tz_x = cx + field_w + 30
        self.screen.blit(tz_lbl, (tz_x, 420))

        tz_box = pygame.Rect(tz_x, 440, 240, 46)
        bg = self.P["card_hover"] if self._tz_open else self.P["card_bg"]
        pygame.draw.rect(self.screen, bg, tz_box, border_radius=8)
        pygame.draw.rect(
            self.screen, self.P["accent"], tz_box, width=2, border_radius=8
        )
        tz_val = self.fonts["small"].render(
            COMMON_TIMEZONES[self._tz_index], True, self.P["text"]
        )
        self.screen.blit(
            tz_val, (tz_box.x + 10, tz_box.y + (46 - tz_val.get_height()) // 2)
        )
        arr = self.fonts["tiny"].render(
            "▼" if not self._tz_open else "▲", True, self.P["accent"]
        )
        self.screen.blit(
            arr,
            (
                tz_box.right - arr.get_width() - 10,
                tz_box.y + (46 - arr.get_height()) // 2,
            ),
        )

        if self._tz_open:
            drop_h = min(len(COMMON_TIMEZONES) * 30, 240)
            drop_r = pygame.Rect(tz_x, 488, 240, drop_h)
            pygame.draw.rect(self.screen, self.P["card_bg"], drop_r, border_radius=6)
            pygame.draw.rect(
                self.screen, self.P["accent"], drop_r, width=1, border_radius=6
            )
            self.screen.set_clip(drop_r)
            for i, tz in enumerate(COMMON_TIMEZONES):
                item_r = pygame.Rect(tz_x, 488 + i * 30, 240, 28)
                if i == self._tz_index:
                    pygame.draw.rect(self.screen, self.P["accent_dim"], item_r)
                elif item_r.collidepoint(pygame.mouse.get_pos()):
                    pygame.draw.rect(self.screen, self.P["card_hover"], item_r)
                tz_item = self.fonts["tiny"].render(tz, True, self.P["text"])
                self.screen.blit(
                    tz_item, (item_r.x + 8, item_r.y + (28 - tz_item.get_height()) // 2)
                )
            self.screen.set_clip(None)

        # Validation error
        err = self._validate_user_page()
        if err:
            e = self.fonts["small"].render(err, True, self.P["danger"])
            self.screen.blit(e, (cx, H - 90))

        # Buttons
        self._btn_back.rect.topleft = (40, H - 68)
        self._btn_next.rect.topleft = (W - 200, H - 68)
        self._btn_next.label = "Install →"
        self._btn_back.draw(self.screen)
        self._btn_next.draw(self.screen)

    # ------------------------------------------------------------------
    # Page 4 — Progress
    # ------------------------------------------------------------------
    def _draw_progress(self):
        W, H = self.screen.get_size()
        _draw_header(
            self.screen, self.fonts, self.P, "Installing OpenGame OS…", PAGE_PROGRESS
        )

        if not self.worker:
            return

        progress = self.worker.progress
        step_lbl = self.worker.step_label
        log_lines = self.worker.log_lines

        # ── Progress bar ──
        bar_x, bar_y = 60, 120
        bar_w = W - 120
        bar_h = 28
        pygame.draw.rect(
            self.screen,
            self.P["card_bg"],
            (bar_x, bar_y, bar_w, bar_h),
            border_radius=14,
        )
        fill_w = int(bar_w * progress)
        if fill_w > 0:
            pygame.draw.rect(
                self.screen,
                self.P["accent"],
                (bar_x, bar_y, fill_w, bar_h),
                border_radius=14,
            )
        pygame.draw.rect(
            self.screen,
            self.P["accent_dim"],
            (bar_x, bar_y, bar_w, bar_h),
            width=1,
            border_radius=14,
        )

        # Percentage
        pct = self.fonts["body"].render(f"{int(progress * 100)}%", True, self.P["text"])
        self.screen.blit(
            pct,
            (
                bar_x + bar_w // 2 - pct.get_width() // 2,
                bar_y + (bar_h - pct.get_height()) // 2,
            ),
        )

        # Step label
        step = self.fonts["body"].render(step_lbl, True, self.P["text"])
        self.screen.blit(step, (bar_x, bar_y + bar_h + 16))

        # ── Step checklist ──
        n_done = int(progress * len(INSTALL_STEPS))
        sx, sy = 60, bar_y + bar_h + 60
        col_w = (W - 120) // 2
        for i, s in enumerate(INSTALL_STEPS):
            cx_item = sx + (i // 7) * col_w
            cy_item = sy + (i % 7) * 28
            if i < n_done:
                col = self.P["success"]
                icon = "✓"
            elif i == n_done:
                col = self.P["accent"]
                icon = "›"
            else:
                col = self.P["text_dim"]
                icon = "·"
            ic = self.fonts["small"].render(icon + " " + s, True, col)
            self.screen.blit(ic, (cx_item, cy_item))

        # ── Log output (last 5 lines) ──
        log_y = H - 180
        log_box = pygame.Rect(40, log_y, W - 80, 140)
        pygame.draw.rect(self.screen, self.P["card_bg"], log_box, border_radius=6)
        pygame.draw.rect(
            self.screen, self.P["accent_dim"], log_box, width=1, border_radius=6
        )
        lbl = self.fonts["tiny"].render("Installation log:", True, self.P["text_dim"])
        self.screen.blit(lbl, (log_box.x + 10, log_box.y + 6))
        recent = log_lines[-5:] if len(log_lines) >= 5 else log_lines
        for j, line in enumerate(recent):
            # Truncate long lines
            if len(line) > 100:
                line = line[:97] + "…"
            lt = self.fonts["tiny"].render(line, True, self.P["text_dim"])
            self.screen.blit(lt, (log_box.x + 10, log_box.y + 26 + j * 22))

        # Error state
        if self.worker.done and not self.worker.success:
            err_box = pygame.Rect(40, 300, W - 80, 60)
            pygame.draw.rect(self.screen, (60, 10, 10), err_box, border_radius=8)
            pygame.draw.rect(
                self.screen, self.P["danger"], err_box, width=2, border_radius=8
            )
            err_t = self.fonts["body"].render(
                "Installation failed: " + self.worker.error_msg[:60],
                True,
                self.P["danger"],
            )
            self.screen.blit(err_t, err_t.get_rect(center=err_box.center))

    # ------------------------------------------------------------------
    # Page 5 — Done
    # ------------------------------------------------------------------
    def _draw_done(self):
        W, H = self.screen.get_size()
        _draw_header(
            self.screen, self.fonts, self.P, "Installation Complete", PAGE_DONE
        )

        success = (self.worker is None) or self.worker.success

        if success:
            # Large success icon
            icon = self.fonts["title"].render("✓", True, self.P["success"])
            self.screen.blit(icon, (W // 2 - icon.get_width() // 2, 110))

            title = self.fonts["heading"].render(
                "Installation Complete!", True, self.P["success"]
            )
            self.screen.blit(title, (W // 2 - title.get_width() // 2, 180))

            for i, line in enumerate(
                [
                    "OpenGame OS has been installed successfully.",
                    "",
                    "Please remove the USB drive and reboot your computer.",
                    "Your system will boot from the internal disk.",
                ]
            ):
                t = self.fonts["body"].render(line, True, self.P["text_dim"])
                self.screen.blit(t, (W // 2 - t.get_width() // 2, 240 + i * 36))

            # USB eject reminder
            usb_box = pygame.Rect(W // 2 - 320, 400, 640, 60)
            pygame.draw.rect(self.screen, (20, 50, 20), usb_box, border_radius=10)
            pygame.draw.rect(
                self.screen, self.P["success"], usb_box, width=2, border_radius=10
            )
            usb_t = self.fonts["body"].render(
                "🔌  Remove USB drive before rebooting!", True, self.P["success"]
            )
            self.screen.blit(usb_t, usb_t.get_rect(center=usb_box.center))

        else:
            icon = self.fonts["title"].render("✗", True, self.P["danger"])
            self.screen.blit(icon, (W // 2 - icon.get_width() // 2, 110))

            title = self.fonts["heading"].render(
                "Installation Failed", True, self.P["danger"]
            )
            self.screen.blit(title, (W // 2 - title.get_width() // 2, 180))

            err_msg = (self.worker.error_msg if self.worker else "Unknown error")[:80]
            err_t = self.fonts["body"].render(err_msg, True, self.P["text_dim"])
            self.screen.blit(err_t, (W // 2 - err_t.get_width() // 2, 240))

            hint = self.fonts["small"].render(
                "See /tmp/ogos-installer.log for details.", True, self.P["text_dim"]
            )
            self.screen.blit(hint, (W // 2 - hint.get_width() // 2, 290))

        # Reboot / Close buttons
        btn_w, btn_h = 180, 52
        self._btn_reboot.rect = pygame.Rect(
            W // 2 - btn_w - 16, H - btn_h - 50, btn_w, btn_h
        )
        self._btn_quit.rect = pygame.Rect(W // 2 + 16, H - btn_h - 50, btn_w, btn_h)
        self._btn_reboot.draw(self.screen)
        self._btn_quit.draw(self.screen)

        # Footer note
        fn = self.fonts["tiny"].render(
            "Reboot Now will immediately restart. Make sure to eject the USB first.",
            True,
            self.P["text_dim"],
        )
        self.screen.blit(fn, (W // 2 - fn.get_width() // 2, H - 24))


# =============================================================================
# Entry point
# =============================================================================


def main():
    # Request root privileges if not already root
    if os.geteuid() != 0:
        log.warning("Not running as root — attempting sudo re-exec")
        try:
            os.execvp("sudo", ["sudo", "python3"] + sys.argv)
        except Exception:
            pass  # Will fail gracefully in the UI requirements check

    installer = Installer()
    installer.run()


if __name__ == "__main__":
    main()
