<h1 align="center">Pipsill</h1>

<p align="center">
  Run the user space of an unmodified iOS on an Apple Silicon Mac.<br>
  No CPU emulation. Based on <a href="https://github.com/tiann/iDroid">iDroid</a>.
</p>

<p align="center">
  <a href="#getting-started">Getting started</a> ·
  <a href="PLAN.md">Plan and roadmap (Chinese)</a> ·
  <a href="KNOWN-ISSUES.md">Known issues</a> ·
  <a href="tools/mac-panel/README.md">mac-panel</a>
</p>

---

## Thanks to iDroid

Pipsill exists because of [iDroid](https://github.com/tiann/iDroid) by
[tiann](https://github.com/tiann) and its contributors. Everything that makes iOS run here comes
from it: `ikernel`, which stands in for Apple's XNU kernel and answers every system call iOS
makes; `fwprep`, which prepares the firmware; and the Docker setup Pipsill runs on. Thank you for
building it and publishing it under the GPL. Their full history is kept in this repository, and
each commit keeps its author.

## An independent fork

Pipsill brings iDroid's work from Android phones to desktop computers. It changes the kernel,
the firmware tools and the Docker setup, and adds desktop clients, so these changes are too
large and too specific to go back upstream. Pipsill therefore develops on its own as an
independent fork. It picks up upstream fixes when they matter here, and it is not iDroid: please
report problems with Pipsill here, not to iDroid.

> **Work in progress.** Pipsill contains no Apple software: the container downloads the
> firmware directly from Apple's servers.

## Platforms

| Platform | Status |
| --- | --- |
| **Apple Silicon Mac** | Works. iOS runs in an arm64 Linux VM through Docker (OrbStack, Docker Desktop or Colima), drawn on the CPU, shown by the native `mac-panel` app. |
| **Windows on ARM** | Planned, not started: there is no ARM Windows device to develop and test on yet. Work will start once one is available. |

## What it can do

- iOS 27.2.1 (iPhone 14) boots to the Home Screen in under 10 seconds after the first setup.
- A native Mac window (`mac-panel`): touch with the mouse, pinch with Option-drag, scroll,
  your Mac's keyboard as a hardware keyboard, Home / power / volume buttons, sound through the
  Mac's speakers, and a settings window for the battery level and charging.
- Internet access, including Safari pages.
- A web viewer at `http://127.0.0.1:8080` for a quick look in a browser.

Graphics are drawn on the CPU at up to 30 frames a second; apps that need Metal do not work yet.
See [PLAN.md](PLAN.md) for measurements and [KNOWN-ISSUES.md](KNOWN-ISSUES.md) for what does not
work.

## Getting started

You need an Apple Silicon Mac with Xcode (or its Command Line Tools), a Docker runtime with at
least 8 GB of memory given to its VM (12 GB recommended), and about 40 GB of free disk.

1. Build and start iOS. The first start downloads the firmware (~11 GB, resumable) from Apple's
   servers into a Docker volume, prepares it, and sets up iOS (a few minutes):

   ```sh
   docker compose up --build
   ```

2. Build and open the Mac app:

   ```sh
   tools/mac-panel/build.sh
   ```

   ```sh
   open build/mac-panel/Pipsill.app
   ```

Networking, sound and app installation use small helpers that run inside iOS; they need the iOS
SDK to build. See step 3 of [PLAN.md](PLAN.md) and [docker-compose.yml](docker-compose.yml).

## Roadmap

| Version | Goal |
| --- | --- |
| 0.0.1 | First complete run on a Mac (done) |
| 0.0.2 | The built-in apps open and work |
| 0.0.3 | Install your own `.ipa` apps |
| 0.0.4 | Wallpaper and the rest of the look |
| **0.1.0** | **First public release** |
| 0.2.0 | Loading plugins into apps, for learning how tweaks work |

Details are in section 8 of [PLAN.md](PLAN.md).

## How it works

iPhones and Apple Silicon Macs share the arm64 architecture, so only the kernel is replaced:

- **`ikernel` plays XNU.** Every system call iOS makes is intercepted via Linux `seccomp` and
  answered by `ikernel` (BSD calls, Mach IPC, IOKit, and more).
- **Real processes.** Each iOS process is a Linux process in the container, sharing kernel
  state through shared memory.
- **Hardware described, not emulated.** The display, touch, keys, speaker and battery are
  exposed to iOS as its own devices and connected to the Mac over local links.

For details see [docs/architecture.md](docs/architecture.md) (iDroid's, which Pipsill shares).

## Documentation

| Document | Contents |
| --- | --- |
| [PLAN.md](PLAN.md) | Pipsill's design on the Mac, measurements, milestones and roadmap (Chinese) |
| [tools/mac-panel/README.md](tools/mac-panel/README.md) | The Mac app: building, controls, battery settings |
| [docs/building.md](docs/building.md) | Building from source and host-side firmware setup |
| [docs/development.md](docs/development.md) | Tests, `ikernel` options, panel and audio tools, debugging |
| [docs/architecture.md](docs/architecture.md) | System internals and host links |
| [KNOWN-ISSUES.md](KNOWN-ISSUES.md) | Known issues |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Licensing rules, DCO sign-off and clean-room policy |

The Android app (`app/`) and the GPU path (`gpu/`) are iDroid's and are kept as they are; Pipsill
does not build or ship them.

## Legal

Pipsill is an independent project, not affiliated with or endorsed by Apple, Google, or the
iDroid project. iOS, iPhone and Mac are trademarks of Apple Inc.

This repository contains no firmware and no code of Apple's. `kernel/gen/` holds names of
system calls and MIG routines taken from the tables in Apple's open-source XNU;
`gpu/bundle/compat/` declares a few calls and records as those sources give them, and names
one class of the firmware's IOGPU framework, for the link.

## License

Copyright (C) 2026 the iDroid authors and the Pipsill contributors (each commit's author, in
the git history).

Pipsill is free software: you can redistribute it and/or modify it under the terms of the GNU
General Public License as published by the Free Software Foundation, either version 3 of the
License, or (at your option) any later version ([LICENSE](LICENSE)). It is distributed in the
hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. Each source file names its license on its
first line (`SPDX-License-Identifier`).

As iDroid's license asks under section 7(e) of the GPL, Pipsill does not use the name "iDroid"
or its picture as its own ([TRADEMARKS.md](TRADEMARKS.md)); the name appears here only to say
where Pipsill comes from.

Other people's work in the repository stays under its own license:

- `gpu/patches/` holds changes to `reims-vgpu` and `metal2vulkan`, which are their authors'
  under the GNU GPL (version 2 or later) or LGPL (version 3 or later); the patches, and
  `gpu/bundle/compat/`, carry those licenses (`GPL-2.0-or-later OR LGPL-3.0-or-later`).
- `tools/fwprep/aea/` is blacktop's, under the MIT license
  ([its LICENSE](tools/fwprep/aea/LICENSE)).

Contributions are under the license of the files they change, signed off under the Developer
Certificate of Origin: [CONTRIBUTING.md](CONTRIBUTING.md).
