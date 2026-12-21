import Carbon
import Foundation
import os
import SysUtilitiesAudioRT
import Testing
@testable import SysUtilitiesCore

@Suite("MathParser")
struct MathParserTests {
    @Test("Evaluates arithmetic, precedence, and functions")
    func arithmeticAndFunctions() {
        #expect(MathParser.evaluate("2 + 3 * 4") == 14)
        #expect(MathParser.evaluate("(2 + 3) * 4") == 20)
        #expect(MathParser.evaluate("2^10") == 1024)
        #expect(MathParser.evaluate("sqrt(81) + 1") == 10)
        #expect(MathParser.evaluate("2(3 + 4)") == 14)
        #expect(MathParser.evaluate("1,000 + 2,500") == 3500)
    }

    @Test("Evaluates percentage expressions")
    func percentages() {
        #expect(MathParser.evaluate("20% of 150") == 30)
        #expect(MathParser.evaluate("100 + 20%") == 120)
        #expect(MathParser.evaluate("100 - 15%") == 85)
    }

    @Test("Ignores plain literals when requireOperatorOrFunction is true")
    func ignoresPlainNumbers() {
        #expect(MathParser.evaluate("42", requireOperatorOrFunction: true) == nil)
        #expect(MathParser.evaluate("42", requireOperatorOrFunction: false) == 42)
    }
}

@Suite("ExpressionEvaluator")
struct ExpressionEvaluatorTests {
    @Test("Converts weights, lengths, temperatures, and height shorthand")
    func unitConversions() throws {
        let evaluator = ExpressionEvaluator(currencyService: CurrencyService(database: nil))

        let weight = try #require(evaluator.evaluate("10 kg to lbs"))
        #expect(weight.kind == .unitConversion)
        #expect(weight.formattedAnswer.contains("22.0462"))

        let height = try #require(evaluator.evaluate("5'11"))
        #expect(height.kind == .unitConversion)
        #expect(height.formattedAnswer.contains("180.34"))

        let temp = try #require(evaluator.evaluate("100 c to f"))
        #expect(temp.formattedAnswer == "212 °F")

        let implicit = try #require(evaluator.evaluate("180 cm"))
        #expect(implicit.formattedAnswer.contains("5 ft"))
    }

    @Test("Converts currencies using cached and fallback rates")
    func currencyConversions() throws {
        let db = try DatabaseManager(inMemory: true)
        try db.saveCurrencyRates(["USD": 1.0, "INR": 85.0, "EUR": 0.90])
        let currency = CurrencyService(database: db)
        let evaluator = ExpressionEvaluator(currencyService: currency)

        let res = try #require(evaluator.evaluate("$10 to inr"))
        #expect(res.kind == .currencyConversion)
        #expect(res.formattedAnswer == "850 INR")

        let expr = try #require(evaluator.evaluate("2 * 50 eur to usd"))
        #expect(expr.kind == .currencyConversion)
        #expect(expr.formattedAnswer.contains("111.11 USD"))
    }

    @Test("Resolves current time for city, country, and abbreviation queries and converts using default timezone")
    func timezoneLookupAndConversions() throws {
        // Fixed instant: 2026-12-21 12:00:00 UTC (winter: PST=-8, EST=-5, IST=+5:30, JST=+9)
        let utcCal = Calendar(identifier: .gregorian)
        var comps = DateComponents()
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = 2026
        comps.month = 12
        comps.day = 21
        comps.hour = 12
        comps.minute = 0
        comps.second = 0
        let fixedNow = try #require(utcCal.date(from: comps))

        let tzService = TimezoneService(defaultTimeZoneIdentifier: "Asia/Kolkata", userDefaults: nil)
        let evaluator = ExpressionEvaluator(
            currencyService: CurrencyService(database: nil),
            timezoneService: tzService
        )

        // "tokyo time", "japan time", and "jst" all resolve to 9:00 PM JST on Dec 21
        for query in ["tokyo time", "japan time", "jst", "time in tokyo"] {
            let res = try #require(evaluator.evaluate(query, now: fixedNow))
            #expect(res.kind == .timezoneConversion)
            #expect(res.formattedAnswer.contains("9:00 PM"))
            #expect(res.formattedAnswer.contains("JST"))
            #expect(res.detail.contains("Asia/Tokyo"))
            #expect(res.detail.contains("+3h 30m from IST"))
        }

        // Explicit conversion across timezones: 3pm PST (-8) -> 8am JST (+1 day)
        let explicit = try #require(evaluator.evaluate("3pm pst to jst", now: fixedNow))
        #expect(explicit.kind == .timezoneConversion)
        #expect(explicit.formattedAnswer == "8:00 AM JST (+1 day)")
        #expect(explicit.copyValue == "8:00 AM JST")

        // Conversion using selectable default timezone (IST +5:30 -> JST +9 = +3h 30m)
        let fromDefault = try #require(evaluator.evaluate("3pm to jst", now: fixedNow))
        #expect(fromDefault.formattedAnswer == "6:30 PM JST")

        // Implicit conversion from source timezone into default timezone (12:00 UTC -> 5:30 PM IST)
        let toDefault = try #require(evaluator.evaluate("12:00 utc", now: fixedNow))
        #expect(toDefault.formattedAnswer == "5:30 PM IST")

        // Changing default timezone dynamically updates default-relative conversions
        tzService.setDefaultTimeZone(identifier: "America/New_York")
        #expect(tzService.defaultTimeZone.identifier == "America/New_York")
        let fromNY = try #require(evaluator.evaluate("9am to tokyo", now: fixedNow))
        #expect(fromNY.formattedAnswer == "11:00 PM JST")

        // Does not falsely match non-timezone tokens or plain numbers
        #expect(evaluator.evaluate("15", now: fixedNow) == nil)
        #expect(evaluator.evaluate("in", now: fixedNow) == nil)
        #expect(evaluator.evaluate("safari", now: fixedNow) == nil)
    }
}

@Suite("Database, FuzzyMatcher, and Frecency Ranking")
struct SearchAndDatabaseTests {
    @Test("FuzzyMatcher prefers prefix and word-boundary matches")
    func fuzzyScoring() throws {
        let exact = try #require(FuzzyMatcher.match(query: "safari", in: "Safari"))
        let prefix = try #require(FuzzyMatcher.match(query: "saf", in: "Safari"))
        let acronym = try #require(FuzzyMatcher.match(query: "vsc", in: "Visual Studio Code"))
        let nonMatch = FuzzyMatcher.match(query: "xyz", in: "Safari")

        #expect(exact.score > prefix.score)
        #expect(acronym.matchedIndices == [0, 7, 14])
        #expect(nonMatch == nil)
    }

