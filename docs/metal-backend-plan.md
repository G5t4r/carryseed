# Plan: a Metal backend for the Mac GPU (0.3)

Status: done. Shipped in 0.3.0 beside the Vulkan path; since 0.3.1 it is the only path. This page keeps the plan and what we found on the way.

## Why

Today a frame takes this path:

```
iOS Metal -> reims-graphics.bundle -> wire (vsock) -> gpu-host -> reims-vgpu core
  -> RtPlatform -> metal2vulkan (AIR -> SPIR-V) -> KosmicKrisp (SPIR-V -> MSL -> Metal) -> GPU
```

The Vulkan detour is inherited from upstream, whose hosts are Linux, Windows and Android. On a
Mac both ends are Metal on the same family of Apple GPUs, so the two translations buy nothing and
cost a lot. Shader translation is where most rendering bugs and first-open stalls come from, and
the bundle carries Mesa, KosmicKrisp and the Vulkan loader only for this.

## What we found (2026-12-14)

- **The wire carries Metal itself.** reims-vgpu sends one message per Metal call the guest makes,
  with its raw values (architecture.md D4, D5). Shaders arrive as the guest's metallib bytes
  (`GpuDevice::new_library(data)`). Nothing in iOS has to change.
- **The backend is already a seam.** reims-vgpu's core is generic over one `Platform` trait whose
  methods mirror Metal's: about 390 methods, plus about 180 encoder commands (`BlitCmd` 26,
  `ComputeCmd` 33, `RenderCmd` 95, ICB 22). The API adds `ApiPlatform` (about 15 methods: guest
  memory, the display's images, block sources). `RtPlatform` (about 52,000 lines) and the
  testkit's `FakePlatform` implement it today.
- **macOS Metal runs iOS metallibs.** A kernel compiled with the iOS SDK loads with
  `newLibraryWithData:` in a macOS process and computes the right answer, like the macOS build of
  the same source. (Compute only so far; see the open questions.)
- **Apple's ParavirtualizedGraphics is not an option.** It needs Apple's paravirtual GPU driver
  inside the guest, which our iOS firmware does not have (its GPU drivers are
  `AGXMetalG14.bundle`, `AGXGPURawCounterBundle.bundle` and `AppleMetalGLRenderer.bundle`), and
  its protocols are private. Upstream retired its support for it.

## What we found in 0.3.0's first days (2026-12-15)

- **Every pipeline iOS makes builds on the Mac's Metal.** reims-vgpu's call recorder
  (`REIMS_VGPU_RECORD`) captured a boot and twelve system apps opened in turn; a probe rebuilt
  what the stream made on the host's own Metal (Apple M6): 131 libraries, 1652 distinct
  functions (vertex, fragment and kernel, with their function constants), 693 render pipelines
  and 8439 compute pipelines. None refused. The compute pipelines took 13.7 s the first time and
  0.6 s with Metal's shader cache warm. The open question of M1 is answered for these; tile and
  mesh functions did not occur.
- **Upstream had a Metal platform.** `crates/reims-vgpu-metal` (about 20 000 lines: core's
  `Platform` over objc2, with Metal's SPI where the guest needs it) was deleted upstream on
  2026-11-07 (38ebf4d91, "Delete the Metal platform") when upstream chose Vulkan alone. The
  reims-graphics device existed for a week before that. Restoring the crate and porting it to
  today's core (about 3000 changed lines in the trait files) replaces most of M1 and M2's
  writing: patch `reims-vgpu/0029` brings it back, 0030–0034 port it, 0035–0036 make it the
  library's platform with the `metal` feature (`cargo xtask dist --platform metal`).
- **Metal pins only low addresses here.** On the Apple M6 under macOS 27.2,
  `setPinnedGPUAddress:` makes a buffer or heap only in [64 GiB, 432 GiB) and [1040 GiB, 3 TiB);
  at 2^43 and above it answers nil. The guest's contexts lay in [2^46, 2^47), so every pinned
  heap failed. On the Metal backend gpu-host now hands the contexts [2 TiB, 3 TiB) in 1 GiB
  units (4 GiB a process, 256 processes), and the host's own bands lie in [1.5 TiB, 2 TiB)
  (patch 0037). The guest bundle takes its range from OpenContext, so it is unchanged.
- **M2 reached (2026-12-15).** With those, iOS boots on `gpu-host-metal` to the Lock Screen,
  the Home Screen and the App Library, and Stocks and Calendar open and draw.
- **0.3.0 released on Metal (2026-12-15).** The 49 system apps and 13 installed apps open on
  both backends with no gpu-host crash; the camera, Photos, Maps and Safari were checked in the
  app. What the app matrix found and patches 0038 to 0042 fix:
  - Metal makes a two-plane YCbCr or XR10 texture only over an IOSurface. An IOSurface made
    with the address-ranges key lies on the buffer's own bytes, with no copy (0039), and the
    IOSurface device caches are Shared on Metal so such a surface can lie on one (0040):
    Freeform's welcome video drew nothing before.
  - Metal on macOS refuses a library of an older format that names no platform until the
    device allows other platforms' libraries; the call had been lost with the old Metal
    platform (0041). Flutter apps stopped at their first frame.
  - Metal on macOS ends the process for a render target with a swizzle unless write swizzle is
    on, which the wire does not carry (0042): opening Camera ended gpu-host.
  - CPU: in the app, gpu-host on Metal takes about 1.9% at rest on the Home Screen (Vulkan:
    4.4%), 3.2 s in the 20 s after opening Health (4.6 s) and 0.8 s for News (1.8 s).
- **0.3.1 (2026-12-15).** A video in a Safari page restarted the Home Screen on both backends:
  Core Animation in backboardd found the device scaler (AppleM2ScalerCSCDriver) that fwprep lists
  for cameracaptured, sent the scaled video's frames to it, and aborted when IOSurfaceAccelerator
  could not open it. ikernel now shows that scaler only to programs told they run on the device
  (kernel/iokit.cpp, vt::told_virtual). The app carries only the Metal backend now: the Vulkan
  one, Mesa, KosmicKrisp and the Vulkan loader are gone from `Resources/gpu`.

## The design

A new crate in reims-vgpu, `reims-vgpu-metal`, with `MetalPlatform`: core's `Platform` and the
API's `ApiPlatform` over the host's real `MTLDevice`, through objc2.

- **One Metal call per platform method.** The trait already names each Metal selector, so most
  methods are a send. Exceptions are caught at each send by the existing message layer
  (D34, D35); a guest value Metal would abort on is checked first where Metal's abort would end
  gpu-host.
- **Guest memory.** Buffers over guest RAM are `newBufferWithBytesNoCopy:` over gpu-host's
  mapping of the guest RAM (one shared memory object, page aligned). Apple silicon's memory is
  unified and coherent, so the synchronization `RtPlatform` does for guest writes (`buffer.rs`,
  `copied.rs`) mostly goes away.
- **Surfaces.** Textures over iOS surfaces are linear textures over those buffers
  (`newTextureWithDescriptor:offset:bytesPerRow:`), within Metal's alignment rules; a surface that
  breaks them gets a private texture and copies, as today.
- **Shaders.** The guest's metallib goes to `newLibraryWithData:` as it is. No translation and no
  cache of our own: Metal's shader cache applies.
- **Capabilities.** Answered from the host device. The guest claims an A15 (Apple8); an M1 is
  Apple7, so `supportsFamily:` and the limits are the host's truth, as they should be.
- **Display.** The window draws the scanout into the `CAMetalLayer` gpu-host already hands over
  (patch `window-draw-into-a-CAMetalLayer...`), with a Metal blit, and keeps the present notice
  timing of patch 0028.
- **Choosing the backend.** A cargo feature builds the library on Metal; gpu-host links one or the
  other. During development both builds ship side by side and `CARRYSEED_GPU_BACKEND=metal|vulkan`
  picks one at start, for A/B comparisons. The release that makes Metal the default keeps Vulkan
  one more minor version as a fallback, then drops it with Mesa, KosmicKrisp and the loader.
- **What does not change.** iOS, `reims-graphics.bundle`, the wire, ikernel, gpu-host's protocol
  with ikernel, and reims-vgpu's core. Upstream fixes to the core still merge.

Rules that apply (AGENTS.md): the work is commits on the `idroid` branch of
`work/src/reims-vgpu`, exported with `scripts/gpu-sources.sh save` as patches under
`gpu/patches/reims-vgpu/`, one change a patch, under `GPL-2.0-or-later OR LGPL-3.0-or-later`.
Only Metal's public API; nothing of Apple's is read or committed.

## Milestones

Each ends with something that can be run and measured. The estimates are rough.

**M0: Baseline (a few days).** Before changing anything, measure today's path so gains can be
shown: frame times of swipes and scrolling, the first-open stall of 10 chosen apps, gpu-host's CPU
and GPU time at idle and in motion, rendering bugs known per app, the app's size. Write them in
`docs/mac-gpu.md`.

**M1: Spike, compute (1-2 weeks).** Crate skeleton; device, capabilities, command queues and
buffers, completion handlers; buffers over guest RAM; libraries from guest metallibs; compute
pipelines and the compute encoder.
Exit: the reims-vgpu tests of those pieces pass on `MetalPlatform`, and a guest compute test
runs in iOS. Also try render pipelines, function constants and dynamic libraries from iOS
metallibs, the biggest remaining unknowns.

**M2: Render, to the home screen (2-3 weeks).** Render passes and pipelines, textures, samplers,
depth and stencil, blits, heaps, events and shared events, textures over surfaces (YCbCr and XR10
included).
Exit: iOS boots to the home screen on `MetalPlatform`, and SpringBoard, Settings and Photos look
as on the Vulkan path.

**M3: Display and speed (about 1 week).** The window's present on Metal, the present notice
timing, no extra copy where a surface can be shown as it is.
Exit: swipes at 60 fps with no regression from M0, and first-open stalls measured against M0.

**M4: Coverage (3-4 weeks).** Indirect command buffers, argument buffers, resource IDs and GPU
addresses, raster order groups, tile and mesh shaders, rasterization rate maps, function tables,
the OpenGL ES renderer path, video. An app matrix (the system apps and common App Store apps),
each compared with the Vulkan path by screenshot.
Exit: no app worse than on Vulkan; the list of apps that got better.

**M5: Hardening and release (about 2 weeks).** Fault injection with the testkit's `Faults`; guest
values Metal aborts on never end gpu-host; memory pressure; M1 (Apple7) and a newer Mac both
tested. Release as 0.3 with Metal the default and Vulkan selectable; drop Vulkan in a later 0.3.x
once nothing needs it.

Total: about two to three months of steady work.

## Risks

| Risk | Mitigation |
|---|---|
| Something in iOS's system metallibs does not load on macOS (render, tile or mesh functions, binary archives for A15) | Tried in M1, before the bulk of the work; a binary archive falls back to AIR |
| A raw guest value makes Metal abort gpu-host, ending every app's graphics | The existing per-send exception catch; checks before sends Metal aborts on; fault injection in M5 |
| The guest expects A15 features an M1 lacks | Answer the host's real capabilities; the Vulkan path has the same limit today |
| Guest RAM mapping does not meet `newBufferWithBytesNoCopy:`'s alignment | It is one page-aligned shared memory object; offsets inside it use a buffer's offset |
| Two backends to keep during the change | Time-boxed: Vulkan stays only until M5's app matrix shows no regressions |

## Open questions

- Do render, tile and mesh functions, function constants and dynamic libraries from iOS
  metallibs work on macOS as compute did? (M1)
- Can the display show an iOS surface without a copy (an IOSurface over the guest's pages is not
  possible; a texture over the buffer may be)? (M3)
- How much of `RtPlatform`'s answer layer (`fault.rs`, `answers.rs`, `unbuilt.rs`) still has a
  job when real Metal answers? Probably little. (M1, M2)
