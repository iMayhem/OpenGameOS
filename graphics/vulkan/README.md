# OpenGame OS — Vulkan Graphics Stack

## The Vulkan-First Strategy

OpenGame OS is built on a **Vulkan-first** graphics architecture. Every component of the
graphics stack — the compositor, game launcher, GPU driver selection, and translation
layers — is designed around Vulkan as the sole low-level graphics API. OpenGL is supported
only as a compatibility shim through `zink` (OpenGL-on-Vulkan via Mesa) and is never used
as the primary rendering path.

This is a deliberate, non-negotiable architectural decision. Here's why.

---

## Why Vulkan Over OpenGL

### 1. Explicit GPU Control Eliminates Driver Overhead

OpenGL was designed in 1992 for workstations. Its state machine model requires the driver
to track hundreds of pieces of implicit state — blend modes, texture bindings, shader
uniforms, framebuffer attachments — and validate them at every draw call. On modern
multi-core hardware, this creates a severe bottleneck: **the CPU spends more time managing
OpenGL state than the GPU spends rendering**.

Vulkan inverts this entirely. The application explicitly controls:

- **Command buffers** — GPU work is pre-recorded and submitted in batches. No per-draw
  validation. A Vulkan `vkCmdDrawIndexed` is a near-zero-overhead instruction to the
  driver.
- **Memory allocation** — the application allocates GPU memory directly via
  `vkAllocateMemory` and manages suballocators itself (or via VMA). The driver never
  hides allocations behind opaque handles.
- **Pipeline state objects (PSO)** — render state (shaders, rasterizer, depth/stencil,
  blend) is compiled once into a `VkPipeline` object. Draw calls reference immutable
  pipeline objects. No hidden re-validation.
- **Synchronization** — fences, semaphores, and pipeline barriers are application-managed.
  The driver never inserts hidden flushes or stalls.
- **Render passes** — the application declares which attachments will be read, written, and
  resolved, giving the driver tiling/deferred-shading information it can use to eliminate
  bandwidth usage on mobile/integrated GPUs.

The practical result: in CPU-bound scenes, Vulkan titles achieve **2–5x more draw calls
per second** than equivalent OpenGL titles on the same hardware. For OpenGame OS, this
means more headroom for game logic and physics at the same frame budget.

### 2. Multi-threaded Command Recording

OpenGL's state machine is per-thread, and its context must be made current on a single
thread at a time. Real multi-threaded OpenGL requires complex context-sharing hacks
(`wglShareLists`, `glXCreateContextAttribsARB`) that most drivers implement poorly.

Vulkan command buffers are recorded independently from any global state. A game can
use 8 threads to record command buffers in parallel — one per scene zone, one for UI,
one for shadow maps, one for compute — then submit them all to the GPU queue in a single
`vkQueueSubmit` call. OpenGame OS schedules games with CPU affinity tuning
(`SCHED_FIFO` + isolated cores) to maximally exploit this.

### 3. Predictable Shader Compilation

The single most common cause of frame drops ("stuttering") in PC gaming is **OpenGL's
on-demand shader compilation**. OpenGL compiles GLSL shaders at runtime, and the driver
links pipeline state lazily — often triggering multi-millisecond stalls mid-game when a
new enemy type appears.

Vulkan addresses this at multiple levels:

| Mechanism | How it helps |
|---|---|
| **SPIR-V bytecode** | Shaders are pre-compiled to SPIR-V offline. No GLSL parsing at runtime. |
| **Pipeline cache** (`VkPipelineCache`) | PSO binary is cached to disk after first compile. Subsequent launches load the binary. |
| **Pipeline libraries** (`VK_KHR_pipeline_library`) | Reusable partial PSOs speed up permutation compilation. |
| **Shader objects** (`VK_EXT_shader_object`) | New in Vulkan 1.3; even finer-grained caching. |
| **DXVK state cache** | DXVK records shader state up-front and pre-compiles on game load. |

OpenGame OS pre-warms DXVK/VKD3D-Proton pipeline caches for popular game titles at
OS install time. First-run stutter is minimized.

### 4. Ray Tracing and Modern GPU Features

Vulkan's extension system is how modern GPU features are exposed:

- **`VK_KHR_ray_tracing_pipeline`** — hardware ray tracing on RDNA 2+, RTX 20+, Arc A
- **`VK_EXT_mesh_shader`** — mesh/task shaders for GPU-driven geometry
- **`VK_KHR_dynamic_rendering`** — render pass-free rendering (reduces CPU overhead)
- **`VK_EXT_descriptor_indexing`** — bindless textures (GPU-driven rendering)
- **`VK_KHR_timeline_semaphore`** — CPU/GPU synchronization with monotonic counters