    @Test("SQLite launch history and query affinity promote frequently used apps")
    func databaseAndRanking() throws {
        let db = try DatabaseManager(inMemory: true)
        let now = Date()

        let safari = AppEntry(appKey: "com.apple.Safari", name: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app")
        let slack = AppEntry(appKey: "com.tinyspeck.slackmacgap", name: "Slack", bundleID: "com.tinyspeck.slackmacgap", path: "/Applications/Slack.app")
        let settings = AppEntry(appKey: "com.apple.systempreferences", name: "System Settings", bundleID: "com.apple.systempreferences", path: "/System/Applications/System Settings.app")

        // Launch Slack 4 times, including for query "s"
        for offset in 0..<4 {
            try db.recordAppLaunch(
                appKey: slack.appKey,
                bundleID: slack.bundleID,
                appPath: slack.path,
                query: "s",
                at: now.addingTimeInterval(TimeInterval(-offset * 60))
            )
        }

        // Launch Safari once a week ago
        try db.recordAppLaunch(
            appKey: safari.appKey,
            bundleID: safari.bundleID,
            appPath: safari.path,
            query: "saf",
            at: now.addingTimeInterval(-7 * 24 * 3600)
        )

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Create minimal dummy .app bundles for deterministic SearchEngine test
        for name in ["Safari", "Slack", "System Settings"] {
            let bundleDir = tempDir.appendingPathComponent("\(name).app/Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": name == "Safari" ? safari.appKey : (name == "Slack" ? slack.appKey : settings.appKey),
                "CFBundleName": name
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: bundleDir.appendingPathComponent("Info.plist"))
        }

        let indexer = AppIndexer(directories: [tempDir])
        _ = indexer.refresh()

        let engine = SearchEngine(
            appIndexer: indexer,
            database: db,
            evaluator: ExpressionEvaluator(currencyService: CurrencyService(database: db))
        )

        // Empty query returns built-in commands plus all apps sorted by frecency (Slack -> Safari -> System Settings)
        let emptyResults = engine.search(query: "", now: now)
        #expect(emptyResults.count == 3 + LauncherCommand.all.count)
        if case .application(let first, _, let count, _) = emptyResults[0] {
            #expect(first.name == "Slack")
            #expect(count == 4)
        } else {
            Issue.record("Expected application result first")
        }

        // Query "s" pushes Slack to the top via frecency + query affinity
        let sResults = engine.search(query: "s", now: now)
        if case .application(let topApp, _, _, _) = sResults.first {
            #expect(topApp.name == "Slack")
        } else {
            Issue.record("Expected Slack first for query 's'")
        }
    }
}

@Suite("App Shortcuts & HotkeySpec")
struct AppShortcutTests {
    @Test("Validates modifier requirements and reserves Cmd+Space")
    func hotkeyValidation() {
        let valid = HotkeySpec(keyCode: UInt16(kVK_ANSI_T), modifiers: [.option])
        #expect(valid.validateForAppBinding() == nil)
        #expect(valid.displayString == "⌥T")
        #expect(HotkeySpec.openSettings.displayString == "⌘,")

        let shiftOnly = HotkeySpec(keyCode: UInt16(kVK_ANSI_A), modifiers: [.shift])
        #expect(shiftOnly.validateForAppBinding() != nil)

        let reserved = HotkeySpec.launcherToggle
        #expect(reserved.validateForAppBinding() != nil)

        let pureModifier = HotkeySpec(keyCode: UInt16(kVK_Command), modifiers: [.command])
        #expect(pureModifier.validateForAppBinding() != nil)
    }

    @Test("Persists, reassigns on conflict, and removes per-app shortcuts in SQLite")
    func shortcutPersistenceAndConflicts() throws {
        let db = try DatabaseManager(inMemory: true)
        let optionT = HotkeySpec(keyCode: UInt16(kVK_ANSI_T), modifiers: [.option])
        let cmdShiftS = HotkeySpec(keyCode: UInt16(kVK_ANSI_S), modifiers: [.command, .shift])

        let initialDisplaced = try db.saveAppShortcut(appKey: "com.apple.Terminal", spec: optionT)
        #expect(initialDisplaced == nil)

        // Assigning the exact same shortcut to Safari displaces Terminal cleanly.
        let displaced = try db.saveAppShortcut(appKey: "com.apple.Safari", spec: optionT)
        #expect(displaced == "com.apple.Terminal")

        let allAfterConflict = try db.fetchAllAppShortcuts()
        #expect(allAfterConflict.count == 1)
        #expect(allAfterConflict["com.apple.Safari"]?.spec == optionT)
        #expect(allAfterConflict["com.apple.Terminal"] == nil)

        // Updating Safari's shortcut and removing it works cleanly.
        try db.saveAppShortcut(appKey: "com.apple.Safari", spec: cmdShiftS)
        #expect(try db.fetchAllAppShortcuts()["com.apple.Safari"]?.spec == cmdShiftS)

        try db.removeAppShortcut(forAppKey: "com.apple.Safari")
        #expect(try db.fetchAllAppShortcuts().isEmpty)
    }
}

@Suite("HyperKeyProcessor")
struct HyperKeyProcessorTests {
    @Test("Quick press swallows trigger keyDown and keyUp without injecting or emitting")
    func quickPressDoesNothing() {
        var processor = HyperKeyProcessor(isEnabled: true)

        let down = processor.process(type: .keyDown, keyCode: HyperKeyProcessor.triggerKeyCode, flags: [])
        #expect(down == .swallow)
        #expect(processor.isHyperHeld == true)

        let up = processor.process(type: .keyUp, keyCode: HyperKeyProcessor.triggerKeyCode, flags: [])
        #expect(up == .swallow)
        #expect(processor.isHyperHeld == false)

        // Subsequent keystrokes are completely unaffected
        let normalKey = processor.process(type: .keyDown, keyCode: UInt16(kVK_ANSI_A), flags: [])
        #expect(normalKey == .passThrough)
    }

    @Test("Holding Hyper injects Control + Command + Option and strips AlphaShift")
    func holdingInjectsHyperModifiers() {
        var processor = HyperKeyProcessor(isEnabled: true)
        _ = processor.process(type: .keyDown, keyCode: HyperKeyProcessor.triggerKeyCode, flags: [])

        let tDown = processor.process(
            type: .keyDown,
            keyCode: UInt16(kVK_ANSI_T),
            flags: [.maskAlphaShift]
        )
        guard case .rewriteFlags(let downFlags) = tDown else {
            Issue.record("Expected rewritten flags while Hyper is held")
            return
        }
        #expect(downFlags.contains(.maskControl))
        #expect(downFlags.contains(.maskCommand))
        #expect(downFlags.contains(.maskAlternate))
        #expect(!downFlags.contains(.maskShift))
        #expect(!downFlags.contains(.maskAlphaShift))

        // Preserves Shift when user holds Shift alongside Hyper
        let shiftTDown = processor.process(
            type: .keyDown,
            keyCode: UInt16(kVK_ANSI_T),
            flags: [.maskShift]
        )
        guard case .rewriteFlags(let shiftFlags) = shiftTDown else {
            Issue.record("Expected rewritten flags with Shift preserved")
            return
        }
        #expect(shiftFlags.contains(.maskShift))
        #expect(shiftFlags.contains(.maskControl))
        #expect(shiftFlags.contains(.maskCommand))
        #expect(shiftFlags.contains(.maskAlternate))

        _ = processor.process(type: .keyUp, keyCode: HyperKeyProcessor.triggerKeyCode, flags: [])
        #expect(processor.isHyperHeld == false)
    }

