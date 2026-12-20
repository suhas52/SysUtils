# Architecture & Module Guide

`RaycastLike` is organized into focused modules inside `RaycastLikeCore` (library) and `RaycastLike` (thin executable entry point) so core logic stays testable, non-duplicative, and easy to extend with upcoming features (window switcher, Vision ScreenOCR, and Yomitan bridge).

## Module Map

| Module | Files | Responsibility |
| :--- | :--- | :--- |
| **App** | `App/AppCoordinator.swift`, `Sources/RaycastLike/main.swift` | Single owner of startup, panel presentation/focus lifecycle, result activation, and dependency wiring. |
| **Hotkey** | `Hotkey/HotkeySpec.swift`, `Hotkey/HyperKeyProcessor.swift`, `Hotkey/HyperKeyRemapper.swift`, `Hotkey/GlobalHotkeyMonitor.swift` | Canonical `HotkeyModifiers`/`HotkeySpec`, HID Caps Lock -> `F18` remapper (`hidutil` + `IOHIDManager`), momentary Hyper (`⌃⌥⌘`) state machine, and a single `CGEventTap` intercepting `Cmd + Space` plus editable app/command shortcuts. |
| **Database** | `Database/DatabaseManager.swift` | Thread-safe SQLite (`libsqlite3`) store for `app_usage`, `query_app_affinity`, `currency_rates`, `app_shortcuts`, and `clipboard_entries`. |
| **Clipboard** | `Clipboard/ClipboardEntry.swift`, `Clipboard/ClipboardMonitor.swift`, `Clipboard/ClipboardPasteService.swift` | `NSPasteboard.general` watcher storing text, raw pasteboard images/videos, and path-referenced files/folders/images/videos (without duplicating user files), plus synthetic `Cmd + V` paste and Share item resolution. |
| **OCR** | `OCR/OcrService.swift` | Region (`screencapture -i -x`) and active-screen (`screencapture -x -R`) capture with Apple `Vision` (`VNRecognizeTextRequest`, `.accurate`, `["ja-JP", "en-US"]`) and smart English/Japanese line joining. |
| **Launcher** | `Launcher/AppIndexer.swift`, `Launcher/LauncherCommand.swift` | Scans `/Applications`, `~/Applications`, `/System/Applications`, `/System/Applications/Utilities`, and `/System/Cryptexes/App/System/Applications`; defines built-in `LauncherCommand`s (Clipboard History, OCR Region, OCR Whole Screen). |
| **Search** | `Search/FuzzyMatcher.swift`, `Search/FrecencyScorer.swift`, `Search/SearchResult.swift`, `Search/SearchEngine.swift` | Unified fuzzy matching, frecency/affinity scoring, and ranking for apps, built-in commands, calculations, and clipboard history. |
| **Evaluator** | `Evaluator/MathParser.swift`, `Evaluator/UnitRegistry.swift`, `Evaluator/CurrencyService.swift`, `Evaluator/ExpressionEvaluator.swift` | Recursive-descent math parser, Foundation `Measurement` unit registry, SQLite-cached currency converter, and single `evaluate(_:)` entry point. |
| **UI** | `UI/LauncherPanel.swift`, `UI/LauncherViewController.swift`, `UI/ResultCellView.swift`, `UI/LauncherAction.swift`, `UI/ActionsMenuOverlay.swift`, `UI/ShortcutRecorderOverlay.swift`, `UI/ClipboardPreviewPanel.swift`, `UI/StatusHUDPanel.swift`, `UI/MenuBarController.swift` | Fixed-size `LauncherPanel` listing apps and built-in commands uniformly, `⌘K` Actions menu, shared shortcut recorder, form-fitting `ClipboardPreviewPanel` (`⌘Y`), and non-activating green/red `StatusHUDPanel`. |

## Key Invariants (Preventing Duplication & Bugs)

1. **Single Scoring Path:** Both empty-query sorting and fuzzy-search ranking go through `FrecencyScorer` (`Search/FrecencyScorer.swift`). Do not duplicate decay formulas inside UI or database code.
2. **Single Unit/Currency Registry:** All unit aliases and defaults live in `UnitRegistry` (`Evaluator/UnitRegistry.swift`); currency codes, symbols, and SQLite caching live in `CurrencyService` (`Evaluator/CurrencyService.swift`). `ExpressionEvaluator` is the sole entry point.
3. **Focus Management:** `LauncherPanel` intentionally omits `.nonactivatingPanel` and `AppCoordinator.showPanel()` activates `NSApp`, calls `makeKeyAndOrderFront`, and explicitly focuses the search field so typing works immediately on `Cmd + Space`.
4. **Bundle Packaging:** Always run `./scripts/build-app.sh` to generate `build/RaycastLike.app` with `Info.plist` (`LSUIElement = true`, bundle ID `com.suhas.RaycastLike`) and ad-hoc signing so macOS Accessibility permissions persist across builds.
5. **Extensible Actions (`Cmd + K`):** Register new item actions in `LauncherActionBuilder` (`UI/LauncherAction.swift`) rather than hardcoding menu items inside `ActionsMenuOverlay`. All global shortcuts share `HotkeySpec` and the single `CGEventTap` in `GlobalHotkeyMonitor`.
6. **Hyper Key Coupling:** `HyperKeyRemapper` only enables the HID Caps Lock → `F18` mapping while Accessibility trust is active and `GlobalHotkeyMonitor` is running, and restores Caps Lock on disable or app exit. `HyperKeyProcessor` runs before shortcut matching so `Hyper + <key>` works both system-wide and inside `RaycastLike`.
7. **Clipboard References & Pin Focus:** `ClipboardMonitor` checks file URLs before images/text so Finder copies record filesystem paths rather than duplicating files. Pinned items always sort at the top, while `ClipboardEntry.defaultSelectionIndex(in:)` selects the newest unpinned entry first when opening `Option + V`.
