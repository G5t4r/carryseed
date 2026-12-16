<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Packages and tweaks (Sileo)

Since 0.4, Carryseed can run the [Sileo](https://getsileo.app/) package manager with rootless
[Procursus](https://github.com/ProcursusTeam/Procursus) packages, and load tweaks into SpringBoard
and apps with [ElleKit](https://ellekit.space/). It is what a jailbroken iPhone offers, the
rootless way, without a jailbreak: Carryseed's kernel is its own, so there is nothing to break.
Both parts are off until you turn them on.

![Packages and tweaks: turn on Sileo, Carryseed downloads the Procursus bootstrap and Sileo and checks them, unpacks them into /var/jb, and with Tweaks on ElleKit loads tweaks into SpringBoard and the apps](../site/static/diagrams/packages.svg)

## The two switches

Open **Settings** (Command-comma) in Carryseed and choose **Packages**. There are two switches,
both off by default:

| Switch | What it does |
| --- | --- |
| **Sileo** | Installs Sileo and the Procursus packages in `/var/jb` (apt, dpkg, a shell and the usual tools). |
| **Tweaks** | Loads the tweaks you install into SpringBoard and the apps. It can be turned on only while Sileo is on. |

Each asks before it turns on. A change applies when iOS restarts: the tab offers **Restart iOS**.
Turning Sileo off turns Tweaks off too.

## Set up Sileo

1. In **Settings > Packages**, turn on **Sileo** and confirm, then choose **Restart iOS**.
2. On that start, Carryseed downloads the Procursus bootstrap and Sileo (about 24 MB) from their
   projects and checks each file against a fixed SHA-256. Nothing of theirs ships inside the
   app. The download happens once; if it is interrupted, the next start goes on with it.
3. Sileo appears on the Home Screen. It starts with the Procursus, Chariz and Havoc
   repositories; add others in Sileo's **Sources**.
4. Install, upgrade and remove packages as on a phone. Sileo's **Reboot Device** restarts
   SpringBoard and the apps, not Linux.

The number next to a source in Sileo is how many of its packages are installed, so 0 is normal for
a source you have not used yet.

To get a shell, install a terminal app such as NewTerm from a source that offers it. Its shell has
the Procursus tools in its `PATH` (`apt`, `dpkg`, `zsh`, the core utilities).

## Use tweaks

1. With Sileo on, turn on **Tweaks** in **Settings > Packages** and confirm, then restart iOS.
2. In Sileo, add the ElleKit repository `https://ellekit.space/` and install **ElleKit**.
3. Install the tweaks you want, and restart SpringBoard (Sileo offers it after installing).

Tweaks are loaded into SpringBoard and into apps: the built-in apps, the apps you install and those
under `/var/jb/Applications`. They are not loaded into system daemons.

### Safe mode

![Loading tweaks, and safe mode](../site/static/diagrams/tweaks.svg)

Tweaks are other people's code, and a broken one can crash SpringBoard. If SpringBoard crashes twice
with tweaks loaded, Carryseed starts it without tweaks until iOS restarts, and shows which tweak it
suspects. Remove or update that tweak in Sileo, then restart iOS to load tweaks again. ElleKit's own
safe mode works too.

## Turn it off

Turning a switch off keeps what is installed: Sileo's packages stay in `/var/jb`, and turning it on
again finds them as you left them (a package you removed stays removed). With Sileo off, iOS starts
as it would without it.

### Remove the packages

To delete them for good (since 0.4.1), turn Sileo off, then click **Remove Packages…** on the same
tab and confirm. The next start of iOS:

- deletes `/var/jb`: every package and tweak, Sileo and its sources, and the dpkg database, along
  with the downloaded bootstrap and Sileo;
- takes the apps the packages brought (Sileo, a terminal) off the Home Screen, with their data.

Your own apps, their data and iOS's settings stay. Settings files that tweaks wrote into iOS's
preferences (`/var/mobile/Library/Preferences`) stay too: they are not in any package's file list,
so Carryseed cannot tell them apart, and without the tweaks they do nothing. The removal cannot be
undone; turning Sileo on again starts from a fresh download. Until iOS restarts, **Keep Packages**
takes the choice back. If a removal is cut short (the Mac sleeps or loses power), the next start
finishes it.

To erase all of iOS's data instead, use **Reset iOS…** in Settings.

## How it works

![Packages and tweaks: the pieces, from the Mac app to iOS](../site/static/diagrams/packages-stack.svg)

- **Downloads, not bundles.** The first start with Sileo on runs `fwprep jb`: it downloads the
  Procursus rootless bootstrap and Sileo to the data disk, checks the pinned SHA-256s, and unpacks
  them once into `/var/jb` (`/private/var/jb` on iOS's data volume). Later starts only refresh the
  few files Carryseed manages.
- **Stand-ins that survive upgrades.** Some tools ask for things only a real iPhone has, such as
  `uicache`, `sbreload`, `launchctl` and `ldrestart`. Carryseed puts its own versions in their
  place, which ask the iOS installer daemon (`idroid-installd`) to do the job. They are registered
  as dpkg diversions, so a package upgrade installs the package's copy beside them instead of over
  them.
- **What the kernel adds.** `ikernel` runs `#!` scripts (dpkg's maintainer scripts), tells
  `installd` who is calling (`LOCAL_PEERPID`), gives `/var/jb/var/mobile` to the mobile user, puts
  `/var/jb` in the `PATH` and reports the switches as `kern.idroid.packages`.
- **How tweaks get in.** With both switches on, when SpringBoard or an app starts, `ikernel` adds
  ElleKit's injector to its `DYLD_INSERT_LIBRARIES`, if ElleKit and at least one tweak are
  installed. A program that sets `DYLD_INSERT_LIBRARIES` itself does not turn this on. `ikernel`
  counts SpringBoard's crashes with tweaks loaded and, after the second, starts it without them
  (safe mode), noting the suspected tweak for the Mac app.
- **The network.** apt looks up SRV records before downloading. Carryseed's DNS helper in iOS
  passes such questions to the Mac's DNS servers, so they get real answers.

This follows iDroid's rootless design ([tiann/iDroid#2113](https://github.com/tiann/iDroid/pull/2113)).

## Limits

- Only the rootless layout (`/var/jb`) is supported. Rootful packages and roothide packages are
  not.
- Carryseed has no feature to hide tweaks or `/var/jb` from apps that look for them.
- The default sources are open ones. Add any others yourself.
- iOS is not a phone here: tweaks that need hardware Carryseed does not have (cellular, Face ID,
  the Secure Enclave) do not work.
