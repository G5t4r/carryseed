---
title: "From iDroid to the Mac's Metal: Carryseed up to 0.3"
slug: carryseed-up-to-0-3
authors: [everett]
tags: [history, gpu]
date: 2026-12-15T20:00:00Z
---

<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

Carryseed runs Apple's unmodified iPhone firmware on an Apple Silicon Mac. This post tells how it
got from a fork of an Android project to iOS drawing on the Mac's own Metal, in three releases:
0.1, 0.2 and 0.3.

<!-- truncate -->

## Where it starts: iDroid

[iDroid](https://github.com/tiann/iDroid), by tiann and contributors, runs iOS's user space on
arm64 Android phones. Its heart is `ikernel`, a clean-room stand-in for XNU: every system call an
iOS program makes is caught by Linux's `seccomp` and answered by `ikernel` as Apple's kernel would
answer it. `fwprep` prepares the firmware downloaded from Apple. On Android, iOS's Metal calls were
translated to Vulkan to reach the phone's GPU.

[![One system call: svc #0x80, trapped by seccomp, answered by ikernel, the result back in the registers](/diagrams/system-call.svg)](pathname:///diagrams/system-call.svg)

An Apple Silicon Mac is an even better host on paper: the same arm64 CPU, and a GPU that speaks
Metal natively. Carryseed began on 2026-12-13 to bring iDroid's work there (it was called Pipsill
for its first day).

## Why a Linux VM

The first question was whether `ikernel` could run as an ordinary macOS program. It cannot, for
three reasons:

- **Addresses.** iOS needs fixed address ranges and a commpage that, in a macOS process, macOS's
  own shared cache and commpage already occupy.
- **Code signing.** Without turning off SIP, the firmware's shared cache, prepared by `fwprep`,
  cannot be mapped as executable from a file.
- **The same system call instruction.** On macOS, `svc #0x80` is the Mac's own system call, and
  macOS has no `seccomp` to catch it. A single missed call would go straight to the Mac's kernel.

[![Why iOS runs in a Linux VM: address ranges, code signing, and svc #0x80](/diagrams/why-vm.svg)](pathname:///diagrams/why-vm.svg)

So Carryseed takes Linux along: iOS runs inside a small arm64 Linux VM, where `ikernel` works as it
does on a phone, and a native Mac app shows the screen and passes touch, keys and sound across.

Every release since has changed how a frame gets from iOS to the window:

[![How a frame reached the screen in 0.1, 0.2 and 0.3](/diagrams/frame-path.svg)](pathname:///diagrams/frame-path.svg)

## 0.1: iOS on the Mac, on the CPU

The first internal milestones got iOS to the Home Screen on the Mac, opened every built-in app,
installed `.ipa` files, and fixed the wallpaper and the glass materials iOS draws everywhere. Some
of those fixes were needed only because there was no GPU yet: without Metal, the glass had to be
painted flat.

[0.1.0](https://github.com/everettjf/carryseed/releases/tag/v0.1.0), the first public release,
carried its own VM (Apple's Virtualization framework, Debian 12, Linux 6.12), so nothing else had
to be installed. It was signed, notarized and on Homebrew. But iOS drew on the CPU, at up to 30
frames a second, and apps that need Metal (Maps, Weather, Games, Measure) did not work.

## 0.2: reaching the Mac's GPU

The GPU's problem was a wall, not speed: iOS ran inside the VM and the GPU was outside it. iDroid's
GPU path shares memory between the guest and the GPU host, and a Virtualization framework VM's
memory cannot be mapped by another Mac process.

[0.2](https://github.com/everettjf/carryseed/releases/tag/v0.2.0) changed the VM. Carryseed now
starts Linux with libkrun on Apple's Hypervisor framework, whose guest memory is ordinary shared
memory that `gpu-host`, a program on the Mac, maps too. iOS's Metal calls go from `ikernel` over
vsock to `gpu-host`, and frames go straight into the window with no copy back through the VM.
Video is decoded and encoded by the Mac's VideoToolbox, and apps that need Metal, Maps first among them, came to life.

At first this path still went through Vulkan: `gpu-host` used iDroid's metal2vulkan and Mesa's
KosmicKrisp (Vulkan on Metal). From 0.2.1 the GPU became the only way Carryseed runs: the CPU
renderer and the old VM were removed, and Carryseed needs macOS 27. The 0.2.x patch releases opened
all 49 built-in apps on the GPU one by one, and made installing apps good: a queue with progress, a
clear message for encrypted App Store apps, uninstall and update, and a proper iOS shutdown.

## 0.3: Metal straight to Metal

On a Mac, translating Metal to Vulkan and back to Metal buys nothing. Two findings made skipping it
possible:

- **The wire already carries Metal.** The guest's driver sends one message per Metal call, with
  its own values, and shaders arrive as iOS's compiled metallibs.
- **macOS's Metal runs iOS's metallibs.** A shader compiled for iOS loads on macOS's Metal and
  computes the right answer.

So `gpu-host` got a Metal backend that runs each call on the Mac's Metal as it is. In
[0.3](https://github.com/everettjf/carryseed/releases/tag/v0.3.0), apps finish drawing their first
screen about a quarter sooner, the slowest frames while scrolling are shorter, and `gpu-host` uses
about half the CPU (2% with the Home Screen at rest). All 49 built-in apps and 13 installed apps
(WeChat, QQ, Weibo, Xiaohongshu, X, Reddit, Obsidian, Goodnotes and more) open with no GPU crash.

[0.3.1](https://github.com/everettjf/carryseed/releases/tag/v0.3.1) removed the Vulkan path from
the app, fixed a Safari video that restarted the Home Screen, made camera recordings save, and woke
a locked iOS when you open an app from the Mac.

The details are in [How it works](/docs/how-it-works/), [The Mac GPU path](/docs/mac-gpu/) and
[The Metal backend](/docs/metal-backend/).

## Where it stands

[![How Carryseed works, as of 0.4](/diagrams/architecture.svg)](pathname:///diagrams/architecture.svg)

## Next

With the platform in place, 0.4 turned to what people do with an iPhone they control: packages and
tweaks. That is the [next post](./2026-12-15-sileo-on-carryseed.md).