    @Test("Disabling or resetting clears held Hyper state")
    func disableAndReset() {
        var processor = HyperKeyProcessor(isEnabled: true)
        _ = processor.process(type: .keyDown, keyCode: HyperKeyProcessor.triggerKeyCode, flags: [])
        #expect(processor.isHyperHeld == true)

        processor.isEnabled = false
        #expect(processor.isHyperHeld == false)
        #expect(processor.process(type: .keyDown, keyCode: HyperKeyProcessor.triggerKeyCode, flags: []) == .passThrough)

        processor.isEnabled = true
        _ = processor.process(type: .keyDown, keyCode: HyperKeyProcessor.triggerKeyCode, flags: [])
        processor.reset()
        #expect(processor.isHyperHeld == false)
    }
}

@Suite("Clipboard History")
struct ClipboardHistoryTests {
    @Test("Default command shortcuts seed Option+V, Cmd+Shift+T, and Cmd+Shift+D once while staying editable")
    func defaultCommandShortcutSeeding() throws {
        #expect(HotkeySpec.defaultClipboardHistory.displayString == "⌥V")
        #expect(HotkeySpec.defaultOcrRegion.displayString == "⇧⌘T")
        #expect(HotkeySpec.defaultOcrYomitan.displayString == "⇧⌘D")
        #expect(LauncherCommand.ocrFullscreen.defaultShortcut == nil)
        #expect(LauncherCommand.all.count == 7)

        let db = try DatabaseManager(inMemory: true)
        try db.seedDefaultShortcutsIfNeeded(LauncherCommand.defaultShortcutSeeds)

        let seeded = try db.fetchAllAppShortcuts()
        #expect(seeded[LauncherCommand.clipboardHistory.commandKey]?.spec == HotkeySpec.defaultClipboardHistory)
        #expect(seeded[LauncherCommand.ocrRegion.commandKey]?.spec == HotkeySpec.defaultOcrRegion)
        #expect(seeded[LauncherCommand.yomitanOcrLookup.commandKey]?.spec == HotkeySpec.defaultOcrYomitan)
        #expect(seeded[LauncherCommand.ocrFullscreen.commandKey] == nil)

        // Removing a seeded shortcut persists across subsequent seed calls.
        try db.removeAppShortcut(forAppKey: LauncherCommand.ocrRegion.commandKey)
        try db.seedDefaultShortcutsIfNeeded(LauncherCommand.defaultShortcutSeeds)
        let afterRemoval = try db.fetchAllAppShortcuts()
        #expect(afterRemoval[LauncherCommand.ocrRegion.commandKey] == nil)
    }

    @Test("Classifies file URLs into image, video, and file without duplicating data")
    func fileURLClassification() {
        #expect(ClipboardEntry.classifyFileURL(URL(fileURLWithPath: "/tmp/photo.png")) == .image)
        #expect(ClipboardEntry.classifyFileURL(URL(fileURLWithPath: "/tmp/clip.mp4")) == .video)
        #expect(ClipboardEntry.classifyFileURL(URL(fileURLWithPath: "/tmp/screen.mov")) == .video)
        #expect(ClipboardEntry.classifyFileURL(URL(fileURLWithPath: "/tmp/notes.md")) == .file)
        #expect(ClipboardEntry.classifyFileURL(URL(fileURLWithPath: "/tmp/SomeFolder")) == .file)
    }

    @Test("Pins appear at top while default selection focuses newest unpinned entry")
    func pinningOrderAndDefaultFocus() throws {
        let db = try DatabaseManager(inMemory: true)
        let t0 = Date(timeIntervalSince1970: 1_000)

        let first = try db.upsertClipboardEntry(
            kind: .text,
            contentHash: "hash1",
            textContent: "Pinned snippet",
            createdAt: t0
        ).entry
        try db.setClipboardEntryPinned(id: first.id, isPinned: true, at: t0.addingTimeInterval(5))

        _ = try db.upsertClipboardEntry(
            kind: .text,
            contentHash: "hash2",
            textContent: "Older unpinned",
            createdAt: t0.addingTimeInterval(10)
        )
        _ = try db.upsertClipboardEntry(
            kind: .file,
            contentHash: "hash3",
            filePaths: ["/Users/suhas/Desktop/demo.mov"],
            createdAt: t0.addingTimeInterval(20)
        )

        let entries = try db.fetchClipboardEntries()
        #expect(entries.count == 3)
        // Pinned stays at index 0; newest unpinned is at index 1.
        #expect(entries[0].isPinned == true)
        #expect(entries[0].textContent == "Pinned snippet")
        #expect(entries[1].filePaths == ["/Users/suhas/Desktop/demo.mov"])
        #expect(entries[2].textContent == "Older unpinned")

        // Default selection skips pinned items and prioritizes the newest unpinned entry!
        #expect(ClipboardEntry.defaultSelectionIndex(in: entries) == 1)

        // When all items are pinned, falls back to index 0.
        try db.setClipboardEntryPinned(id: entries[1].id, isPinned: true, at: t0.addingTimeInterval(25))
        try db.setClipboardEntryPinned(id: entries[2].id, isPinned: true, at: t0.addingTimeInterval(30))
        let allPinned = try db.fetchClipboardEntries()
        #expect(ClipboardEntry.defaultSelectionIndex(in: allPinned) == 0)
    }