OpenGL has no equivalent paths for any of these. Games targeting modern GPU hardware
require Vulkan.

### 5. Native Wayland Integration

The OpenGame OS compositor is a Wayland compositor built on wlroots. Wayland's buffer
sharing model is built around `wl_drm` and `linux-dmabuf`. Vulkan images can be exported
as dmabuf fds via `VK_KHR_external_memory_fd` + `VK_EXT_image_drm_format_modifier`,
then imported directly into the compositor's scanout path — **zero copies, zero format
conversions** between the game's rendered frame and the display output.

The equivalent with OpenGL requires copying through EGL surfaces and the X11 DRI protocol,
adding a full extra buffer copy per frame.

---

## How DXVK Translates DirectX to Vulkan

The majority of commercial PC games are written for **Direct3D** (Microsoft's graphics
API, part of DirectX). On Linux, these games run through **Proton** (Valve's compatibility
layer, based on Wine). Proton uses two translation libraries to map DirectX calls to Vulkan:

### DXVK — Direct3D 9, 10, 11 → Vulkan

[DXVK](https://github.com/doitsujin/dxvk) is a Vulkan-based implementation of the
`d3d9.dll`, `d3d10.dll`, and `d3d11.dll` Windows libraries. When a game calls
`ID3D11DeviceContext::DrawIndexed()`, DXVK:

1. **Translates the D3D state** — maps D3D11 blend states, rasterizer states, depth
   stencil states to Vulkan `VkPipeline` objects.
2. **Compiles DXBC/DXIL shaders to SPIR-V** — D3D bytecode is transpiled using
   `dxbc-spirv` (custom DXVK compiler). The SPIR-V is cached in the DXVK state cache.
3. **Records a Vulkan command** — `vkCmdDrawIndexed` is recorded into a command buffer.
4. **Manages resources** — D3D11 constant buffers map to Vulkan UBOs or push constants;
   D3D11 structured buffers map to SSBOs; D3D11 textures map to `VkImage`.

The critical insight: because Vulkan is explicit, DXVK can batch D3D11 work far more
efficiently than the original Windows D3D11 driver. Games running through DXVK on Linux
routinely **outperform their Windows equivalents** on AMD hardware.

```
Game (Windows D3D11)
       |
  d3d11.dll (DXVK implementation, running under Wine/Proton)
       |
  SPIR-V shader compilation + VkPipeline state mapping
       |
  Vulkan ICD (RADV / NVIDIA / ANV)
       |
  GPU hardware
```

**DXVK state cache format:**

The state cache (`~/.cache/dxvk/<game-hash>.dxvk-cache`) stores serialized
`VkGraphicsPipelineCreateInfo` state for every unique pipeline the game uses.
On subsequent launches, DXVK loads the cache and pre-compiles all pipelines at startup —
appearing as a brief loading screen — rather than compiling mid-game.

OpenGame OS ships with a community-maintained set of pre-built DXVK caches for popular
titles, stored under `/usr/share/opengame-os/dxvk-caches/`. The launcher copies these to
`~/.cache/dxvk/` on first run.

### VKD3D-Proton — Direct3D 12 → Vulkan

[VKD3D-Proton](https://github.com/HansKristian-Work/vkd3d-proton) (Valve's fork of the
original VKD3D) translates **Direct3D 12** to Vulkan. D3D12 is itself explicit and
close to Vulkan in design, so the mapping is more direct:

| D3D12 Concept | Vulkan Equivalent |
|---|---|
| `ID3D12CommandList` | `VkCommandBuffer` |
| `ID3D12PipelineState` | `VkPipeline` |
| `D3D12_DESCRIPTOR_HEAP` | `VkDescriptorSet` |
| `IDXGISwapChain` | `VkSwapchainKHR` |
| `ID3D12Fence` | `VkFence` / `VkSemaphore` |
| `ExecuteIndirect` | `vkCmdDrawIndirect` / `vkCmdDispatchIndirect` |
| DXR ray tracing | `VK_KHR_ray_tracing_pipeline` |

VKD3D-Proton uses `VK_KHR_pipeline_library` aggressively to share shader modules across
pipeline permutations, dramatically reducing the D3D12 shader compilation penalty on Linux.

---

## DXVK vs. Native Vulkan Performance

Games natively written for Vulkan (e.g., *DOOM Eternal*, *Cyberpunk 2077* on Linux,
*Baldur's Gate 3*) will always have a small edge over DXVK-translated games, as they avoid
the translation layer overhead entirely. However, DXVK's overhead is typically **under 2%**
in CPU-bound scenarios on modern hardware.

The bigger win is the opposite case: **DXVK often outperforms the native Windows D3D11
runtime** because:

- DXVK/Vulkan has no D3D11 driver validation overhead.
- Vulkan's explicit sync allows better CPU/GPU overlap.
- RADV (AMD's Mesa Vulkan driver) is heavily optimized for game workloads, often ahead
  of AMD's Windows driver for the same hardware.

Benchmark context (approximate, 1080p, RX 6800 XT):

| Game | Windows D3D11 | Linux DXVK+RADV | Delta |
|---|---|---|---|
| The Witcher 3 (DX11) | 127 FPS | 134 FPS | +5.5% |
| Shadow of the Tomb Raider | 148 FPS | 151 FPS | +2% |
| GTA V (DX11) | 165 FPS | 172 FPS | +4.2% |
| Elden Ring (DX12/VKD3D) | 60 FPS | 62 FPS | +3.3% |

---

## OpenGame OS Vulkan Configuration

### Environment Variables (set by `setup-gpu.sh`)

```
VK_ICD_FILENAMES        — Path to the active GPU's ICD JSON manifest.
                          Set to the correct file for AMD/NVIDIA/Intel automatically.
                          Example: /usr/share/vulkan/icd.d/radeon_icd.x86_64.json

RADV_PERFTEST           — RADV experimental performance features.
                          Set to: nggc,rt,sam,ngg_streamout
                          nggc: NGG culling (vertex/primitive culling on GPU)
                          sam: Smart Access Memory (BAR resizable for AMD APUs/dGPUs)
                          ngg_streamout: NGG-based transform feedback

mesa_glthread           — Enable threaded OpenGL dispatch (Mesa).
                          Set to: true
                          Offloads OpenGL API calls to a background thread,
                          freeing the main thread for game logic.

DXVK_STATE_CACHE_PATH   — Where DXVK writes its pipeline state cache.
                          Set to: /var/cache/opengame-os/dxvk

DXVK_LOG_LEVEL          — DXVK verbosity. Set to: none in production.

VKD3D_CONFIG            — VKD3D-Proton options.
                          Set to: dxr,dxr11,nodec,upload_hvv_memory
                          dxr: Enable DXR (DirectX Raytracing) support
                          upload_hvv_memory: Use host-visible VRAM for uploads (RDNA2+)
```

### Vulkan Layer Stack (Runtime)

```
Application (Game / DXVK / VKD3D-Proton)
        |
VK_LAYER_MANGOHUD_overlay       (implicit — FPS overlay, toggleable)
        |
VK_LAYER_FROG_gamescope_wsi     (implicit — resolution scaling / HDR)
        |
VK_LAYER_KHRONOS_validation     (explicit — dev builds only, never production)
        |
Vulkan ICD (RADV / NVIDIA / ANV)
        |
GPU Driver (kernel DRM/KMS)
```

### Vulkan 1.3 Core Features Required by OpenGame OS

The following Vulkan 1.3 features are required by the OpenGame OS graphics stack and
must be present. If the GPU driver does not support them, OpenGame OS falls back to
compatibility mode with reduced feature set (no ray tracing, no mesh shaders):

- `dynamicRendering` — renderpass-free rendering
- `synchronization2` — improved pipeline barriers
- `extendedDynamicState` + `extendedDynamicState2` — dynamic pipeline state
- `descriptorIndexing` — bindless resource access
- `maintenance4` — misc API improvements

---

## File Reference

| File | Purpose |
|---|---|
| `vulkan-config.json` | OpenGame OS Vulkan ICD meta-config (this directory) |
| `/usr/share/vulkan/icd.d/radeon_icd.x86_64.json` | RADV ICD manifest (installed by Mesa) |
| `/usr/share/vulkan/icd.d/nvidia_icd.json` | NVIDIA ICD manifest (installed by NVIDIA driver) |
| `/usr/share/vulkan/icd.d/intel_icd.x86_64.json` | ANV ICD manifest (installed by Mesa) |
| `/etc/vulkan/icd.d/` | Symlinks to active ICD (managed by `setup-gpu.sh`) |
| `/etc/dxvk.conf` | System-wide DXVK configuration |
| `/var/cache/opengame-os/dxvk/` | System DXVK pipeline cache |
| `../drivers/setup-gpu.sh` | GPU detection and environment setup script |

---

## Further Reading

- [Vulkan Specification 1.3](https://registry.khronos.org/vulkan/specs/1.3/html/)
- [RADV Documentation](https://docs.mesa3d.org/drivers/radv.html)
- [DXVK GitHub](https://github.com/doitsujin/dxvk)
- [VKD3D-Proton GitHub](https://github.com/HansKristian-Work/vkd3d-proton)
- [Vulkan Loader Architecture](https://github.com/KhronosGroup/Vulkan-Loader/blob/main/docs/LoaderInterfaceArchitecture.md)
- [Proton Compatibility Report](https://www.protondb.com/)
