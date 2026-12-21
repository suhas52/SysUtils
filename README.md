# SysUtilities

A lightweight, pure-Swift macOS menu-bar utility combining an app launcher, evaluator, clipboard history manager, window & instant Space switchers, Hyper Key, 3-finger middle click, mouse enhancements, Apple Vision OCR, an embedded Yomitan Japanese dictionary, and on-demand Apple Voice Isolation microphone passthrough.

## Features

- **App Launcher (`⌘Space`)**
  - Indexes `/Applications`, `~/Applications`, `/System/Applications`, utilities, and Cryptex system apps.
  - SQLite-backed frecency and per-query affinity ranking with fuzzy matching.
  - Inline math parser (`+`, `-`, `*`, `/`, `^`, percentages, functions), unit conversions (length, weight, temperature, height shorthand, etc.), cached currency conversions, and timezone lookups/conversions (`tokyo time`, `japan time`, `jst`, `3pm pst to jst`, `3pm to jst`) with a selectable default timezone in Settings.
  - Direct deep links to macOS System Settings panes and SysUtilities Settings (`⌘,`).
  - Per-app & built-in command customizable global shortcuts (`⌘K` Actions menu).
  - Built-in **Emoji Picker** command (`Emoji Picker` in launcher) with keyword search, 8-column grid, SQLite frecency ranking, and instant clipboard copy (`↩`) or paste (`⌘↩`).

- **Clipboard History (`⌥V`)**
  - Stores text, raw pasteboard images/videos, and Finder-copied files/folders by path (without duplicating files).
  - Aspect-ratio-preserving preview (`⌘Y`), pin to top (`⌘P`, prioritizing newest unpinned items on open), Share sheet, and delete (`⌘K`).

- **Space-Scoped Window Switcher (`⌘Tab` / `⌘⇧Tab`)**
  - Replaces macOS `⌘Tab` with a per-window switcher filtered strictly to the active Space/display.
  - Quick single `⌘Tab` switches immediately without showing an overlay; holding `⌘` or pressing additional `Tab`s cycles through windows using app icon + window title.

- **Instant Space Switcher**
  - Animation-free Space switching via `⌃⌥⌘` (or Hyper Key):
    - `Hyper + J` / `Hyper + K`: previous / next Space
    - `Hyper + 1..0`: jump directly to Space `1`–`10`

- **Hyper Key (`Caps Lock → ⌃⌥⌘`)**
  - Remaps Caps Lock to emit `Control + Option + Command` when held and does nothing on a quick tap (disables Caps Lock toggling).

- **3-Finger Tap Middle Click & Mouse Enhancements**
  - Translates quick 3-finger trackpad taps into middle mouse clicks via `MultitouchSupport.framework`.
  - Notch left/right/middle clicks (previous/next Space, Mission Control), `⌘` + Middle/Back/Forward button actions, and discrete mouse-wheel scroll reversal (keeping trackpad scrolling natural).

- **OCR & Yomitan Japanese Dictionary**
  - Region OCR (`⌘⇧T`) and Whole-Screen OCR via Apple `Vision` (`en-US` + `ja-JP`) copying recognized text to the clipboard with green/red HUD feedback.
  - Pure-Swift Yomitan `.zip` (`v1`/`v3`) dictionary importer, SQLite store, verb/adjective deinflector, kana/romaji normalizer, OCR sentence segmentation, frequency tags, and CoreGraphics pitch accent diagrams.
  - OCR + Yomitan Lookup (`⌘⇧D`).

- **On-Demand Voice Isolation Microphone (`SysUtilitiesAudio.driver`)**
  - Installs the virtual **"SysUtilities Microphone"** HAL driver into `/Library/Audio/Plug-Ins/HAL/SysUtilitiesAudio.driver`.
  - Routes your chosen physical microphone through `AVAudioEngine` so macOS Control Center attaches **Mic Mode → Voice Isolation**, then passes the cleaned audio into `"SysUtilities Microphone"`.
  - Runs **strictly on-demand**: while no application is reading `"SysUtilities Microphone"`, audio capture stays off so no orange microphone indicator appears in the menu bar.

## Requirements

- macOS 14.0+ (Apple Silicon / Universal)
- Xcode / Swift 6 toolchain (`swift`)
- `cmake` (for building `Vendor/VirtualAudioDriver`)

## Building & Running

```bash
# Build SysUtilitiesAudio HAL driver + release app bundle (build/SysUtilities.app)
./scripts/build-app.sh

# Launch the packaged app
open build/SysUtilities.app
```

Run the test suite:

```bash
swift test
```

## Permissions & Setup

Open **Settings** from the menu-bar icon or press `⌘,` inside the launcher:

1. **Accessibility** — needed for global shortcuts (`⌘Space`, `⌘Tab`), Hyper Key, Instant Space Switcher, and mouse actions.
2. **Screen Recording** — needed for OCR (`⌘⇧T`, `⌘⇧D`) and window titles.
3. **Microphone & Driver (optional)** — click **Install Driver…** under *Voice Isolation Mic* to install `SysUtilitiesAudio.driver`, select **"SysUtilities Microphone"** as input in your call/recording app, and choose **Voice Isolation** for `SysUtilities` in macOS Control Center while active.

> Because `./scripts/build-app.sh` ad-hoc signs with bundle ID `com.suhas.SysUtilities`, permissions persist across local rebuilds.

## Architecture

See [ARCHITECTURE.md](ARCHITECTURE.md) for module boundaries, invariants, and data storage layout (`~/Library/Application Support/SysUtilities/`).

## Third-Party Attributions

- `Vendor/VirtualAudioDriver` is adapted from [Sotto](https://github.com/naga-pavan12/sotto) (see `Vendor/SOTTO-LICENSE`) and uses [`libASPL`](https://github.com/gavv/libASPL).