    @Test("Deduplicates by hash, prunes unpinned beyond limit, and returns media for deletion")
    func deduplicatePruneAndDelete() throws {
        let db = try DatabaseManager(inMemory: true)
        let t0 = Date(timeIntervalSince1970: 2_000)

        let e1 = try db.upsertClipboardEntry(
            kind: .image,
            contentHash: "img1",
            mediaFileName: "img1.png",
            createdAt: t0,
            maxUnpinnedCount: 2
        )
        #expect(e1.prunedMediaFiles.isEmpty)

        // Re-copying same hash updates timestamp instead of inserting duplicate row.
        let e1Again = try db.upsertClipboardEntry(
            kind: .image,
            contentHash: "img1",
            mediaFileName: "img1.png",
            createdAt: t0.addingTimeInterval(5),
            maxUnpinnedCount: 2
        )
        #expect(e1Again.entry.id == e1.entry.id)
        #expect(try db.fetchClipboardEntries().count == 1)

        // Adding 2 more unpinned items with maxUnpinnedCount = 2 prunes the oldest (img1.png).
        _ = try db.upsertClipboardEntry(kind: .text, contentHash: "t2", textContent: "two", createdAt: t0.addingTimeInterval(10), maxUnpinnedCount: 2)
        let third = try db.upsertClipboardEntry(kind: .text, contentHash: "t3", textContent: "three", createdAt: t0.addingTimeInterval(15), maxUnpinnedCount: 2)
        #expect(third.prunedMediaFiles == ["img1.png"])
        #expect(try db.fetchClipboardEntries().count == 2)

        // Deleting an entry returns its mediaFileName if present.
        let mediaEntry = try db.upsertClipboardEntry(kind: .image, contentHash: "img2", mediaFileName: "img2.png", createdAt: t0.addingTimeInterval(20), maxUnpinnedCount: 10).entry
        let deletedMedia = try db.deleteClipboardEntry(id: mediaEntry.id)
        #expect(deletedMedia == "img2.png")
    }

    @Test("Scales high-resolution previews down while preserving aspect ratio and form-fits window")
    func aspectFitPreviewBounds() {
        let maxBox = NSSize(width: 580, height: 315)

        // 4K 16:9 image scales down to fit height (315) -> 560x315
        let landscape = ClipboardPreviewPanel.aspectFitSize(for: NSSize(width: 3840, height: 2160), maxSize: maxBox)
        #expect(landscape.width == 560)
        #expect(landscape.height == 315)

        // Tall 1:4 image scales down to fit height (315) -> 78x315
        let portrait = ClipboardPreviewPanel.aspectFitSize(for: NSSize(width: 1000, height: 4000), maxSize: maxBox)
        #expect(portrait.width == 78)
        #expect(portrait.height == 315)

        // Small image is not upscaled
        let small = ClipboardPreviewPanel.aspectFitSize(for: NSSize(width: 120, height: 90), maxSize: maxBox)
        #expect(small == NSSize(width: 120, height: 90))

        // 1440x1440 square image on a 1728x1080 screen gets a large square-fitting window
        let screenFrame = NSRect(x: 0, y: 0, width: 1728, height: 1080)
        let squareWindow = ClipboardPreviewPanel.mediaWindowSize(
            forContentSize: NSSize(width: 1440, height: 1440),
            visibleScreenFrame: screenFrame
        )
        let innerWidth = squareWindow.width - ClipboardPreviewPanel.chromeWidthPadding
        let innerHeight = squareWindow.height - ClipboardPreviewPanel.chromeHeight
        #expect(innerWidth == innerHeight)
        #expect(innerWidth > 700)
    }
}

@Suite("OCR & Built-in Commands")
struct OcrAndCommandTests {
    @Test("Cleans English and Japanese OCR lines without corrupting spacing")
    func cleanOcrLines() {
        let english = OcrService.cleanOcrText(["Hello", "world", "from OCR"])
        #expect(english == "Hello world from OCR")

        let japanese = OcrService.cleanOcrText(["日本語の", "テストです"])
        #expect(japanese == "日本語のテストです")

        let mixed = OcrService.cleanOcrText(["", "  SysUtilities  ", "日本語"])
        #expect(mixed == "SysUtilities日本語")
    }

    @Test("SearchEngine exposes Clipboard History and OCR commands alongside apps")
    func commandsAppearInLauncherSearch() throws {
        let db = try DatabaseManager(inMemory: true)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let indexer = AppIndexer(directories: [tempDir])
        _ = indexer.refresh()

        let engine = SearchEngine(
            appIndexer: indexer,
            database: db,
            evaluator: ExpressionEvaluator(currencyService: CurrencyService(database: db))
        )

        let emptyResults = engine.search(query: "")
        let emptyIDs = emptyResults.map(\.id)
        #expect(emptyIDs.contains("cmd:cmd.clipboard"))
        #expect(emptyIDs.contains("cmd:cmd.ocr.region"))
        #expect(emptyIDs.contains("cmd:cmd.ocr.fullscreen"))

        let ocrResults = engine.search(query: "ocr")
        #expect(ocrResults.contains { $0.id == "cmd:cmd.ocr.region" })
        #expect(ocrResults.contains { $0.id == "cmd:cmd.ocr.fullscreen" })
    }
}

@Suite("Window Switcher")
struct WindowSwitcherTests {
    @Test("Reserves Cmd+Tab and Cmd+Shift+Tab from app shortcut binding")
    func reservesCmdTab() {
        #expect(HotkeySpec.windowSwitcher.validateForAppBinding() != nil)
        #expect(HotkeySpec.windowSwitcherBackward.validateForAppBinding() != nil)
    }

    @Test("Single quick Cmd+Tab switches without revealing overlay")
    func quickSingleTabSwitchesSilently() {
        var sm = WindowSwitcherStateMachine()
        let effect = sm.step(windowCount: 4, backward: false)
        #expect(effect == .scheduleHoldReveal(selectedIndex: 1))
        #expect(sm.isOverlayVisible == false)

        let chosen = sm.commitOnModifierRelease()
        #expect(chosen == 1)
        #expect(sm.isSessionActive == false)
        #expect(sm.isOverlayVisible == false)
    }

    @Test("Holding Cmd past delay reveals switcher without pressing another Tab")
    func holdCmdRevealsSwitcher() {
        var sm = WindowSwitcherStateMachine()
        _ = sm.step(windowCount: 3, backward: false)

        let revealIndex = sm.holdDelayElapsed()
        #expect(revealIndex == 1)
        #expect(sm.isOverlayVisible == true)
        #expect(sm.holdDelayElapsed() == nil)

        #expect(sm.commitOnModifierRelease() == 1)
        #expect(sm.isSessionActive == false)
    }

    @Test("Multiple Tabs show switcher immediately and cycle forward/backward")
    func multiTabCyclesAndWraps() {
        var sm = WindowSwitcherStateMachine()
        let first = sm.step(windowCount: 3, backward: false)
        #expect(first == .scheduleHoldReveal(selectedIndex: 1))

        let second = sm.step(windowCount: 3, backward: false)
        #expect(second == .showAndSelect(selectedIndex: 2))
        #expect(sm.isOverlayVisible == true)

        let third = sm.step(windowCount: 3, backward: false)
        #expect(third == .showAndSelect(selectedIndex: 0))

        let back = sm.step(windowCount: 3, backward: true)
        #expect(back == .showAndSelect(selectedIndex: 2))

        sm.cancel()
        #expect(sm.isSessionActive == false)
        #expect(sm.commitOnModifierRelease() == nil)
    }

