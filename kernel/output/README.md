# OpenGame OS — Kernel Output Directory

This directory contains the pre-built Linux kernel artifacts for **OpenGame OS**.
All files were produced by `kernel/build.sh` targeting `x86_64`.

---

## Kernel Version

| Field              | Value                          |
|--------------------|--------------------------------|
| **Upstream base**  | Linux 6.12.87 (LTS)            |
| **Local version**  | `-ogos-x86_64`                 |
| **Full version**   | `6.12.87-ogos-x86_64`          |
| **Architecture**   | x86_64                         |
| **Build host**     | `sujeet@sujeet-latitude5480`   |
| **Build date**     | 2026-05-10                     |
| **Compiler**       | GCC 15.2.0 (Ubuntu)            |
| **Build type**     | Monolithic (no loadable `.ko`) |

---

## Files in This Directory

### `bzImage-6.12.87-ogos-x86_64`
The compressed, bootable kernel image in the standard Linux `bzImage` format.

- **Format:** x86 bzImage (gzip-compressed protected-mode kernel)
- **Protocol:** Boot protocol 2.15
- **Size:** ~12 MB compressed
- **Entry:** Legacy 64-bit entry point (can be placed above 4 GiB)
- **Max cmdline:** 2047 bytes

This is the file you pass to GRUB as the `linux` directive, or copy to `/boot/vmlinuz-6.12.87-ogos-x86_64` on a target system.

---

### `System.map-6.12.87-ogos-x86_64`
The kernel symbol table generated at build time.

- Contains the virtual address of every kernel symbol (functions, variables, data).
- Used by `klogd`, `ksymoops`, crash analysis tools (`crash`, `kdump`), and
  performance profilers (`perf`, `ftrace`) to resolve raw addresses to names.
- **Not needed for booting**, but should be kept alongside `bzImage` for debugging.
- Copy it to `/boot/System.map-6.12.87-ogos-x86_64` on a target system.

---

### `ogos-x86_64.config.final`
The exact `.config` file used during the kernel build.

- This is the authoritative record of every `CONFIG_*` option that was set.
- Key highlights (see also `kernel-info.json`):
  - `CONFIG_SCHED_BORE=y` — BORE scheduler enabled
  - `CONFIG_HZ_1000=y` — 1000 Hz timer tick
  - `CONFIG_PREEMPT_DYNAMIC=y` — runtime-switchable preemption model
  - `CONFIG_KVM=y` — KVM hypervisor built-in
  - `CONFIG_HID_STEAM=y` — Steam Controller built-in
  - `CONFIG_VFIO=y` — VFIO/IOMMU for GPU passthrough
  - `CONFIG_TCP_CONG_BBR=y` — BBR congestion control
- To rebuild from this config: `cp ogos-x86_64.config.final /path/to/linux/.config && make olddefconfig`

---

### `modules-6.12.87/`
The kernel modules tree as produced by `make modules_install`.

```
modules-6.12.87/
└── lib/
    └── modules/
        └── 6.12.87-ogos-x86_64/
            ├── kernel/          # loadable .ko files (empty — monolithic build)
            ├── modules.builtin  # list of all built-in module objects
            ├── modules.dep      # dependency graph for modprobe
            ├── modules.alias    # alias → module name map
            └── ...              # other depmod index files
```

> **Why no `.ko` files?**
> This kernel was built as a **fully monolithic** image — all drivers, filesystems,
> and subsystems are statically compiled into `bzImage`. This eliminates module
> loading at boot, reduces attack surface, and avoids initramfs dependency issues.
> All features (AMDGPU, i915, XPAD, HDA audio, BBR, KVM, VFIO …) are built-in.

---

## Patches Applied

The following out-of-tree patches were applied on top of the vanilla Linux 6.12.87 source
before building. Patch files live in `kernel/patches/`.

### 1. BORE Scheduler 5.x (`bore-5.x`)
**Burst-Oriented Response Enhancer** — a fair-scheduling enhancement for the
CFS (Completely Fair Scheduler) that introduces a *burstiness* score per task.
Tasks that have historically behaved in bursty, latency-sensitive ways (games,
compositors, audio servers) receive higher scheduling priority when they wake up,
reducing frame-time variance and stuttering.

- Upstream: <https://github.com/firelzrd/bore-scheduler>
- Compatible with: Linux 6.12.x LTS
- Key tunables (via `/proc/sys/kernel/sched_bore_*`):
  - `sched_burst_smoothness_long` / `sched_burst_smoothness_short`
  - `sched_burst_penalty_scale`
  - `sched_burst_fork_atavistic`

### 2. SMT Idle Core Preference (`bore-smt`)
A companion patch that makes the BORE scheduler prefer idle *physical cores*
over idle SMT (Hyper-Threading) siblings when placing newly woken tasks.

- Benefit: game threads land on a full, uncontested core rather than sharing
  execution resources with another thread on the same physical core.
- Particularly effective on CPUs with 4–16 cores (Intel 12th gen+, AMD Zen 3+).

