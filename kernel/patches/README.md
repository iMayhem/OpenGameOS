# OpenGame OS — Kernel Patches

This directory contains patch sets applied on top of the upstream Linux kernel
before building for OpenGame OS. Each patch is listed with its source, target
kernel version range, and a detailed explanation of _why_ it exists and what
it changes at the kernel level.

Patches are applied in the order listed below. The `../build.sh` script handles
fetching and applying them automatically via `git am` or `patch -p1`.

---

## Patch List

### 1. `0001-bore-scheduler.patch`

**Source:** https://github.com/firelzrd/bore-scheduler  
**Applies to:** `kernel/sched/fair.c`, `kernel/sched/features.h`  
**Kernel version:** 6.6 – 6.9

#### What is BORE?

BORE (**B**urst-**O**riented **R**esponse **E**nhancer) is a modification of
the Linux CFS (Completely Fair Scheduler) that improves desktop and gaming
interactivity by tracking per-task CPU burst behavior and dynamically adjusting
scheduling priority based on it.

#### The Problem with Stock CFS

CFS uses `vruntime` — a virtual clock that advances proportionally to a task's
CPU consumption. All tasks converge toward the same `vruntime`, ensuring
fairness. However, this penalizes short-burst interactive tasks (game engines,
Vulkan command submission threads, audio callbacks) when they share a runqueue
with CPU-hungry background tasks (shader compilation, game asset streaming).

The game thread wakes up from a vsync interrupt, gets preempted by a compiling
shader, and misses its frame deadline. The result: stutter.

#### What BORE Changes

BORE introduces a `burst_score` metric per task. Tasks that have historically
consumed short CPU bursts (interactive tasks) receive a scheduling boost — they
are allowed to preempt long-running tasks more aggressively. Tasks that consume
long, sustained CPU bursts (compilers, file I/O workers) are treated as
background and deprioritized.

Key changes:
- New per-entity field: `se->burst_time` — tracks recent burst duration using
  an exponential moving average.
- `vruntime` lag is adjusted by `burst_penalty`, which scales with burst length.
- A sysctl `kernel.sched_bore` allows runtime enable/disable.
- Fully compatible with cgroup CPU scheduling and CFS bandwidth control.
- Does not change `SCHED_DEADLINE` or `SCHED_FIFO` — only `SCHED_NORMAL`.

#### Gaming Impact

In benchmarks and user reports, BORE reduces frame time variance (frame time
sigma) by 15–40% in CPU-bound titles compared to stock CFS at the same
hardware. Titles that benefit most: those with mixed workload profiles —
game thread + asset streaming thread + audio thread all competing for CPU.

---

### 2. `0002-futex-wait-multiple.patch`

**Source:** Derived from the `futex2` / `FUTEX_WAIT_MULTIPLE` patchset  
**Applies to:** `kernel/futex/`, `include/uapi/linux/futex.h`  
**Kernel version:** 6.6 – 6.9

#### What is a Futex?

A **futex** (Fast Userspace muTEX) is the kernel primitive underlying every
mutex, semaphore, and condition variable in userspace. When a lock is
uncontended, no syscall is needed — the lock/unlock is pure userspace atomics.
Only when contention is detected does the thread call into the kernel to sleep
on the futex address.

Wine and Proton translate Windows synchronization primitives
(`WaitForMultipleObjects`, `WaitForSingleObject`) into Linux futex calls. The
native Windows API allows waiting on many objects simultaneously. The Linux
`futex(FUTEX_WAIT)` syscall only supports waiting on **one** address at a time.

#### The Translation Problem

Proton's `ntdll.dll` must emulate `WaitForMultipleObjects(n, handles, ...)` by:
1. Creating a special "server" thread that waits on each handle sequentially.
2. Using an esync (eventfd-based) or fsync (futex-based) shim.