    @Test("Starts at index 0 when frontmost app has no window at top (e.g. Finder desktop)")
    func startsAtZeroWhenFrontmostAppHasNoWindow() {
        var sm = WindowSwitcherStateMachine()
        let effect = sm.step(windowCount: 3, backward: false, startAtIndexZero: true)
        #expect(effect == .scheduleHoldReveal(selectedIndex: 0))
        #expect(sm.commitOnModifierRelease() == 0)
    }
}

@Suite("Yomitan")
struct YomitanTests {
    @Test("Japanese normalization, romaji conversion, and mora splitting")
    func japaneseUtilities() {
        #expect(YomitanJapanese.normalizeText("ＡＢＣｶﾞｷﾞ") == "ABCガギ")
        #expect(YomitanJapanese.katakanaToHiragana("カタカナ") == "かたかな")
        #expect(YomitanJapanese.hiraganaToKatakana("ひらがな") == "ヒラガナ")
        #expect(YomitanJapanese.romajiToHiragana("taberu") == "たべる")
        #expect(YomitanJapanese.romajiToHiragana("kitta") == "きった")
        #expect(YomitanJapanese.romajiToHiragana("shimbun") == "しんぶん")
        #expect(YomitanJapanese.splitMorae("きょうと") == ["きょ", "う", "と"])
        #expect(YomitanJapanese.splitMorae("たべる") == ["た", "べ", "る"])
    }

    @Test("Pure Swift Japanese deinflector recovers base forms across verbs and adjectives")
    func deinflectionRules() {
        let ate = YomitanDeinflector.deinflect("食べた").map(\.term)
        #expect(ate.contains("食べる"))

        let reading = YomitanDeinflector.deinflect("読んでいます").map(\.term)
        #expect(reading.contains("読む"))

        let couldnt = YomitanDeinflector.deinflect("できなかった").map(\.term)
        #expect(couldnt.contains("できる"))

        let notHigh = YomitanDeinflector.deinflect("高くなかった").map(\.term)
        #expect(notHigh.contains("高い"))
    }

    @Test("Glossary parser handles v3 structured content, frequencies, and pitch accent payloads")
    func glossaryAndMetaParsing() {
        let structuredJSON = """
        [
          {"type": "structured-content", "content": [
            {"tag": "ul", "content": [
              {"tag": "li", "content": "to eat"},
              {"tag": "li", "content": "to consume"}
            ]}
          ]}
        ]
        """
        let lines = YomitanGlossaryParser.parseGlossaryLines(fromJSON: structuredJSON)
        #expect(lines == ["• to eat", "• to consume"])

        // Jitendex-style part-of-speech tag spans and attribution footer
        let jitendexJSON = """
        [
          {"type": "structured-content", "content": [
            {"tag": "div", "data": {"content": "sense-group"}, "content": [
              {"tag": "span", "data": {"class": "tag", "content": "part-of-speech-info"}, "content": "noun"},
              {"tag": "span", "data": {"class": "tag", "content": "part-of-speech-info"}, "content": "suru"},
              {"tag": "span", "data": {"class": "tag", "content": "part-of-speech-info"}, "content": "transitive"},
              {"tag": "div", "data": {"content": "sense"}, "content": {
                "tag": "ul", "data": {"content": "glossary"}, "content": [
                  {"tag": "li", "content": "anime adaptation"}
                ]
              }}
            ]},
            {"tag": "div", "data": {"content": "attribution"}, "content": {
              "tag": "a", "href": "https://example.com", "content": "JMdict"
            }}
          ]}
        ]
        """
        let parsedJitendex = YomitanGlossaryParser.parseGlossary(fromJSON: jitendexJSON)
        #expect(parsedJitendex.lines == ["[noun · suru · transitive]", "• anime adaptation"])
        #expect(parsedJitendex.attributions == ["JMdict"])

        let freq = YomitanGlossaryParser.parseFrequency(
            dictionary: "JPDB",
            readingFilter: "たべる",
            dataJSON: #"{"reading":"たべる","frequency":{"value":42,"displayValue":"42㋕"}}"#
        )
        #expect(freq?.numericValue == 42)
        #expect(freq?.displayValue == "42㋕")

        let pitches = YomitanGlossaryParser.parsePitches(
            dictionary: "Kanjium",
            readingFilter: "たべる",
            dataJSON: #"{"reading":"たべる","pitches":[{"position":2,"tags":["v1"]}]}"#
        )
        #expect(pitches.count == 1)
        #expect(pitches[0].position == 2)
    }

    @Test("Importer ingests v3 directory and LookupEngine resolves terms, sentences, pitch, freq, and kanji")
    func importAndLookupPipeline() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yomitan-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let indexJSON = """
        {
          "title": "TestDict",
          "revision": "2026.1",
          "sequenced": true,
          "format": 3,
          "author": "Test"
        }
        """
        let tagBankJSON = """
        [
          ["v1", "partOfSpeech", 0, "Ichidan verb", 0],
          ["n", "partOfSpeech", 0, "Noun", 0]
        ]
        """
        let termBankJSON = """
        [
          ["食べる", "たべる", "v1", "v1", 100, ["to eat"], 1, ""],
          ["猫", "ねこ", "n", "", 90, ["cat", {"type": "structured-content", "content": "feline"}], 2, ""]
        ]
        """
        let termMetaBankJSON = """
        [
          ["食べる", "freq", {"reading": "たべる", "frequency": 120}],
          ["食べる", "pitch", {"reading": "たべる", "pitches": [{"position": 2}]}],
          ["猫", "freq", 55],
          ["猫", "pitch", {"reading": "ねこ", "pitches": [{"position": 1}]}]
        ]
        """
        let kanjiBankJSON = """
        [
          ["食", "ショク ジキ", "く.う た.べる", "v1", ["eat", "food"], {"strokes": "9", "jlpt": "N5"}]
        ]
        """
        let kanjiMetaBankJSON = """
        [
          ["食", "freq", 15]
        ]
        """

        try indexJSON.write(to: tempDir.appendingPathComponent("index.json"), atomically: true, encoding: .utf8)
        try tagBankJSON.write(to: tempDir.appendingPathComponent("tag_bank_1.json"), atomically: true, encoding: .utf8)
        try termBankJSON.write(to: tempDir.appendingPathComponent("term_bank_1.json"), atomically: true, encoding: .utf8)
        try termMetaBankJSON.write(to: tempDir.appendingPathComponent("term_meta_bank_1.json"), atomically: true, encoding: .utf8)
        try kanjiBankJSON.write(to: tempDir.appendingPathComponent("kanji_bank_1.json"), atomically: true, encoding: .utf8)
        try kanjiMetaBankJSON.write(to: tempDir.appendingPathComponent("kanji_meta_bank_1.json"), atomically: true, encoding: .utf8)

