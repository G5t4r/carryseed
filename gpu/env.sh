# SPDX-License-Identifier: GPL-3.0-or-later

# Sourced by the GPU scripts (bash): where things are.
#   IDROID_GPU_SRC  the directory holding the reims-vgpu and metal2vulkan working copies,
#                   side by side (default work/src; scripts/gpu-sources.sh makes them)
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
GPU_SRC=${IDROID_GPU_SRC:-$REPO/work/src}
RVG=$GPU_SRC/reims-vgpu
M2V=$GPU_SRC/metal2vulkan
GPU_OUT=$REPO/build/gpu

# The metal2vulkan working copy's directory name: reims-vgpu's patch series points Cargo at
# ../metal2vulkan/crates/…, so a copy under any other name makes Cargo fall back to the
# pinned git source and build the unpatched library. The build succeeds and the library
# installs; the runtime then refuses a device the patch took. Say so when the build asks
# for it (scripts/build-gpu.sh), not here: this file is sourced before the working copies
# are made, so the directory is not there yet.
gpu_check_m2v() {
    [ -d "$M2V" ] && return 0
    echo "gpu: the metal2vulkan working copy is not where the build expects it:" >&2
    echo "gpu:   $M2V does not exist." >&2
    for d in "$GPU_SRC"/*; do
        [ -d "$d" ] || continue
        case "$(basename "$d")" in
            metal2vulkan*) echo "gpu:   $d looks like it." >&2 ;;
        esac
    done
    echo "gpu:   The name matters: reims-vgpu's patch series points Cargo at" >&2
    echo "gpu:   ../metal2vulkan/crates/…, and with any other name Cargo builds the" >&2
    echo "gpu:   pinned git source instead of the patched working copy." >&2
    echo "gpu:   Rename it to metal2vulkan, or point IDROID_GPU_SRC at its parent." >&2
    return 1
}
