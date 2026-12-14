<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Carryseed user guide

Carryseed runs the user space of an unmodified iOS firmware (iOS 27.2.1, iPhone 14) on an
Apple Silicon Mac, in its own Linux virtual machine, with no CPU emulation. It is a fork of
[iDroid](https://github.com/tiann/iDroid). This guide covers setting it up and using it. Building
from source for development is in [building.md](building.md).

## What you need

- An Apple silicon Mac with macOS 13 or newer.
- About 40 GB of free disk space and an internet connection for first setup.

## Set up

Open **Carryseed.app**. The app includes Linux and the helpers for networking,
sound and app installation. Docker and Xcode are only needed for development.
To build your own copy, follow the [Mac build guide](vm.md).

Carryseed starts Linux, downloads about 11 GB of firmware from Apple, prepares
iOS and boots the iPhone. An interrupted download can resume. The first boot
migrates the system apps and takes several minutes. The window switches to
the phone screen automatically. Later starts reuse the prepared system.

## Use it

| On the Mac | On the iPhone |
| --- | --- |
| Click, drag | Tap, swipe |
| Option-drag, or Device > Two-Finger Drag | Pinch and rotate |
| Scroll | Scroll |
| Typing | The keyboard, including Command-C/V/A |
| Shift-Command-H | Home |
| Command-L | Side button: lock, and turn the screen off |
| Click on a screen that is off | Wake it, as the side button does |
| Command-Up / Command-Down | Volume (the level shows at the left edge) |
| Command-O | Install an app |
| Command-comma | Settings (battery level and charging) |

The toolbar has the same commands. iOS starts at its Lock Screen: swipe up from the bottom to
open it (there is no passcode). The volume is iOS's own: the buttons and Control Center set the
level of the sound you hear. iOS takes the Mac's time zone from the Mac app.

## Location

iOS has no GPS here; the Mac app gives it a position. Choose it in Settings > Device > Location
(or Device > Location):

- **This Mac's Location** (the default): macOS asks once whether Carryseed may use your
  location. If you decline, allow it later in System Settings > Privacy & Security > Location
  Services.
- **Custom**: choose a place on Apple's map (Choose on Map…: click the map, drag the pin, or
  search for a place), or type a latitude and longitude.
- **None**: iOS gets no position.

Each iOS app still asks for permission the first time, as on a phone.

## Compass

A Mac has no motion sensors, so iOS sees a phone lying face up and still. Its top points
the way Settings > Device > Heading says (degrees from magnetic north). Compass and the
apps that use the heading follow the slider as you move it.

## Camera

Choose **Settings > Device > Camera** in Carryseed. Both iOS lenses share one
1280 × 720 source for preview and photos. Videos cannot be recorded yet (they are
saved empty).

- **This Mac's Camera** uses the default camera while iOS has a stream open.
  Allow access when macOS asks. You can change this later in System Settings >
  Privacy & Security > Camera.
- **Video File…** lets you choose a movie. It loops at its original speed and
  is cropped to fill the frame. Carryseed remembers the path, so keep the file in place.
- **None** sends no frames. This is the default when the Mac has no camera,
  and the Mac camera option is then disabled.

## Install an app

Carryseed installs unencrypted `.ipa` files: apps you build yourself or open-source apps. Apps
downloaded from the App Store are encrypted and do not run.

- Drop the `.ipa` onto the window, or choose Device > Install App… (Command-O), or open the file
  with Carryseed from Finder.

The new icon appears on the Home Screen when installation finishes. `guest/hello` is a minimal
sample app (`scripts/build-hello.sh` builds `build/hello/CarryseedHello.ipa`).

## Stop, restart, start over

Quit Carryseed to shut down Linux. Open it again to resume using your iOS data.
Settings > General shows the CPU and memory allocation and the space used by
`~/Library/Application Support/Carryseed/data.img`. This sparse disk grows as
needed up to 64 GiB. Resource changes apply at the next start.

**Reset iOS… permanently deletes all apps, files and settings on the built-in
disk.** After confirmation, Carryseed stops Linux, removes the disk and starts
setup again. Back up anything you need first.

Developers can select **Use an external Carryseed service (Docker)** and relaunch.
The Docker volume and built-in disk are separate. Switching modes does not migrate
data. See [external mode](../tools/mac-panel/README.md#external-development).

## What works

Rendering is done by the CPU by default. **Use the Mac's GPU (experimental)** in Settings
(built-in Linux, applied at the next start) runs the VM under libkrun instead, so iOS draws with
Metal on this Mac's GPU and the screen goes straight into the window; it uses 2 GiB more memory
([details](mac-gpu.md)). With the CPU renderer, most system apps open
and work. Apps that need Metal or ARKit do not start (Games, Measure, Apple Vision Pro),
Weather has a plain sky instead of an animated one and shows no forecast, and Maps shows no map. There is no Apple Account sign-in, so the App Store, iCloud and FaceTime
do not connect. The full list is in [KNOWN-ISSUES.md](../KNOWN-ISSUES.md#carryseed-on-the-mac).

## If something goes wrong

If Linux stops unexpectedly, choose **Show Log** to inspect
`~/Library/Logs/Carryseed/vm.log` and **Restart** to try again. The previous
run is saved as `vm.previous.log`. Check free space and internet access if
setup stalls. If the app asks for Docker, check Settings > General and make
sure you installed a build containing the VM images.

Report problems at <https://github.com/everettjf/carryseed/issues> with relevant
log lines after removing any private information.