        let db = try YomitanDatabase(inMemory: true)
        let summary = try await YomitanImporter.importExtractedDirectory(at: tempDir, into: db)
        #expect(summary.title == "TestDict")
        #expect(summary.termCount == 2)
        #expect(summary.termMetaCount == 4)
        #expect(summary.kanjiCount == 1)

        let engine = YomitanLookupEngine(database: db)

        // Conjugated verb lookup + pitch + frequency + kanji breakdown
        let conjugated = engine.lookup("食べなかった")
        #expect(conjugated.hasEnabledDictionaries == true)
        #expect(conjugated.terms.first?.expression == "食べる")
        #expect(conjugated.terms.first?.pitches.first?.position == 2)
        #expect(conjugated.terms.first?.frequencies.first?.numericValue == 120)
        #expect(conjugated.kanji.first?.character == "食")
        #expect(conjugated.kanji.first?.stats["strokes"] == "9")
        #expect(conjugated.kanji.first?.frequencies.first?.numericValue == 15)

        // Romaji lookup
        let romaji = engine.lookup("neko")
        #expect(romaji.terms.first?.expression == "猫")

        // Sentence segmentation (OCR sentence)
        let sentence = engine.lookup("猫を食べた")
        let tokenExpressions = sentence.tokens.map(\.baseExpression)
        #expect(tokenExpressions.contains("猫"))
        #expect(tokenExpressions.contains("食べる"))

        // Disabling dictionary suppresses results
        try db.setDictionaryEnabled(title: "TestDict", enabled: false)
        engine.invalidateCaches()
        let disabledOutcome = engine.lookup("食べる")
        #expect(disabledOutcome.hasEnabledDictionaries == false)
        #expect(disabledOutcome.terms.isEmpty)
    }

    @Test("Sentence segmentation prefers general dictionary words over kana-only JMnedict names")
    func sentenceSegmentationSkipsKanaOnlyProperNames() async throws {
        let baseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yomitan-seg-\(UUID().uuidString)", isDirectory: true)
        let generalDir = baseDir.appendingPathComponent("general", isDirectory: true)
        let namesDir = baseDir.appendingPathComponent("names", isDirectory: true)
        try FileManager.default.createDirectory(at: generalDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: namesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }

        try #"{"title":"Jitendex","revision":"1","sequenced":true,"format":3}"#
            .write(to: generalDir.appendingPathComponent("index.json"), atomically: true, encoding: .utf8)
        try """
        [
          ["こと", "こと", "", "", 200, ["thing; matter"], 1, ""],
          ["ない", "ない", "adj-i", "adj-i", 200, ["nonexistent"], 2, ""],
          ["聞く", "きく", "v5", "v5", 200, ["to hear"], 3, ""]
        ]
        """.write(to: generalDir.appendingPathComponent("term_bank_1.json"), atomically: true, encoding: .utf8)

        try #"{"title":"JMnedict","revision":"1","sequenced":true,"format":3}"#
            .write(to: namesDir.appendingPathComponent("index.json"), atomically: true, encoding: .utf8)
        try """
        [
          ["ことな", "ことな", "", "", 0, ["Kotona (female name)"], 1, ""]
        ]
        """.write(to: namesDir.appendingPathComponent("term_bank_1.json"), atomically: true, encoding: .utf8)

        let db = try YomitanDatabase(inMemory: true)
        _ = try await YomitanImporter.importExtractedDirectory(at: generalDir, into: db)
        _ = try await YomitanImporter.importExtractedDirectory(at: namesDir, into: db)

        let engine = YomitanLookupEngine(database: db)
        let outcome = engine.lookup("聞いたことない")
        let bases = outcome.tokens.map(\.baseExpression)
        #expect(bases == ["聞く", "こと", "ない"])
    }
}

@Suite("MiddleClick")
struct MiddleClickTests {
    @Test("C-ABI MTTouch struct matches 96-byte MultitouchSupport stride")
    func touchLayout() {
        #expect(MemoryLayout<MTTouch>.stride == 96)
    }

    @Test("Emits middle click on quick stationary 3-finger tap and rejects holds, drags, 4 fingers, and double-fires")
    func threeFingerTapStateMachine() {
        var sm = MiddleClickTapStateMachine()
        let p3: [SIMD2<Float>] = [SIMD2(0.2, 0.3), SIMD2(0.4, 0.3), SIMD2(0.6, 0.3)]

        // Quick stationary 3-finger tap (< 300ms, < 0.05 distance delta) -> true on release
        #expect(sm.processFrame(fingerPositions: p3, timestamp: 1.00) == false)
        #expect(sm.processFrame(fingerPositions: p3, timestamp: 1.10) == false)
        #expect(sm.processFrame(fingerPositions: [], timestamp: 1.15) == true)

        // Immediate second tap inside 90ms cooldown -> suppressed
        #expect(sm.processFrame(fingerPositions: p3, timestamp: 1.18) == false)
        #expect(sm.processFrame(fingerPositions: [], timestamp: 1.21) == false)

        // 4 fingers arriving cancels gesture
        let p4 = p3 + [SIMD2(0.8, 0.3)]
        #expect(sm.processFrame(fingerPositions: p3, timestamp: 2.00) == false)
        #expect(sm.processFrame(fingerPositions: p4, timestamp: 2.05) == false)
        #expect(sm.processFrame(fingerPositions: [], timestamp: 2.10) == false)

        // Moving too far (> 0.05 Manhattan delta) cancels gesture
        let moved: [SIMD2<Float>] = [SIMD2(0.3, 0.3), SIMD2(0.5, 0.3), SIMD2(0.7, 0.3)]
        #expect(sm.processFrame(fingerPositions: p3, timestamp: 3.00) == false)
        #expect(sm.processFrame(fingerPositions: moved, timestamp: 3.08) == false)
        #expect(sm.processFrame(fingerPositions: [], timestamp: 3.12) == false)

        // Holding > 300ms cancels gesture
        #expect(sm.processFrame(fingerPositions: p3, timestamp: 4.00) == false)
        #expect(sm.processFrame(fingerPositions: p3, timestamp: 4.35) == false)
        #expect(sm.processFrame(fingerPositions: [], timestamp: 4.40) == false)
    }

    @Test("MiddleClickController attaches and detaches trackpad callbacks without trapping")
    @MainActor
    func controllerStartAndStopLifecycle() {
        let controller = MiddleClickController()
        controller.start()
        controller.stop()
    }
}

@Suite("System Settings Panes")
struct SystemSettingsPaneTests {
    @Test("All SystemSettingsPane keys are unique and URLs parse cleanly")
    func registryIntegrity() {
        let keys = Set(SystemSettingsPane.all.map(\.paneKey))
        #expect(keys.count == SystemSettingsPane.all.count)
        for pane in SystemSettingsPane.all {
            #expect(pane.url != nil)
            #expect(SystemSettingsPane.byKey(pane.paneKey) == pane)
        }
    }