---

## Using the bzImage in GRUB

### GRUB 2 — `/boot/grub/grub.cfg` (or `/etc/grub.d/` snippet)

```/dev/null/example-grub.cfg#L1-30
# ── OpenGame OS kernel entry ──────────────────────────────────────
menuentry "OpenGame OS 6.12.87" --class opengameos --class gnu-linux {
    insmod part_gpt
    insmod ext2
    set root='(hd0,gpt2)'            # adjust to your ESP / /boot partition

    linux  /boot/vmlinuz-6.12.87-ogos-x86_64 \
           root=/dev/sda3 rw quiet splash \
           loglevel=3 \
           apparmor=1 security=apparmor \
           mitigations=auto \
           transparent_hugepage=madvise \
           hugepagesz=2M hugepages=512 \
           threadirqs \
           nohz_full=2-N \
           isolcpus=2-N \
           rcu_nocbs=2-N \
           preempt=full \
           sched_bore=1

    initrd /boot/initrd.img-6.12.87-ogos-x86_64
}
```

> **Note:** Because this is a monolithic kernel, an initramfs is *optional* for
> systems where the root filesystem (ext4, btrfs, xfs) and storage driver are
> built-in. You may still want one for LUKS, LVM, or network root.

### Copying kernel files to `/boot`

```/dev/null/install-kernel.sh#L1-8
sudo cp bzImage-6.12.87-ogos-x86_64      /boot/vmlinuz-6.12.87-ogos-x86_64
sudo cp System.map-6.12.87-ogos-x86_64   /boot/System.map-6.12.87-ogos-x86_64
sudo cp ogos-x86_64.config.final         /boot/config-6.12.87-ogos-x86_64
sudo update-grub   # Debian/Ubuntu
# or: sudo grub2-mkconfig -o /boot/grub2/grub.cfg   # Fedora/RHEL
```

---

## Installing Modules on a Target System

Even though there are no loadable `.ko` files, the `modules.builtin` index and
`depmod` metadata must be installed so that tools like `modprobe`, `udev`, and
`systemd` can correctly identify built-in capabilities.

```/dev/null/install-modules.sh#L1-12
KVER="6.12.87-ogos-x86_64"

# Copy module tree
sudo cp -r modules-6.12.87/lib/modules/${KVER} /lib/modules/

# Regenerate depmod index on the target (optional — already populated)
sudo depmod -a ${KVER}

# Verify
modinfo -k ${KVER} amdgpu    # should report "built-in"
modinfo -k ${KVER} xpad      # should report "built-in"
```

---

## Recommended Kernel Command Line for OpenGame OS Gaming

The following parameters are tuned for low-latency gaming workloads on
bare-metal x86_64 hardware. Parameters marked ⚠ may not be suitable for
all systems — test before applying system-wide.

| Parameter | Purpose |
|-----------|---------|
| `quiet splash loglevel=3` | Suppress boot messages for clean UI |
| `apparmor=1 security=apparmor` | Enable AppArmor MAC framework |
| `mitigations=auto` | Balance security and performance |
| `transparent_hugepage=madvise` | THP only on `madvise()` — reduces jitter |
| `hugepagesz=2M hugepages=512` | Pre-allocate 1 GiB of huge pages for games |
| `threadirqs` | Force IRQ handler threads — reduces latency spikes |
| `nohz_full=2-N` | Tickless CPU cores for game threads ⚠ |
| `isolcpus=2-N` | Isolate cores from scheduler ⚠ |
| `rcu_nocbs=2-N` | Offload RCU callbacks from isolated cores ⚠ |
| `preempt=full` | Full kernel preemption (PREEMPT_DYNAMIC) |
| `sched_bore=1` | Enable BORE burst-aware scheduling |
| `amd_pstate=active` | AMD P-State EPP driver (AMD CPUs only) |
| `intel_pstate=active` | Intel P-State driver (Intel CPUs only) |
| `nowatchdog` | Disable NMI watchdog — frees a CPU% |
| `pcie_aspm=off` | Disable PCIe ASPM for GPU ⚠ (power vs latency) |
| `split_lock_detect=off` | Avoid split-lock performance penalty |
| `nosmt` | Disable Hyper-Threading ⚠ (security vs throughput) |

### Minimal recommended cmdline

```/dev/null/cmdline.txt#L1-4
root=/dev/sdXN rw quiet splash loglevel=3
apparmor=1 security=apparmor
transparent_hugepage=madvise threadirqs
preempt=full mitigations=auto
```

---

## Build Reproduction

To reproduce this kernel from scratch:

```/dev/null/reproduce.sh#L1-6
cd kernel/
./build.sh \
    --arch x86_64 \
    --version v6.12.87 \
    --jobs 4 \
    --output-dir output
```

See `kernel/build.sh --help` for all options.

---

*Generated by OpenGame OS build system — kernel/build.sh*
*Kernel: Linux 6.12.87-ogos-x86_64 | BORE 5.x | SMT-idle | Monolithic*
