---
title: "Sileo on Carryseed: how packages and tweaks work, and how to use them"
slug: sileo-on-carryseed
authors: [everett]
tags: [release, packages]
date: 2026-12-15T23:00:00Z
---

<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

Carryseed 0.4 runs the [Sileo](https://getsileo.app/) package manager with rootless
[Procursus](https://github.com/ProcursusTeam/Procursus) packages, and loads tweaks into SpringBoard
and apps with [ElleKit](https://ellekit.space/). This post explains how it is built and how to use
it.

<!-- truncate -->

## Not a jailbreak

On an iPhone, Sileo needs a jailbreak: an exploit that breaks the kernel's protections. Carryseed
has no Apple kernel to break. Its kernel, `ikernel`, is its own, so it can simply provide what
package managers and tweaks need. No exploit, no protection bypass, nothing taken from jailbreak
tools.

Three rules shaped the design:

- **Off until you turn it on.** iOS starts exactly as before unless you ask for packages.
- **Nothing bundled.** Sileo and Procursus are not in the app. They are downloaded from their own
  projects when you turn them on, and checked against fixed SHA-256 hashes.
- **The rootless layout.** Everything lives under `/var/jb`, as on a rootless jailbroken iPhone,
  so the largest set of existing packages works as it is. It follows iDroid's rootless design
  ([tiann/iDroid#2113](https://github.com/tiann/iDroid/pull/2113)).

## The architecture

[![How Carryseed works, as of 0.4](/diagrams/architecture.svg)](pathname:///diagrams/architecture.svg)

The packages layer touches every part of Carryseed:

[![Packages and tweaks: the pieces, from the Mac app to iOS](/diagrams/packages-stack.svg)](pathname:///diagrams/packages-stack.svg)

1. **The Mac app.** Settings > Packages has two switches, Sileo and Tweaks. The app passes them to
   the VM when it starts iOS.
2. **`fwprep jb`.** On the first start with Sileo on, it downloads the Procursus rootless bootstrap
   and Sileo, checks their hashes, and unpacks them once into `/var/jb` on the data disk. It adds
   the few virtual packages dpkg expects to find on a phone. Later starts only refresh what
   Carryseed manages, so a package you removed stays removed.
3. **Stand-ins.** Some tools need things only a real iPhone has: `uicache` (refresh the Home
   Screen's icons), `sbreload`, `launchctl`, `ldrestart`, reboot. Carryseed puts its own versions
   in their place, which ask Carryseed's installer daemon in iOS to do the job. They are dpkg
   diversions, so upgrading a package installs its copy beside them, never over them.
4. **`ikernel`.** It runs `#!` scripts (dpkg's maintainer scripts are shell scripts), tells
   `installd` which process is calling, gives `/var/jb/var/mobile` to the mobile user, adds
   `/var/jb` to the `PATH`, and answers `kern.idroid.packages` so the helpers know what is on.
5. **Tweak loading.** With both switches on, when SpringBoard or an app starts, `ikernel` adds
   ElleKit's injector to its `DYLD_INSERT_LIBRARIES`, if ElleKit and a tweak are installed. A
   program setting that variable itself does not turn this on, and system daemons are left alone.
6. **Safe mode.** `ikernel` counts SpringBoard's crashes with tweaks loaded. After the second it
   starts SpringBoard without tweaks until iOS restarts, and records the tweak it suspects; the Mac
   app shows it.

[![Loading tweaks, and safe mode](/diagrams/tweaks.svg)](pathname:///diagrams/tweaks.svg)

Making apt and dpkg work also meant answering a few system calls more exactly as XNU does. These
fixes help every program, not only packages:

- `utimes` read Darwin's 32-bit microseconds as 64-bit, so dpkg failed to set file times.
- `kern.ngroups` was missing, so apt could not drop to its `_apt` user and crashed.
- Lookups other than IPv4 addresses (SRV, TXT, MX) found nothing. apt asks for SRV records first.
  They now go to the Mac's DNS servers and come back unchanged.

[![Packages and tweaks: turn on, download, install, tweaks](/diagrams/packages.svg)](pathname:///diagrams/packages.svg)

## How to use it

1. In Carryseed, open **Settings** (Command-comma) > **Packages** and turn on **Sileo**. Confirm,
   then choose **Restart iOS**.
2. The first start downloads about 24 MB and unpacks it. Sileo then appears on the Home Screen,
   with the Procursus, Chariz and Havoc repositories. Add others in **Sources**.
3. Install, upgrade and remove packages as on a phone. **Reboot Device** in Sileo restarts
   SpringBoard and the apps, not Linux. The number next to a source counts the packages you have
   installed from it, so 0 is normal at first.
4. For a shell, install a terminal such as NewTerm. It has the Procursus tools: `apt`, `dpkg`,
   `zsh` and the usual utilities.
5. For tweaks, turn on **Tweaks** (it needs Sileo on) and restart iOS. In Sileo, add
   `https://ellekit.space/`, install **ElleKit**, then the tweaks you want, and restart
   SpringBoard.
6. If a tweak keeps crashing SpringBoard, safe mode starts it without tweaks and Carryseed names
   the suspect. Remove or update it in Sileo and restart iOS.

Turning a switch off keeps what is installed. Since 0.4.1, **Remove Packages…** (with Sileo off)
deletes `/var/jb`, the downloads and the apps the packages brought, and leaves your own apps and
data alone. To start over completely, **Reset iOS…** in Settings erases all of iOS's data.

## Limits

Only rootless packages are supported here; rootful ones are not. (Since 0.5, RootHide packages are a second choice: see [Carryseed 0.5](/blog/roothide-on-carryseed).) Carryseed adds no way to
hide tweaks from apps that look for them, and its default sources are open ones. Tweaks that need
hardware Carryseed does not have (cellular, Face ID) do not work.

The full guide is [Packages and tweaks](/docs/packages/), and the 0.4.0 release is
[on GitHub](https://github.com/everettjf/carryseed/releases/tag/v0.4.0).