    @Test("SearchEngine surfaces System Settings deep links only when querying")
    func searchEngineIncludesSettingsPanesOnQuery() throws {
        let db = try DatabaseManager(inMemory: true)
        let engine = SearchEngine(
            appIndexer: AppIndexer(directories: []),
            database: db,
            evaluator: ExpressionEvaluator(currencyService: CurrencyService(database: db))
        )

        // Empty query keeps the default launcher clean (apps + commands only).
        #expect(engine.search(query: "").count == LauncherCommand.all.count)

        let bluetoothResults = engine.search(query: "bluetooth")
        let hasBluetooth = bluetoothResults.contains {
            if case .systemSetting(let pane, _, _, _) = $0 {
                return pane.paneKey == "syspref.bluetooth"
            }
            return false
        }
        #expect(hasBluetooth)

        let screenRecResults = engine.search(query: "screen recording")
        let hasScreenRec = screenRecResults.contains {
            if case .systemSetting(let pane, _, _, _) = $0 {
                return pane.paneKey == "syspref.privacy.screenrecording"
            }
            return false
        }
        #expect(hasScreenRec)
    }
}

@Suite("InstantSpaceSwitcher")
struct InstantSpaceSwitcherTests {
    @Test("Matches Ctrl+Opt+Cmd (Hyper) + J/K and 1..0 hotkeys accurately")
    func hotkeyMatching() {
        let hyper: HotkeyModifiers = [.control, .option, .command]

        #expect(InstantSpaceAction.from(spec: HotkeySpec(keyCode: UInt16(kVK_ANSI_J), modifiers: hyper)) == .previous)
        #expect(InstantSpaceAction.from(spec: HotkeySpec(keyCode: UInt16(kVK_ANSI_K), modifiers: hyper)) == .next)
        #expect(InstantSpaceAction.from(spec: HotkeySpec(keyCode: UInt16(kVK_ANSI_1), modifiers: hyper)) == .space(0))
        #expect(InstantSpaceAction.from(spec: HotkeySpec(keyCode: UInt16(kVK_ANSI_5), modifiers: hyper)) == .space(4))
        #expect(InstantSpaceAction.from(spec: HotkeySpec(keyCode: UInt16(kVK_ANSI_9), modifiers: hyper)) == .space(8))
        #expect(InstantSpaceAction.from(spec: HotkeySpec(keyCode: UInt16(kVK_ANSI_0), modifiers: hyper)) == .space(9))

        // Non-hyper modifiers (e.g. missing Option, or Shift included) must not match.
        #expect(InstantSpaceAction.from(spec: HotkeySpec(keyCode: UInt16(kVK_ANSI_J), modifiers: [.command, .control])) == nil)
        #expect(InstantSpaceAction.from(spec: HotkeySpec(keyCode: UInt16(kVK_ANSI_J), modifiers: [hyper, .shift])) == nil)
        #expect(InstantSpaceAction.from(spec: HotkeySpec(keyCode: UInt16(kVK_ANSI_H), modifiers: hyper)) == nil)
    }

    @Test("Builds 68-byte and 96-byte raw IOHID payloads matching Apple Dock gesture queue format")
    @MainActor
    func iohidPayloadSerialization() {
        let beganPayload = InstantSpaceSwitcherController.buildIOHIDPayload(
            timestamp: 123456,
            phase: 1,
            motion: 1,
            progress: -0.000016,
            posX: 0.1,
            posY: 0.0,
            velX: 0.0,
            velY: 0.0,
            swipeMask: 0
        )
        #expect(beganPayload.count == 68)

        let endedPayload = InstantSpaceSwitcherController.buildIOHIDPayload(
            timestamp: 123999,
            phase: 4,
            motion: 1,
            progress: -0.000016,
            posX: 0.1,
            posY: 0.0,
            velX: -9999.0,
            velY: 0.0,
            swipeMask: 0
        )
        #expect(endedPayload.count == 96)
    }

    @Test("Fixed 16.16 conversion preserves small nonzero progress sign")
    @MainActor
    func fixed1616Conversion() {
        #expect(InstantSpaceSwitcherController.doubleToFixed1616(0.000016) == 1)
        #expect(InstantSpaceSwitcherController.doubleToFixed1616(-0.000016) == -1)
        #expect(InstantSpaceSwitcherController.doubleToFixed1616(0.0) == 0)
    }
}

@Suite("Mouse Enhancements")
struct MouseEnhancementsTests {
    @Test("Notch hitbox matches centered 176x30 region at top of display bounds")
    func notchHitTesting() {
        let displayBounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
        // Center is x = 756 -> notch x in [668, 844], y in [0, 30]
        #expect(MouseActionsLogic.isUnderNotch(cursorLocation: CGPoint(x: 756, y: 12), displayBounds: displayBounds) == true)
        #expect(MouseActionsLogic.isUnderNotch(cursorLocation: CGPoint(x: 668, y: 30), displayBounds: displayBounds) == true)
        #expect(MouseActionsLogic.isUnderNotch(cursorLocation: CGPoint(x: 844, y: 0), displayBounds: displayBounds) == true)

        // Outside notch width or below notch height
        #expect(MouseActionsLogic.isUnderNotch(cursorLocation: CGPoint(x: 660, y: 12), displayBounds: displayBounds) == false)
        #expect(MouseActionsLogic.isUnderNotch(cursorLocation: CGPoint(x: 756, y: 31), displayBounds: displayBounds) == false)
        #expect(MouseActionsLogic.isUnderNotch(cursorLocation: CGPoint(x: 756, y: -1), displayBounds: displayBounds) == false)
    }

    @Test("Reverse mouse scroll inverts discrete mouse wheel deltas and preserves trackpad")
    func reverseMouseScrollLogic() {
        // Trackpad (isContinuous == 1) must pass through untouched
        #expect(MouseActionsLogic.reversedMouseScrollDeltas(deltaY: -5, deltaX: 2, isContinuous: 1) == nil)

        // Discrete mouse wheel (isContinuous == 0) gets inverted
        let reversed = MouseActionsLogic.reversedMouseScrollDeltas(deltaY: -3, deltaX: 4, isContinuous: 0)
        #expect(reversed?.deltaY == 3)
        #expect(reversed?.deltaX == -4)
    }
}

@Suite("NoiseCancelling")
struct NoiseCancellingTests {
    private final class MockAudioSystem: AudioSystem, @unchecked Sendable {
        var devices: [MicDevice]
        var defaultUID: String
        var listener: (@Sendable () -> Void)?

        init(devices: [MicDevice], defaultUID: String) {
            self.devices = devices
            self.defaultUID = defaultUID
        }

