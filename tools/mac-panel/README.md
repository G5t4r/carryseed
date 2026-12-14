<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Carryseed Mac panel

Carryseed.app runs its own Debian 12 VM on Apple silicon using Virtualization.framework.
Open the app to start Linux and iOS. Quit to shut both down. The AppKit and
AVAudioEngine client reaches the guest through ephemeral loopback ports and VSOCK.
See the [build guide](../../docs/vm.md) for the guest and signed app build.

**Settings > General** shows mode, CPU, memory and the allocated size of the
sparse data disk. Changes take effect on next launch. **Reset iOS…** permanently
deletes the built-in system and user data after confirmation. Linux output is in
`~/Library/Logs/Carryseed/vm.log`.

## External development

For Docker development, run these commands from the repository root. Build the
four helpers first as described in the build guide if you want networking,
sound, camera and installation. If you already have an override, add any missing mounts.

```sh
cp docker/compose.guest.yml docker-compose.override.yml
docker compose up -d --build
tools/mac-panel/build.sh
open --env CARRYSEED_EXTERNAL_SERVICE=1 build/mac-panel/Carryseed.app
```

Alternatively, select **Use an external Carryseed service (Docker)** in General
and relaunch. Builds without the images and the standalone executable use this
mode automatically. The Docker volume is independent of the built-in data disk.
Use `docker compose logs -f` and `docker compose stop` for the external service.

The container's panel and speaker ports must be published on macOS loopback (`docker-compose.yml` does that). To use different local ports:

```sh
IDROID_PANEL_PORT=27142 IDROID_AUDIO_PORT=27143 ./build/mac-panel/mac-panel
```

| Environment variable | Default | Purpose |
| --- | --- | --- |
| `IDROID_PANEL_PORT` | `27042` | Display and input on `127.0.0.1` |
| `IDROID_AUDIO_PORT` | `27043` | Speaker PCM on `127.0.0.1` |
| `IDROID_VOLUME_PORT` | `27045` | iOS's volume level (the speaker sound is sent at full scale) on `127.0.0.1` |
| `IDROID_CAMERA_PORT` | `27046` | Camera on `127.0.0.1`. Use the same value for Compose and the Mac app. |
| `IDROID_WEB_PORT` | `8080` | Published web panel port on `127.0.0.1` for setup progress, battery settings and IPA installation |
| `CARRYSEED_KEEP_CONNECTED` | unset | `1`: keep the panel link while the window is covered by other windows |

While waiting for the first frame, Carryseed polls `/api/setup` once a second. On first run it shows
the iPhone firmware download, preparation and first boot. In external mode, if the service is unreachable for over
five seconds, the app offers a startup command and a link to the setup guide, then keeps retrying.

Each link retries once a second after disconnecting. The panel pauses while its window is minimized or fully hidden by other windows and reconnects when visible. Audio stays connected independently and may be unavailable while the guest's speaker service starts. Playback buffers about 70 ms of the guest speaker's signed 16-bit PCM before starting or resuming after an underrun.

## Controls

| Input | Action |
| --- | --- |
| Left click or drag | Single-finger touch |
| Hold Option when starting a drag, or turn on Device > Two-Finger Drag | Two-finger pinch mirrored around the panel center |
| Scroll wheel or trackpad scroll | Send scroll deltas |
| Type in the active panel window | Forward physical keys and shortcuts to iOS, including Command-A, Command-C, and Command-V |
| ⇧⌘H | Home (a swipe up from the bottom edge) |
| ⌘L | Power / Lock |
| ⌘↑ / ⌘↓ | Volume Up / Down |
| ⌘S | Save a full-resolution PNG to the Desktop |
| ⌘O | Install App… |
| ⌘0 | Actual Size (three guest pixels per Mac point, limited to the available screen) |
| ⌘+ / ⌘− | Zoom In / Out |
| ⌃⌘F | Enter or exit full screen |
| ⌘, | Open Settings |
| ⌘M | Minimize |
| ⌘H / ⌥⌘H | Hide Carryseed / Hide Others |
| ⌘Q | Quit |

The window remembers its position and size and preserves the display aspect ratio. While connecting,
it shows setup progress. Choose **View > Show Performance HUD** to see the
resolution and displayed frames per second. The HUD starts off. Screenshots capture the original
frame without overlays or rounded corners and use the name `Carryseed Screenshot <date>.png`.

Power / Lock does not lock or darken a system prepared the default way: `fwprep` sets SpringBoard's
`SBDontLockEver` (`tools/fwprep/data.go`), and the button only wakes a dark screen. A Data volume
prepared with `fwprep data -lockscreen` locks on it.

Mac menu shortcuts stay local. macOS may intercept system shortcuts such as Command-Space.
The toolbar and **Device** menu both offer Home, Lock, volume, Screenshot and Install App….
Narrow windows may move toolbar items into the overflow menu. **Device > Two-Finger Drag**
and the checkbox in **Settings > Device** control the same gesture mode.

**Settings > General** shows the live display connection status and host. **Settings > About**
shows the app version and the same links as **Help**, including the website, issue tracker,
Telegram, Discord and upstream iDroid.

## Time zone

At launch, and when the Mac's time zone changes, mac-panel sends it to the web panel
(`POST /api/timezone`). The service points iOS's zone at it, iOS's clock follows at once, and
the service keeps it for the next boot. Until the app has run once, iOS uses
`IDROID_TIMEZONE` from `docker-compose.yml`, else UTC.

## Install an app

Drop one unencrypted `.ipa` onto the highlighted “Drop to install” area, choose **Device > Install App…** (⌘O), or
open the file with Carryseed (Finder's Open With, or `open -a build/mac-panel/Carryseed.app X.ipa`).
The panel uploads it to the web panel. The overlay shows installation
progress and the result, also logged to stderr. If the wait times out after 60 seconds, the app
may still install when the guest starts. Encrypted App Store downloads are unsupported.

To try it with the iOS SDK installed, run `scripts/build-hello.sh` from the repository root,
drop `build/hello/CarryseedHello.ipa` onto the panel, then open **Carryseed Hello** and tap the button.

## Battery

Open **Carryseed > Settings… > Device** to see the guest’s battery level and charging state.
Release the slider to set the level from 0–100% or toggle **Charging** to change external power.
The web panel saves both settings across restarts. In external mode, if the panel is unreachable, check that its port
is published, set `IDROID_WEB_PORT` on the Mac to the published port, and reopen Settings.
Display, keyboard input and audio work independently of the web panel.

## One listener on the speaker

The audio link serves one client: a new connection takes the place of the one before
(`kernel/hostlink.cpp`). While mac-panel runs it holds that link, so `tools/panel.py listen`
records silence; quit mac-panel to record.
