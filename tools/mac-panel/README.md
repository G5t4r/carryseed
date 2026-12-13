# mac-panel

A native macOS client for Pipsill's panel and speaker links (`kernel/hostlink.h`). It uses AppKit and AVAudioEngine and has no third-party dependencies.

## Build and run

On an Apple Silicon Mac with Xcode or its Command Line Tools installed, run these commands from the repository root:

```sh
tools/mac-panel/build.sh
./build/mac-panel/mac-panel
```

The container's panel and speaker ports must be published on macOS loopback (`docker-compose.yml` does that). To use different local ports:

```sh
IDROID_PANEL_PORT=27142 IDROID_AUDIO_PORT=27143 ./build/mac-panel/mac-panel
```

| Environment variable | Default | Purpose |
| --- | --- | --- |
| `IDROID_PANEL_PORT` | `27042` | Display and input on `127.0.0.1` |
| `IDROID_AUDIO_PORT` | `27043` | Speaker PCM on `127.0.0.1` |

Each link retries once a second after disconnecting. The panel pauses while its window is minimized or fully hidden by other windows and reconnects when visible. Audio stays connected independently and may be unavailable while the guest's speaker service starts. Playback buffers about 70 ms of the guest speaker's signed 16-bit PCM before starting or resuming after an underrun.

## Controls

| Input | Action |
| --- | --- |
| Left click or drag | Single-finger touch |
| Hold Option when starting a drag | Two-finger pinch mirrored around the panel center |
| Scroll wheel or trackpad scroll | Send scroll deltas |
| Command-H | Home (a swipe up from the bottom edge) |
| Command-L | Power / Lock |
| Command-Up | Volume Up |
| Command-Down | Volume Down |
| Command-Q | Quit |

The Home, power, and volume commands are also available in the Device menu.
