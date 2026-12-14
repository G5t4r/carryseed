# SPDX-License-Identifier: GPL-3.0-or-later
# The builder of the GPU host for Linux (scripts/build-gpu-linux.sh): Debian 12 as the runtime
# image is, so what it builds runs there; Rust through rustup (the reims-vgpu working copy names
# its toolchain), and the X11 and Wayland headers SDL, which reims-vgpu's window crate builds,
# looks for.
FROM debian:bookworm
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
      curl ca-certificates build-essential pkg-config git clang lld cmake ninja-build python3 \
      libclang-dev libvulkan-dev libx11-dev libxext-dev libxcursor-dev libxi-dev libxrandr-dev \
      libxss-dev libxtst-dev libxfixes-dev libxinerama-dev libxkbcommon-dev libwayland-dev \
      libwayland-bin wayland-protocols libdecor-0-dev libdrm-dev libgbm-dev libgl-dev libegl-dev \
      libudev-dev libdbus-1-dev \
    && rm -rf /var/lib/apt/lists/*
RUN curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain none
ENV PATH=/root/.cargo/bin:$PATH
