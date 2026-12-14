<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Carryseed user guide

Carryseed runs the user space of an unmodified iOS firmware (iOS 27.2.1, iPhone 14) on an
Apple Silicon Mac, in a Linux container, with no CPU emulation. It is a fork of
[iDroid](https://github.com/tiann/iDroid). This guide covers setting it up and using it. Building
from source for development is in [building.md](building.md).

## What you need

- A Mac with Apple silicon (M1 or later).
- Xcode, including its iOS SDK. The SDK builds three small helpers that run inside iOS (network,
  sound, app installation).
- A Docker runtime for Apple silicon, such as [OrbStack](https://orbstack.dev) or Docker Desktop.
  Give its virtual machine at least 8 GB of memory (12 GB recommended).
- About 40 GB of free disk space.

Nothing from Apple is in this repository. On its first start the container downloads the firmware
from Apple's servers and prepares it on your Mac.

## Set up

Run these from the repository root.

1. Build the helpers that run inside iOS, and tell Docker to mount them:

   ```sh
   scripts/build-dns.sh && scripts/build-audio.sh && scripts/build-installer.sh
   ```

   ```sh
   cp docker/compose.guest.yml docker-compose.override.yml
   ```

   You can skip this step. iOS still starts, but then has no network, no sound and cannot install
   apps.

2. Start iOS:

   ```sh
   docker compose up --build -d
   ```

   The first start downloads the firmware (about 11 GB; an interrupted download resumes), prepares
   it, and sets up iOS. The setup migrates the 49 system apps and takes several minutes. You can
   open the Mac app right away to follow progress or use `docker compose logs -f`.

3. Build and open the Mac app:

   ```sh
   tools/mac-panel/build.sh
   ```

   ```sh
   open build/mac-panel/Carryseed.app
   ```

   The app shows download progress, preparation and first boot, then switches to the iPhone
   screen automatically. Only iPhone is available today. Later starts skip setup. If the service
   is offline, copy the command from the app and run it from the repository root. Carryseed
   reconnects automatically.

   A browser at <http://127.0.0.1:8080> shows the same screen, with battery settings and app
   installation.

## Use it

| On the Mac | On the iPhone |
| --- | --- |
| Click, drag | Tap, swipe |
| Option-drag, or Device > Two-Finger Drag | Pinch and rotate |
| Scroll | Scroll |
| Typing | The keyboard, including Command-C/V/A |
| Command-H | Home |
| Command-L | Side button |
| Command-Up / Command-Down | Volume |
| Command-I | Install an app |
| Command-comma | Settings (battery level and charging) |

The Device button at the right of the title bar has the same commands. The screen does not lock
by default. iOS takes the Mac's time zone from the Mac app.

## Install an app

Carryseed installs unencrypted `.ipa` files: apps you build yourself or open-source apps. Apps
downloaded from the App Store are encrypted and do not run.

- Drop the `.ipa` onto the window, or choose Device > Install App… (Command-I), or open the file
  with Carryseed from Finder.
- Or use the web page at <http://127.0.0.1:8080>.
- Or from a terminal: `scripts/install-ipa.sh --docker App.ipa`.

The new icon appears on the Home Screen when installation finishes. `guest/hello` is a minimal
sample app (`scripts/build-hello.sh` builds `build/hello/CarryseedHello.ipa`).

## Stop, restart, start over

- Stop: `docker compose stop`. Start again: `docker compose up -d`.
- Your iOS system (settings, data, installed apps) lives in the Docker volume `idroid-data` and
  survives restarts and image rebuilds.
- To start over with a new iOS system, remove the volume: `docker compose down -v`. The next start
  downloads and prepares the firmware again.

## What works

Rendering is done by the CPU: there is no Metal GPU in the container yet. Most system apps open
and work. Apps that need Metal or ARKit do not start (Games, Weather, Measure, Apple Vision Pro),
and Maps shows no map. There is no Apple Account sign-in, so the App Store, iCloud and FaceTime
do not connect. The full list is in [KNOWN-ISSUES.md](../KNOWN-ISSUES.md#carryseed-on-the-mac).

## If something goes wrong

- **The window stays black.** iOS is still starting; check `docker compose logs -f`. The first
  start takes several minutes.
- **Port 27042 or 27043 is taken** (for example by an Android tool). Set other host ports in a
  `.env` file next to `docker-compose.yml`, and pass the same ports to the Mac app:

  ```sh
  printf 'IDROID_PANEL_HOST_PORT=27142\nIDROID_AUDIO_HOST_PORT=27143\n' > .env
  ```

  ```sh
  open --env IDROID_PANEL_PORT=27142 --env IDROID_AUDIO_PORT=27143 build/mac-panel/Carryseed.app
  ```

- **No sound or no network.** Check that step 1 of the setup was done, then
  `docker compose up -d --force-recreate`.

Report problems at <https://github.com/everettjf/carryseed/issues> with the output of
`docker compose logs`.
