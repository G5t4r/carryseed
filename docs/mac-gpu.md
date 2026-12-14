<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# A Metal device for iOS on the Mac

On the Mac, iOS runs in a Linux VM (Virtualization.framework) and gets no GPU:
`MTLCreateSystemDefaultDevice()` returns nil. That one gap is why the Camera shows no picture
(`FigCapturePreviewSinkPipeline` asks `+[FigMetalContext metalDevice]` first and builds nothing
without one; Photo mode then aborts with "Output can't be nil"), why Maps' map is grey, and why
Games, Measure and Apple Vision Pro do not start.

**Status (0.1.6):** option A below is in. `scripts/build-gpu-linux.sh` builds the host for
Linux into `build/gpu-linux`; the runtime image has lavapipe (Mesa 25.0 from Debian 12's
backports); `docker/entrypoint.sh` starts the host and boots with `--gpu-only cameracaptured`.
`metaltri` passes on it, and the Camera shows its preview and takes photos. The host holds about
1.4 GiB once cameracaptured has compiled its kernels, and does next to no work while the preview
runs.

## What exists

On Android, iOS's Metal loads reims-vgpu's guest driver (`reims-graphics.bundle`); ikernel carries
its accelerator calls over `--gpu SOCKET` (`kernel/gpu_link.h`) to `gpu-host`, which runs them on
Vulkan through metal2vulkan. The link needs **shared memory** between ikernel and the host: the
region's file comes over `SCM_RIGHTS` and both map it (the control ring, the blocks). Showing
frames from the host (`kPresent`) and surfaces in place (`kSurfaceRam`) are optional: a host that
answers `kIOReturnUnsupported` has ikernel show the surface's pages itself, as today.

`gpu-host.cpp` itself is plain POSIX; only `display_out.hpp` (AHardwareBuffer, AImageReader) is
Android's. reims-vgpu is a Linux program first (the Android port is a mechanical step,
`android-as-linux.py`), and it runs on lavapipe, Mesa's CPU Vulkan driver (reims-ctl pins VMs to
it; its accuracy ledger measures it).

## Options

| | How | Real GPU | Effort | Verdict |
| --- | --- | --- | --- | --- |
| A | Inside the VM: reims-vgpu + metal2vulkan for `aarch64-unknown-linux-gnu`, on **lavapipe**; `gpu-host` built for Linux with no display output | no (CPU) | small: days | **first step** |
| B | `gpu-host` on the Mac (reims-vgpu on Mesa's KosmicKrisp or MoltenVK), ikernel reaching it over vsock | yes | large | blocked: Virtualization.framework gives the app no memory it shares with the guest, and the link needs it |
| C | Change the VMM: Hypervisor.framework with virtio-gpu (Venus, Vulkan to the Mac's Metal), as libkrun/krunkit do; then A's stack on the VM's real Vulkan | yes | very large (a new VMM under the app) | later |

Virtualization.framework's graphics device for Linux guests is a 2D scanout; it has no 3D or
Vulkan path, so a real GPU in the VM means C (or a Mac-side host with shared memory, which only a
VMM of our own gives, i.e. C again).

## A in detail

1. Build reims-vgpu's host library and `reims-vgpu-compile` for `aarch64-unknown-linux-gnu`
   (`scripts/build-gpu.sh lib` with a Linux target, in the Docker builder).
2. Build `gpu-host` for Linux with `display_out.hpp` replaced by a stub: `kPresent` and
   `kSurfaceRam` answer `kIOReturnUnsupported`.
3. Add `mesa-vulkan-drivers` (lavapipe) to the runtime image; check metal2vulkan's floor accepts
   it (it does on x86-64 per reims-vgpu's docs; check on arm64).
4. Start `gpu-host` in `docker/entrypoint.sh` / `vm/init`, put the bundle in the root, boot with
   `--gpu`.

**Cost of the CPU.** Everything Metal draws then rasterizes on lavapipe. The window server and
apps already draw on Core Animation's own CPU renderer, which is likely faster than Metal on
lavapipe, so keep them there and give the device only to the processes that need it. ikernel has
`--gpu-not NAME` (deny); this needs the converse, `--gpu-only NAME` (allow), so that
`cameracaptured` (and Camera, Maps, …) get the device and backboardd keeps the CPU path. Watch
`cameracaptured`'s start: it compiles some 470 video pipelines (`scripts/boot-gpu.sh`), which on
lavapipe means LLVM compiles at boot.

**First milestone:** `tests/guest` `metaltri` passes in Docker on lavapipe
(`scripts/test-gpu.sh /usr/local/bin/metaltri`). **Second:** the Camera's preview shows the movie
from Settings > Device > Camera, with `--gpu-only cameracaptured`. Measure the frame rate before
deciding which apps get the device by default.

## Sources

- reims-vgpu's README, `docs/video/bugs.md` (lavapipe pinning), `docs/accuracy-ledger.md`
- [Mesa: Virtio-GPU Venus](https://docs.mesa3d.org/drivers/venus)
- [Apple: Virtualization](https://developer.apple.com/documentation/virtualization)
