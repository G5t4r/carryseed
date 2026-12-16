<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# How it works

Carryseed runs the user space of Apple's unmodified iPhone firmware on an Apple Silicon Mac. There
is no CPU emulation and no iOS kernel. This page explains the ideas; the
[architecture](mac-architecture.md) page shows the pieces on the Mac and how they connect.

## Only the kernel is replaced

iPhones and Apple Silicon Macs use the same instruction set, arm64. iOS's programs (SpringBoard,
the system daemons, the built-in apps, the apps you install) are ordinary arm64 code, so the Mac's
CPU can run them directly. What they cannot do on their own is talk to a kernel: every file they
open, every message they send and every thread they start goes through system calls to XNU,
Apple's kernel.

Carryseed keeps all of iOS's code and replaces only that kernel, with `ikernel`, a clean-room
program that answers system calls the way XNU does. `ikernel` comes from
[iDroid](https://github.com/tiann/iDroid), which built it to run iOS on Android phones.

## Why a Linux VM

`ikernel` relies on Linux to catch iOS's system calls and to run iOS's processes, and it cannot
run as an ordinary macOS program instead:

![Why iOS runs in a Linux VM: address ranges, code signing, and svc #0x80](../site/static/diagrams/why-vm.svg)

## Catching every system call

iOS runs inside a small Linux virtual machine. Each iOS process is a Linux process, started by
`ikernel` with a `seccomp` filter. When iOS code makes a system call (`svc #0x80`), Linux does not
know it and stops the process with a signal. `ikernel`'s handler reads the call's number and
arguments from the registers, does what XNU would do, writes the result back, and the program
continues as if XNU had answered.

![One system call: svc #0x80, trapped by seccomp, answered by ikernel, result back in the registers](../site/static/diagrams/system-call.svg)

## Playing XNU

XNU is more than Unix calls, and iOS uses all of it:

- **BSD calls**: files, sockets, processes, signals, `sysctl`. Paths are mapped onto the iOS file
  system prepared on the data disk.
- **Mach**: ports, messages and the MIG interfaces built on them, which almost every iOS service
  uses to talk to the others (`launchd`, `notifyd`, `configd`…).
- **kqueue and workqueues**: the event loops and thread pools behind libdispatch.
- **IOKit**: the device registry, built from the firmware's own device tree, with the devices
  Carryseed provides answering iOS's drivers' clients.
- **IOSurface**: shared images, the way frames move between apps, the display server and the GPU.

State that XNU keeps for the whole system (ports, messages, processes, surfaces) lives in one
shared memory area, so every iOS process sees the same kernel.

## The firmware, from Apple

Carryseed contains no Apple software. On first start it downloads the iPhone firmware (IPSW, about
11 GB) from Apple's servers. `fwprep` then unpacks its disk images, prepares the dyld shared cache
(with a few small patches where iOS would ask for hardware that is not there), builds the IOKit
registry from the device tree, and creates the Data volume. The first boot then sets up the
built-in apps.

## Drawing with the Mac's GPU

iOS's Metal framework loads a Metal driver that Carryseed provides for the guest. Instead of a GPU,
that driver talks to `ikernel`, which passes each Metal call over vsock to `gpu-host`, a program on
the Mac. `gpu-host` runs the call on the Mac's own Metal. Shaders arrive as iOS compiled them, and
the Mac's Metal loads them as they are: both sides are Metal on Apple GPUs, so nothing is
translated (since 0.3). The frames iOS shows go straight into the app's window.

![How a frame reached the screen in 0.1, 0.2 and 0.3](../site/static/diagrams/frame-path.svg)

OpenGL ES runs on the firmware's own OpenGL-on-Metal layer. Video is decoded and encoded by the
Mac's VideoToolbox. More in [The Mac GPU path](mac-gpu.md) and [The Metal backend](metal-backend-plan.md).

## Hardware described, not emulated

iOS expects a phone: a display, a touch screen, buttons, a speaker, a battery, a camera, a location.
Carryseed describes each one to iOS as the device it expects, and connects it to the Mac: the
window is the display, the mouse and trackpad are touch, the Mac's keyboard is a hardware keyboard,
the speaker is the Mac's sound, and the camera and location come from the Mac.

## What it cannot do

Some things need a real iPhone's hardware or Apple's servers to trust it: Apple Account sign-in
(so the App Store and iCloud), FairPlay (so encrypted App Store apps and Weather's forecasts),
cellular, Face ID. The full list is in [KNOWN-ISSUES.md](../KNOWN-ISSUES.md).

For ikernel's internals in depth, see [architecture.md](architecture.md) (iDroid's, which Carryseed
shares; its parts about the Android app do not apply).
