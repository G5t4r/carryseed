#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# The GPU path for the Mac's Linux (Docker, the built-in VM): reims-vgpu's host library, its
# shader compile helper and gpu-host built for Linux arm64 in Docker, and the guest's Metal
# bundle, into build/gpu-linux. There is no GPU there: the library runs on lavapipe, Mesa's
# Vulkan on the CPU, which the runtime image carries, and ikernel gives the device only to the
# programs that need Metal (docker/entrypoint.sh). Needs the sources (scripts/gpu-sources.sh
# reims-vgpu metal2vulkan), Docker, and the iOS SDK for the bundle. The first build takes a long
# while; Cargo's files are kept in the Docker volumes carryseed-gpu-*.
set -eu
. "$(dirname "$0")/../gpu/env.sh"
OUT=$REPO/build/gpu-linux
gpu_check_m2v
"$REPO/scripts/build-gpu.sh" bundle
export DOCKER_DEFAULT_PLATFORM=linux/arm64
docker build -q -t carryseed-gpu-builder "$REPO/gpu/linux" >/dev/null
rm -rf "$OUT" && mkdir -p "$OUT/bin" "$OUT/lib"
docker run --rm -v "$GPU_SRC:/src" -v "$REPO:/repo:ro" -v "$OUT:/out" \
    -v carryseed-gpu-target:/target -v carryseed-gpu-cargo:/root/.cargo/registry \
    -v carryseed-gpu-rustup:/root/.rustup -e CARGO_TARGET_DIR=/target -w /src/reims-vgpu \
    carryseed-gpu-builder bash -euc '
cargo rustc --release -p reims-vgpu-c --lib --crate-type cdylib --no-default-features --features vulkan \
    -- -C link-arg=-Wl,-soname,libreims_vgpu.so
cargo build --release -p reims-vgpu-c -p reims-vgpu-vulkan --no-default-features \
    --features reims-vgpu-c/vulkan --bin reims-vgpu-compile
strip -o /out/lib/libreims_vgpu.so /target/release/libreims_vgpu_c.so
strip -o /out/bin/reims-vgpu-compile /target/release/reims-vgpu-compile
R=/src/reims-vgpu
clang++ -std=c++17 -O2 -Wall -Wextra -Werror -Wno-unused-parameter \
    -I $R/crates/reims-vgpu-c/include -I $R/crates/reims-vgpu-graphics/include -I $R/guest/kext/src \
    -I /repo/kernel /repo/gpu/host/gpu-host.cpp -o /out/bin/gpu-host -L /out/lib -lreims_vgpu -lpthread -ldl \
    -Wl,-rpath,"\$ORIGIN/../lib:\$ORIGIN"
strip /out/bin/gpu-host
for p in reims-vgpu metal2vulkan; do
    echo "== $p"; cat /src/$p/LICENSE; echo
done > /out/LICENSES.txt
'
cp -R "$GPU_OUT/bundle/reims-graphics.bundle" "$OUT/"
echo "built $OUT"
