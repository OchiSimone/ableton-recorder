# ableton recorder

native macos menu-bar app + cli to record ableton live (window + isolated internal audio) and export vertical 9:16 mp4 videos for instagram — without opening obs or installing virtual audio drivers.

i built this because i felt too lazy to open obs every time i wanted to share my progress and my music quickly.

*(en español: lo hice porque me daba flojera abrir obs cada vez que quería compartir rápido mi progreso y mi música.)*

## what it does

- captures only the ableton live window and its internal audio via `ScreenCaptureKit` (no blackhole, no loopback, no obs).
- exports vertical 1080×1920 mp4 (`encuadrar` fit mode with optional custom 9:16 background image, or `recortar` crop mode) using bundled static `ffmpeg`/`ffprobe`.
- two timing modes:
  - **free:** start and stop manually, or set a duration in seconds.
  - **bars / bpm:** set bpm, bars, and time signature for exact bar-length cuts (`rec-ableton start --bpm 120 --bars 4`).
- runs from the macos menu bar (`ableton recorder.app`) and can also be controlled from the terminal via unix socket ipc (`rec-ableton start|stop|status`).

## requirements & verified status

- **requirements:** macos 15+ on apple silicon (`arm64`).
- **verified live (2026-12-27, ableton live 12.4.2):**
  - free mode (`--duration 8`): 1080×1920 mp4, 8.43s, audio −22.2 dB avg.
  - bar-length mode (`--bpm 119.42675 --bars 4`, target 8.04s): 1080×1920 mp4, 8.03s, audio −23.8 dB avg.
  - unit & end-to-end core test suite (`swift run rec-ableton-tests`): 6/6 passing.
- **not verified live yet:** menu-bar ableton link beat-1 start/stop sync against a live ableton transport (the `AbletonLinkBridge` lifecycle unit test passes, but end-to-end menu-bar link capture is still experimental).

## install (pre-built `.dmg`)

1. download `ableton-recorder-v1.0-apple-silicon.dmg` from [releases](https://github.com/OchiSimone/ableton-recorder/releases).
2. drag `ableton recorder.app` into `Applications`.
3. first launch (ad-hoc signed, not apple-notarized yet): open it once; if macos blocks it, click **done**, go to **system settings → privacy & security**, scroll down and click **open anyway**.
4. on first recording, grant **screen & system audio recording** permission and reopen the app.
5. exported videos are saved to `~/Movies/rec-ableton/`.

## build from source

```bash
./scripts/setup-vendor.sh
swift build -c release
swift run rec-ableton-tests
./scripts/install.sh
```

to build the self-contained `.dmg` (`./scripts/package-dmg.sh`), the script downloads static arm64 `ffmpeg` and `ffprobe` builds from https://www.martin-riedl.de into `vendor/bin/` and verifies with `otool -L` that they have no local homebrew dependencies.

## architecture

- `RecAbletonCore`: `ScreenCaptureKit` + `AVAssetWriter` capture engine, `CAbletonLink` (c++17 interop with ableton link `abl_link`), musical timing math, `ffmpeg` 9:16 export pipeline, and unix domain socket ipc.
- `RecAbletonBar`: swiftui menu-bar app (`NSStatusItem` popover + single-instance guard).
- `rec-ableton`: cli client that talks to the running menu-bar app or records standalone.
- `rec-ableton-tests`: core unit tests and real `ffmpeg` 16:9 → 9:16 end-to-end test.

## license

gpl v3 or later (see [LICENSE.txt](LICENSE.txt)). uses ableton link (gpl v2+, https://github.com/Ableton/link) and the `.dmg` bundles static gpl builds of ffmpeg/ffprobe (https://ffmpeg.org, https://www.martin-riedl.de). independent open-source tool, not affiliated with ableton ag.

## music, feedback & contact

if this saved you from opening obs and you share a clip, i'd love to see it — or open an issue if something breaks.

- instagram: https://instagram.com/lisadiscos
- bandcamp (music & support): https://lisadiscos.bandcamp.com
- soundcloud: https://soundcloud.com/xx_ochi_xx
- github: https://github.com/OchiSimone
- email: ochiisimone@gmail.com