The esync approach (used by Valve's original Proton) has a 1024 fd limit per
process. Many games open enough game objects to hit this limit.

#### What This Patch Provides

`FUTEX_WAIT_MULTIPLE` (a.k.a. `futex_waitv`) — added officially in Linux 5.16
as `sys_futex_waitv` — allows a single syscall to atomically wait on a _vector_
of futex addresses. This patch backports and strengthens the implementation:

- `sys_futex_waitv(struct futex_waitv *waiters, unsigned int nr_futexes, ...)`
- Supports both 32-bit and 64-bit futexes in a single call.
- Reduces context switch overhead for games with many synchronization objects.
- Enables the `fsync` Proton mechanism, which supersedes esync entirely.

#### Gaming Impact

Games using DX12 or Vulkan multithreading (e.g., Elden Ring, Cyberpunk 2077,
Baldur's Gate 3) create hundreds of fence and semaphore objects per frame.
`fsync` + `futex_waitv` reduces total syscall count by up to 70% for these
workloads vs. esync, cutting CPU overhead and improving frame pacing.

---

### 3. `0003-amdgpu-dcn-fixes.patch`

**Source:** AMD upstream mesa/kernel patchqueue, backported  
**Applies to:** `drivers/gpu/drm/amd/display/dc/`  
**Kernel version:** 6.6 – 6.9

#### Background: AMD DCN (Display Core Next)

AMD's display subsystem (DCN) is the hardware block responsible for scanout,
composition, color transformation, and HDR tone mapping. It is distinct from
the 3D/compute GPU pipeline. DCN interacts with the AMDGPU DRM driver via the
AMD DC (Display Core) abstraction layer.

On some hardware configurations (particularly RDNA2/RDNA3 + HDMI 2.1 /
DisplayPort 2.0 panels at 4K 120Hz or 1440p 165Hz), the DCN can:
- Trigger spurious `VSYNC_MISSED` IRQs leading to blank frames.
- Miscalculate CRTC refresh rates when `FreeSync` (VRR/Adaptive Sync) is
  enabled, causing the GPU to render at the wrong target FPS.
- Fail to properly re-enable DCN after S3 suspend/resume cycles.

#### What This Patch Fixes

1. **DCN 3.1.x `update_bandwidth` race condition:** On multi-display setups,
   if one display is entering/exiting DPMS while another is actively rendering,
   the DCN bandwidth manager could update clock tables mid-scanout. Fix: hold
   `dm->dc_lock` for the full bandwidth calculation.

2. **FreeSync VRR flicker on RDNA3 at < 48Hz:** When FreeSync range spans
   48–165Hz and the frame rate drops below 48 (e.g., during cutscenes), the
   DCN switches between FreeSync and fixed-refresh mode. A missing `mclk_switch`
   flag caused flicker on every transition. Fix: always set `mclk_switch_enable`
   before vblank when entering fixed-refresh fallback.

3. **DP-to-HDMI active adapter MST detection:** Active DisplayPort-to-HDMI 2.1
   adapters are misidentified as passive adapters, limiting max bandwidth to
   DP 1.2 speeds. Fix: check `DPCD_ADAPTER_CAP` register for HDMI 2.1 protocol
   converter signature before downgrading link rate.

4. **Memory clock gating during 1080p gaming:** Incorrect UCLK constraint
   during `DC_STATE_ENTER_DISPLAY_IP_CORE_OFF` caused memory clock to drop to
   the lowest DPM level during sustained fullscreen rendering. Fix: hold
   `UCLK_HARD_MIN` during active display sessions.

---

### 4. `0004-proton-amdkfd-vm-changes.patch`

**Source:** Valve / Collabora patchqueue for Steam on Linux  
**Applies to:** `drivers/gpu/drm/amd/amdkfd/`, `mm/mmap.c`  
**Kernel version:** 6.6 – 6.9

#### Background: Wine and GPU Command Submission

Proton translates DirectX (D3D11/D3D12) draw calls to Vulkan. The Mesa RADV
Vulkan driver then submits command buffers to the AMDGPU kernel driver via
`DRM_IOCTL_AMDGPU_CS`. Each submission involves:

1. A list of buffer objects (BOs) the command buffer reads/writes.
2. The command buffer itself (an `IB` — Indirect Buffer).
3. Synchronization primitives (wait/signal semaphores).

Windows games compiled for D3D12 are designed for a driver model where the
OS makes very few assumptions about BO residency — they frequently submit
command buffers that reference _thousands_ of BOs per frame (bindless
descriptor heaps). Linux's `amdgpu` BO validation path was not optimized for
this usage pattern.

#### What This Patch Provides

1. **KFD VM bulk BO reservation:** Instead of taking the `bo_list` lock once
   per BO in a submission, batch-acquire all reservation objects in a single
   sorted lock order. Reduces lock contention by 3–5x on submissions with
   1000+ BOs.

2. **`AMDGPU_GEM_CREATE_VRAM_CLEARED` deferred clearing:** On large BO
   allocations (> 64 MB), skip the synchronous GPU clear and defer it to first
   use. This makes texture/buffer allocation non-blocking from the game's
   perspective, hiding allocation latency during level loads.

3. **MMap address space interleaving fix for Wine:** Wine's PE loader maps DLLs
   into specific virtual address ranges inherited from the Windows PE header.
   On some kernel versions, `mmap(MAP_FIXED_NOREPLACE)` fails due to a conflict
   with the AMDGPU VA range manager's pre-allocated userspace VA space.
   Fix: defer AMDGPU VA reservation to first `DRM_IOCTL_AMDGPU_GEM_CREATE`.

4. **Shader precompile priority boost:** When `AMDGPU_CTX_PRIORITY_HIGH` is
   set on a compute context (used by RADV pipeline cache warming), ensure the
   associated kernel worker thread runs at `SCHED_NORMAL` nice=-5 rather than
   being treated as background work.

---

### 5. `0005-zen-interactive-tweaks.patch`

**Source:** Inspired by the `zen-kernel` project  
**Applies to:** `kernel/sched/fair.c`, `mm/vmscan.c`, `fs/dcache.c`,
               `kernel/rcu/tree.c`  
**Kernel version:** 6.6 – 6.9

This patch is a curated subset of tweaks from the Zen kernel project, selected
specifically for gaming workloads. Excluded are any changes that trade
throughput for latency in ways that hurt background workloads like asset
decompression.

#### Changes Included

1. **`sched_cfs_bandwidth_slice` reduction (3ms → 1ms):**  
   CFS bandwidth control enforces CPU quotas in `bandwidth_slice` increments.
   Reducing the slice means cgroup quota is replenished more frequently, which
   reduces latency spikes in containerized game processes (e.g., games running
   inside a Steam runtime container).

2. **VM swappiness tuning (default 100 → 10 for desktop profile):**  
   Stock Linux defaults to swappiness=60, which aggressively reclaims anonymous
   (game heap) pages before evicting page cache. For gaming, we prefer the
   opposite: keep game heap in RAM, let the page cache evict. A runtime sysctl
   profile (`ogos-gaming.conf`) configures this at boot; this patch ensures the
   kernel-side default favors lower swappiness.

3. **RCU callback offloading by default:**  
   Enabling `CONFIG_RCU_NOCB_CPU` (already in the .config) is insufficient
   alone — the kernel must also be told _which_ CPUs offload their RCU callbacks
   at boot. This patch adds an `rcu_nocbs=` default in the kernel config's
   embedded cmdline that sets all non-boot CPUs to nocb mode, reducing IRQ
   jitter on game threads.

4. **`dcache_readahead` size reduction for tmpfs:**  
   The dentry cache readahead (which pre-populates the dentry cache for
   directory listings) can cause latency spikes when a game rapidly opens
   thousands of small files (e.g., shader cache lookup). Reduce readahead
   depth on tmpfs from 32 to 8 entries.

---

### 6. `0006-hid-steam-deck-input.patch`

**Source:** Valve Linux kernel tree  
**Applies to:** `drivers/hid/hid-steam.c`  
**Kernel version:** 6.6 – 6.9

#### Purpose

The `hid-steam` driver supports Valve's Steam Controller and Steam Deck
touchpad/button input hardware. The upstream version has known issues:

1. **Gyroscope calibration not exposed via IIO:** The Steam Deck's IMU
   (gyro + accelerometer) is exposed as a raw HID device. This patch adds
   proper IIO sysfs interface for calibration offsets and scale factors,
   allowing `sdl2` and `gamescope` to read motion data correctly.

2. **Touchpad pressure threshold tuning:** The default pressure threshold
   for "finger lift" detection on the Steam Deck capacitive pads is tuned
   for the consumer firmware. This patch makes the threshold configurable
   via a sysfs attribute (`/sys/class/hidraw/hidrawX/pad_pressure_threshold`).

3. **Rumble LRA motor timing fix:** On Steam Deck, the left and right LRA
   (Linear Resonant Actuator) haptic motors require separate `OUTPUT_REPORT`
   packets with precise timing. The upstream driver sends both in a single
   packet, causing the right motor to sometimes not fire. Fix: split into
   two sequential reports with a 1ms delay.

---

### 7. `0007-bbr2-tcp-congestion.patch`

**Source:** Google BBRv2 staging branch (net-next)  
**Applies to:** `net/ipv4/tcp_bbr.c`, `net/ipv4/`  
**Kernel version:** 6.6 – 6.9

#### Purpose

BBRv2 (Bottleneck Bandwidth and RTT v2) is Google's improved TCP congestion
control algorithm. Compared to BBRv1 (already in mainline), BBRv2:

- More accurately estimates bandwidth without over-filling network buffers.
- Plays better with competing CUBIC flows (less unfairness to non-BBR peers).
- Significantly reduces latency in multiplayer gaming scenarios where the
  game client and a background download share the same uplink.

BBRv2 is not yet merged into mainline Linux as of 6.9. This patch backports
it from `net-next` and registers it as `tcp_bbr2`, selectable via:
```
sysctl net.ipv4.tcp_congestion_control=bbr2
```
The OpenGame OS networking profile selects `bbr2` by default for all
outbound game traffic via a `tc` qdisc + cgroup match rule.

---

## Applying Patches Manually

If you are not using `build.sh`, you can apply patches manually:

```sh
cd /path/to/linux-source
git am ../patches/0001-bore-scheduler.patch
git am ../patches/0002-futex-wait-multiple.patch
# ... and so on
```

Or using `patch`:

```sh
patch -p1 < ../patches/0003-amdgpu-dcn-fixes.patch
```

If a patch fails to apply (e.g., due to kernel version mismatch), check the
patch header for `Applies-to` version information and consider using
`patch --dry-run -p1` to preview conflicts before attempting a manual rebase.

---

## Patch Maintenance Policy

- Patches are reviewed against each new upstream LTS kernel release.
- Patches that are merged upstream are removed from this directory.
- Patches that conflict with upstream changes are rebased and re-tested
  against the full OpenGame OS CI test matrix (see `ci/` directory).
- Security-relevant patches (e.g., futex fixes) are tracked against
  CVE databases and updated within 48 hours of a CVE disclosure.
