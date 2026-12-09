# Notes for AI coding agents

PointTalk is a single-target macOS menu-bar app written in Swift, built with `swiftc` directly (no Xcode project, no packages).

## Build

```bash
./build.sh
```

Compiles `Sources/*.swift` for `arm64-apple-macosx14.0`, writes `build/PointTalk.app`, signs it, and installs it to `~/Applications/PointTalk.app`. Signing uses a local keychain certificate if present (so macOS privacy permissions survive rebuilds), otherwise ad-hoc.

## Source layout

| File | What it does |
|---|---|
| `Sources/main.swift` | `Controller`: event taps (Right Option, Esc, ⌃ scroll/click/drag, middle click), recording lifecycle, live highlight, locks, `compose()` which builds the message, delivery/auto-paste, menu, and the `--demo` / `--selftest` / `--replay` modes. |
| `Sources/Pointer.swift` | `AXProbe` (accessibility hit-testing and the element chain), `ElementInfo`, CSS selector building, `OCR` (Vision), `Canvas` (on-screen overlay), `Ref`, and the small ordered JSON encoder `J`. |
| `Sources/Model.swift` | `Lang` / `L()` localization helper, data types, `Align` (deictic word detection, cursor rests, candidates), `Corrector` (pinyin and alias transcript correction). |
| `Sources/Speech.swift` | Recording, offline file recognition with word timings, parallel live recognition for auto-locking, vocabulary language model. |
| `Sources/Capture.swift` | ScreenCaptureKit screenshots and `Annotator` (draws boxes/crosshairs, zoomed crops). |
| `Sources/Window.swift` | The status window: permissions, language, idle quit, usage text. |

The output format is specified in [FORMAT.md](FORMAT.md); keep it in sync when changing `compose()`.

## Conventions

- User-facing strings go through `L("中文", "English")`. JSON field names stay English.
- Code comments are in Chinese.
- Coordinates are global CG points (top-left origin) unless converted for AppKit drawing.
- The mouse event tap is installed only while recording; keep work on the main thread short, since event taps run there.
- Accessibility calls run on `probeQ` with a 0.25 s messaging timeout; never call AX synchronously on the main thread in the recording loop.

## Testing without a microphone

Launch through LaunchServices with `open` so the app's own privacy permissions apply (running the binary directly makes macOS attribute permissions to the terminal and the app aborts):

```bash
# Simulate a recording at screen point (x, y) saying the given text; writes the element chain and message to OUT
open -n -a ~/Applications/PointTalk.app --args --demo 400 300 "make this blue" /absolute/path/out.txt
# Same, with a box selection of 600×200 centered on the point
open -n -a ~/Applications/PointTalk.app --args --demo 640 130 "change this area's color" /absolute/path/out.txt box 600 200
# Recognize an audio file and print transcript, corrections and detected deictics
open -n -W -a ~/Applications/PointTalk.app --args --selftest /absolute/path/audio.aiff /absolute/path/out.txt
```

`--demo` needs Accessibility and Screen Recording permission; `--selftest` needs Speech Recognition. The language follows the app setting (`defaults write local.pointtalk lang en` or `zh`; delete the key to follow the system).
