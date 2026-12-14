# mac-panel

A native macOS client for Carryseed's panel and speaker links (`kernel/hostlink.h`). It uses AppKit and AVAudioEngine and has no third-party dependencies.

## Build and run

On an Apple Silicon Mac with Xcode or its Command Line Tools installed, run these commands from the repository root:

```sh
tools/mac-panel/build.sh
./build/mac-panel/mac-panel
```

The script also assembles `build/mac-panel/Carryseed.app` (ad hoc signed), which can be opened from
Finder or with `open build/mac-panel/Carryseed.app` (`open --env NAME=VALUE` passes the variables below).

The container's panel and speaker ports must be published on macOS loopback (`docker-compose.yml` does that). To use different local ports:

```sh
IDROID_PANEL_PORT=27142 IDROID_AUDIO_PORT=27143 ./build/mac-panel/mac-panel
```

| Environment variable | Default | Purpose |
| --- | --- | --- |
| `IDROID_PANEL_PORT` | `27042` | Display and input on `127.0.0.1` |
| `IDROID_AUDIO_PORT` | `27043` | Speaker PCM on `127.0.0.1` |
| `IDROID_WEB_PORT` | `8080` | Published web panel port on `127.0.0.1` for setup progress, battery settings and IPA installation |
| `CARRYSEED_KEEP_CONNECTED` | unset | `1`: keep the panel link while the window is covered by other windows |

While waiting for the first frame, Carryseed polls `/api/setup` once a second. On first run it shows
the iPhone firmware download, preparation and first boot. If the service is unreachable for over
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
it shows the panel address and a Help link. Choose **View > Show Performance HUD** to see the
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
(`POST /api/timezone`). The container points iOS's zone at it, iOS's clock follows at once, and
the container keeps it for the next boot. Until the app has run once, iOS uses
`IDROID_TIMEZONE` from `docker-compose.yml`, else UTC.

## Install an app

Drop one unencrypted `.ipa` onto the highlighted “Drop to install” area, choose **Device > Install App…** (⌘O), or
open the file with Carryseed (Finder's Open With, or `open -a build/mac-panel/Carryseed.app X.ipa`).
The panel uploads it to the Docker web panel on `IDROID_WEB_PORT`. The overlay shows installation
progress and the result, also logged to stderr. If the wait times out after 60 seconds, the app
may still install when the guest starts. Encrypted App Store downloads are unsupported.

To try it with the iOS SDK installed, run `scripts/build-hello.sh` from the repository root,
drop `build/hello/CarryseedHello.ipa` onto the panel, then open **Carryseed Hello** and tap the button.

## Battery

Open **Carryseed > Settings… > Device** to see the container's battery level and charging state.
Release the slider to set the level from 0–100% or toggle **Charging** to change external power.
The web panel saves both settings across restarts. If the panel is unreachable, check that its port
is published, set `IDROID_WEB_PORT` on the Mac to the published port, and reopen Settings.
Display, keyboard input and audio work independently of the web panel.

## One listener on the speaker

The audio link serves one client: a new connection takes the place of the one before
(`kernel/hostlink.cpp`). While mac-panel runs it holds that link, so `tools/panel.py listen`
records silence; quit mac-panel to record.