        func inputDevices() -> [MicDevice] { devices }
        func defaultInputDeviceUID() -> String { defaultUID }
        func onDevicesChanged(_ cb: @escaping @Sendable () -> Void) { listener = cb }
    }

    @Test("Lock-free SPSC ring writes, reads, and reports fill level accurately")
    func spscRingRoundTrip() throws {
        let ring = try #require(spsc_create(16))
        defer { spsc_destroy(ring) }

        let input: [Float] = [1, 2, 3, 4, 5]
        let written = input.withUnsafeBufferPointer { spsc_write(ring, $0.baseAddress, UInt32(input.count)) }
        #expect(written == 5)
        #expect(spsc_fill(ring) == 5)

        var output = [Float](repeating: 0, count: 5)
        let read = output.withUnsafeMutableBufferPointer { spsc_read(ring, $0.baseAddress, 5) }
        #expect(read == 5)
        #expect(output == input)
        #expect(spsc_fill(ring) == 0)
    }

    @Test("AudioConverter resampler converts 44.1kHz mono frames to 48kHz")
    func audioConverterResampler() throws {
        let rs = try #require(rs_create(44100.0, 48000.0))
        defer { rs_destroy(rs) }

        let input = [Float](repeating: 0.25, count: 441)
        var output = [Float](repeating: 0, count: 600)
        let outCount = UInt32(output.count)
        let produced = input.withUnsafeBufferPointer { ip in
            output.withUnsafeMutableBufferPointer { op in
                rs_process(rs, ip.baseAddress, UInt32(input.count), op.baseAddress, outCount)
            }
        }
        #expect(produced >= 450 && produced <= 512)
    }

    @Test("On-demand passthrough activates only when enabled, bridge is ready, and virtual mic is in use")
    @MainActor
    func onDemandPassthroughPolicy() {
        // Disabled: stays off even if virtual mic is read
        #expect(NoiseCancellingController.shouldRunPassthrough(
            enabled: false,
            virtualMicInUse: true,
            bridgeReady: true,
            hasPhysicalMic: true
        ) == false)

        // Armed & idle (no app reading SysUtilities Microphone): stays off so menu-bar mic dot stays hidden
        #expect(NoiseCancellingController.shouldRunPassthrough(
            enabled: true,
            virtualMicInUse: false,
            bridgeReady: true,
            hasPhysicalMic: true
        ) == false)

        // External app actively reading SysUtilities Microphone: starts passthrough
        #expect(NoiseCancellingController.shouldRunPassthrough(
            enabled: true,
            virtualMicInUse: true,
            bridgeReady: true,
            hasPhysicalMic: true
        ) == true)

        // Missing bridge or physical mic: stays off
        #expect(NoiseCancellingController.shouldRunPassthrough(
            enabled: true,
            virtualMicInUse: true,
            bridgeReady: false,
            hasPhysicalMic: true
        ) == false)
        #expect(NoiseCancellingController.shouldRunPassthrough(
            enabled: true,
            virtualMicInUse: true,
            bridgeReady: true,
            hasPhysicalMic: false
        ) == false)
    }

    @Test("DeviceMonitor hides SysUtilities virtual audio devices and falls back on unplug")
    func deviceMonitorFallback() {
        let sys = MockAudioSystem(
            devices: [
                MicDevice(uid: "SysUtilitiesMicrophone", name: "SysUtilities Microphone"),
                MicDevice(uid: "SysUtilitiesBridge", name: "SysUtilities Bridge"),
                MicDevice(uid: "usb-mic", name: "USB Mic"),
                MicDevice(uid: "builtin-mic", name: "MacBook Pro Mic")
            ],
            defaultUID: "builtin-mic"
        )
        let monitor = DeviceMonitor(system: sys)
        #expect(monitor.physicalInputs.count == 2)
        monitor.select(uid: "usb-mic")

        let rebuiltBox = OSAllocatedUnfairLock<MicDevice?>(initialState: nil)
        monitor.onNeedRebuild = { device in
            rebuiltBox.withLock { $0 = device }
        }
        sys.devices = [MicDevice(uid: "builtin-mic", name: "MacBook Pro Mic")]
        sys.listener?()

        #expect(rebuiltBox.withLock { $0 }?.uid == "builtin-mic")
        #expect(monitor.selectedUID == "builtin-mic")
    }
}

@Suite("Emoji Picker")
struct EmojiPickerTests {
    @Test("Emoji Picker command appears in main launcher search alongside apps")
    func emojiCommandAppearsInLauncher() throws {
        let db = try DatabaseManager(inMemory: true)
        let engine = SearchEngine(
            appIndexer: AppIndexer(directories: []),
            database: db,
            evaluator: ExpressionEvaluator(currencyService: CurrencyService(database: db))
        )

        let emptyIDs = engine.search(query: "").map(\.id)
        #expect(emptyIDs.contains("cmd:cmd.emoji"))

        let emojiResults = engine.search(query: "emoji")
        #expect(emojiResults.contains { $0.id == "cmd:cmd.emoji" })

        let selectorResults = engine.search(query: "emoji selector")
        #expect(selectorResults.contains { $0.id == "cmd:cmd.emoji" })
    }

    @Test("EmojiCatalog contains unique non-empty emojis searchable by name and keywords")
    func emojiCatalogSearch() {
        #expect(EmojiCatalog.all.count > 1500)
        let uniqueChars = Set(EmojiCatalog.all.map(\.character))
        #expect(uniqueChars.count == EmojiCatalog.all.count)

        let fireResults = EmojiSearchEngine.search(query: "fire", usageByEmoji: [:])
        #expect(fireResults.first?.character == "🔥")

        let lolResults = EmojiSearchEngine.search(query: "lol", usageByEmoji: [:])
        #expect(lolResults.contains { $0.character == "😂" || $0.character == "🤣" })

        let rocketResults = EmojiSearchEngine.search(query: "rocket", usageByEmoji: [:])
        #expect(rocketResults.first?.character == "🚀")
    }

    @Test("Recording emoji usage promotes frequently used emojis to the top on empty query")
    func emojiFrecencyPersistence() throws {
        let db = try DatabaseManager(inMemory: true)
        let now = Date()
        try db.recordEmojiUse(emoji: "🚀", at: now)
        try db.recordEmojiUse(emoji: "🚀", at: now)
        try db.recordEmojiUse(emoji: "🔥", at: now.addingTimeInterval(-3600))

        let engine = SearchEngine(
            appIndexer: AppIndexer(directories: []),
            database: db,
            evaluator: ExpressionEvaluator(currencyService: CurrencyService(database: db))
        )

        let results = engine.searchEmojis(query: "", now: now)
        #expect(results.count == EmojiCatalog.all.count)
        #expect(results[0].character == "🚀")
        #expect(results[1].character == "🔥")
    }
}
