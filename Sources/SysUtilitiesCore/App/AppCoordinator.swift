import AppKit

/// Top-level application coordinator wiring database persistence, app indexing,
/// expression/currency evaluation, global `Cmd + Space` hotkey interception, and UI presentation.
@MainActor
public final class AppCoordinator: NSObject, NSApplicationDelegate, NSSharingServicePickerDelegate {
    private var database: DatabaseManager!
    private var appIndexer: AppIndexer!
    private var currencyService: CurrencyService!
    private var timezoneService: TimezoneService!
    private var evaluator: ExpressionEvaluator!
    private var searchEngine: SearchEngine!
    private var clipboardMonitor: ClipboardMonitor!
    private var clipboardMediaDirectory: URL!
    private var yomitanDatabase: YomitanDatabase!
    private var yomitanLookupEngine: YomitanLookupEngine!

    private var panel: LauncherPanel!
    private var previewPanel: ClipboardPreviewPanel!
    private var yomitanPanel: YomitanPanel!
    private var yomitanViewController: YomitanViewController!
    private var settingsPanel: SettingsPanel!
    private var settingsViewController: SettingsViewController!
    private var statusHUDPanel: StatusHUDPanel!
    private var viewController: LauncherViewController!
    private var hotkeyMonitor: GlobalHotkeyMonitor!
    private var hyperKeyRemapper: HyperKeyRemapper!
    private var windowSwitcherController: WindowSwitcherController!
    private var middleClickController: MiddleClickController!
    private var instantSpaceSwitcherController: InstantSpaceSwitcherController!
    private var mouseEnhancementsController: MouseEnhancementsController!
    private var noiseCancellingController: NoiseCancellingController!
    private var menuBarController: MenuBarController!

    private var previousFrontmostApp: NSRunningApplication?
    private var appShortcutsByKey: [String: AppShortcutRecord] = [:]
    private var wakeObserver: NSObjectProtocol?
    private var suppressAutoHide = false
    private var isRunningOCR = false

    private static let hyperKeyPreferenceKey = "hyperKeyEnabled"
    private static let windowSwitcherPreferenceKey = "windowSwitcherEnabled"
    private static let middleClickPreferenceKey = "middleClickEnabled"
    private static let instantSpaceSwitcherPreferenceKey = "instantSpaceSwitcherEnabled"
    private static let mouseActionsPreferenceKey = "mouseActionsEnabled"
    private static let reverseMouseScrollPreferenceKey = "reverseMouseScrollEnabled"
    private var isHyperKeyEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.hyperKeyPreferenceKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.hyperKeyPreferenceKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.hyperKeyPreferenceKey)
        }
    }

    private var isWindowSwitcherEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.windowSwitcherPreferenceKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.windowSwitcherPreferenceKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.windowSwitcherPreferenceKey)
        }
    }

    private var isMiddleClickEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.middleClickPreferenceKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.middleClickPreferenceKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.middleClickPreferenceKey)
        }
    }

    private var isInstantSpaceSwitcherEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.instantSpaceSwitcherPreferenceKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.instantSpaceSwitcherPreferenceKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.instantSpaceSwitcherPreferenceKey)
        }
    }

    private var isMouseActionsEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.mouseActionsPreferenceKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.mouseActionsPreferenceKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.mouseActionsPreferenceKey)
        }
    }

    private var isReverseMouseScrollEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.reverseMouseScrollPreferenceKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Self.reverseMouseScrollPreferenceKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.reverseMouseScrollPreferenceKey)
        }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        migrateLegacyStorageIfNeeded()

        do {
            database = try DatabaseManager()
        } catch {
            NSLog("SysUtilities failed to open SQLite database, falling back to in-memory DB: \(error)")
            database = try! DatabaseManager(inMemory: true)
        }

        appIndexer = AppIndexer()
        _ = appIndexer.refresh()

        currencyService = CurrencyService(database: database)
        currencyService.refreshIfNeeded()

        timezoneService = TimezoneService()
        evaluator = ExpressionEvaluator(
            currencyService: currencyService,
            timezoneService: timezoneService
        )
        searchEngine = SearchEngine(
            appIndexer: appIndexer,
            database: database,
            evaluator: evaluator
        )

        clipboardMediaDirectory = (try? ClipboardEntry.defaultMediaDirectory())
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("SysUtilitiesClipboardMedia", isDirectory: true)
        clipboardMonitor = ClipboardMonitor(
            database: database,
            mediaDirectory: clipboardMediaDirectory
        )
        clipboardMonitor.onEntriesChanged = { [weak self] in
            guard let self, self.panel.isVisible, self.viewController.mode == .clipboard else { return }
            self.viewController.reloadResults(resetSelection: false)
        }

        hyperKeyRemapper = HyperKeyRemapper()
        windowSwitcherController = WindowSwitcherController { [weak self] in
            self?.hotkeyMonitor?.clearWindowSwitcherSession()
        }
        middleClickController = MiddleClickController()
        instantSpaceSwitcherController = InstantSpaceSwitcherController()
        mouseEnhancementsController = MouseEnhancementsController(
            onSpaceAction: { [weak self] action in
                self?.instantSpaceSwitcherController.perform(action)
            },
            onToggleMissionControl: {
                MouseEnhancementsController.toggleMissionControl()
            }
        )
        noiseCancellingController = NoiseCancellingController()
        noiseCancellingController.onStatusChanged = { [weak self] in
            self?.settingsViewController?.refreshState()
        }

        do {
            yomitanDatabase = try YomitanDatabase()
        } catch {
            NSLog("SysUtilities failed to open Yomitan SQLite database, falling back to in-memory DB: \(error)")
            yomitanDatabase = try! YomitanDatabase(inMemory: true)
        }
        yomitanLookupEngine = YomitanLookupEngine(database: yomitanDatabase)

        setupPanel()
        setupMenuBar()
        setupHotkeyMonitor()
        try? database.seedDefaultShortcutsIfNeeded(LauncherCommand.defaultShortcutSeeds)
        reloadAppShortcuts()
        clipboardMonitor.start()
        noiseCancellingController.startIfEnabled()

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hotkeyMonitor?.resetHyperState()
                self?.windowSwitcherController?.cancel()
                self?.middleClickController?.scheduleRestart(delay: 2.5)
            }
        }

        appIndexer.onAppsChanged = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.panel.isVisible else { return }
                self.viewController.reloadResults(resetSelection: false)
            }
        }
        appIndexer.startWatching()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        hyperKeyRemapper?.disable(synchronous: true)
        windowSwitcherController?.cancel()
        middleClickController?.stop()
        mouseEnhancementsController?.stop()
        noiseCancellingController?.stop()
        hotkeyMonitor?.stop()
        clipboardMonitor?.stop()
        appIndexer?.stopWatching()
    }

    // MARK: - Setup

    private func setupPanel() {
        panel = LauncherPanel()
        previewPanel = ClipboardPreviewPanel()
        statusHUDPanel = StatusHUDPanel()

        viewController = LauncherViewController(
            searchEngine: searchEngine,
            clipboardMediaDirectory: clipboardMediaDirectory,
            shortcutForKey: { [weak self] key in
                self?.appShortcutsByKey[key]?.spec
            },
            onActivateResult: { [weak self] result, query in
                self?.activateResult(result, query: query)
            },
            onSaveShortcut: { [weak self] key, spec in
                self?.saveShortcut(spec, forKey: key)
            },
            onRemoveShortcut: { [weak self] key in
                self?.removeShortcut(forKey: key)
            },
            onRevealApp: { [weak self] app in
                self?.hidePanel(restorePreviousApp: false)
                NSWorkspace.shared.activateFileViewerSelecting([app.url])
            },
            onCopyText: { [weak self] text, feedback in
                self?.copyToClipboard(text, feedback: feedback)
            },
            onTogglePinClipboardEntry: { [weak self] entry in
                self?.togglePinClipboardEntry(entry)
            },
            onDeleteClipboardEntry: { [weak self] entry in
                self?.deleteClipboardEntry(entry)
            },
            onPreviewClipboardEntry: { [weak self] entry in
                self?.togglePreviewClipboardEntry(entry)
            },
            onShareClipboardEntry: { [weak self] entry, anchorView in
                self?.shareClipboardEntry(entry, relativeTo: anchorView)
            },
            onPasteEmoji: { [weak self] item in
                self?.pasteEmoji(item)
            },
            onRecordingStateChanged: { [weak self] isRecording in
                self?.hotkeyMonitor.setRecordingSuspended(isRecording)
            },
            onOpenSettings: { [weak self] in
                self?.showSettingsPanel()
            },
            onDismissRequested: { [weak self] in
                self?.hidePanel(restorePreviousApp: true)
            },
            onRequestAccessibility: { [weak self] in
                self?.promptForAccessibility()
            }
        )

        panel.contentViewController = viewController
        panel.onPerformKeyEquivalent = { [weak self] event in
            self?.viewController.handleKeyEquivalent(event) ?? false
        }
        panel.onResignKey = { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.suppressAutoHide else { return }
                if !self.panel.isKeyWindow && !self.previewPanel.isKeyWindow {
                    self.hidePanel(restorePreviousApp: false)
                }
            }
        }
        previewPanel.onResignKeyToExternalApp = { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.suppressAutoHide else { return }
                if self.panel.isKeyWindow {
                    self.previewPanel.dismiss(notify: false)
                    self.viewController.focusSearchInput()
                } else if !self.previewPanel.isKeyWindow {
                    self.hidePanel(restorePreviousApp: false)
                }
            }
        }

        yomitanPanel = YomitanPanel()
        yomitanViewController = YomitanViewController(
            database: yomitanDatabase,
            lookupEngine: yomitanLookupEngine,
            onCopyText: { [weak self] text, feedback in
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                self?.statusHUDPanel.show(message: feedback, style: .success, duration: 1.2)
            },
            onRunOcrLookup: { [weak self] in
                self?.runOCR(fullscreen: false, openYomitan: true)
            },
            onDismissRequested: { [weak self] in
                self?.hideYomitanPanel()
            }
        )
        yomitanPanel.contentViewController = yomitanViewController
        yomitanPanel.onPerformKeyEquivalent = { [weak self] event in
            self?.yomitanViewController.handleKeyEquivalent(event) ?? false
        }

        settingsPanel = SettingsPanel()
        settingsViewController = SettingsViewController(
            stateProvider: { [weak self] in
                guard let self else {
                    return SettingsViewController.StateSnapshot(
                        accessibilityGranted: false,
                        screenRecordingGranted: false,
                        hyperKeyEnabled: false,
                        windowSwitcherEnabled: false,
                        middleClickEnabled: false,
                        instantSpaceSwitcherEnabled: false,
                        mouseActionsEnabled: false,
                        reverseMouseScrollEnabled: false,
                        voiceIsolationStatus: NoiseCancellingController.StatusSnapshot(
                            isEnabled: false,
                            isRunning: false,
                            selectedMicUID: "",
                            availableMics: [],
                            driverInstalled: false,
                            bridgeReady: false,
                            statusMessage: ""
                        ),
                        indexedAppCount: 0,
                        yomitanDictionaryCount: 0
                    )
                }
                return SettingsViewController.StateSnapshot(
                    accessibilityGranted: GlobalHotkeyMonitor.isAccessibilityTrusted(promptIfNeeded: false),
                    screenRecordingGranted: CGPreflightScreenCaptureAccess(),
                    hyperKeyEnabled: self.isHyperKeyEnabled,
                    windowSwitcherEnabled: self.isWindowSwitcherEnabled,
                    middleClickEnabled: self.isMiddleClickEnabled,
                    instantSpaceSwitcherEnabled: self.isInstantSpaceSwitcherEnabled,
                    mouseActionsEnabled: self.isMouseActionsEnabled,
                    reverseMouseScrollEnabled: self.isReverseMouseScrollEnabled,
                    defaultTimezoneIdentifier: self.timezoneService.defaultTimeZoneIdentifier,
                    voiceIsolationStatus: self.noiseCancellingController.statusSnapshot(),
                    indexedAppCount: self.appIndexer.currentApps().count,
                    yomitanDictionaryCount: (try? self.yomitanDatabase.getDictionaries())?.count ?? 0
                )
            },
            shortcutForKey: { [weak self] key in
                self?.appShortcutsByKey[key]?.spec
            },
            onRequestAccessibility: { [weak self] in
                self?.promptForAccessibility(alwaysOpenSettings: true)
            },
            onRequestScreenRecording: { [weak self] in
                self?.promptForScreenRecording()
            },
            onSetHyperKeyEnabled: { [weak self] enabled in
                self?.setHyperKeyEnabled(enabled)
            },
            onSetWindowSwitcherEnabled: { [weak self] enabled in
                self?.setWindowSwitcherEnabled(enabled)
            },
            onSetMiddleClickEnabled: { [weak self] enabled in
                self?.setMiddleClickEnabled(enabled)
            },
            onSetInstantSpaceSwitcherEnabled: { [weak self] enabled in
                self?.setInstantSpaceSwitcherEnabled(enabled)
            },
            onSetMouseActionsEnabled: { [weak self] enabled in
                self?.setMouseActionsEnabled(enabled)
            },
            onSetReverseMouseScrollEnabled: { [weak self] enabled in
                self?.setReverseMouseScrollEnabled(enabled)
            },
            onSelectDefaultTimezone: { [weak self] identifier in
                self?.timezoneService.setDefaultTimeZone(identifier: identifier)
                self?.settingsViewController?.refreshState()
            },
            onSetVoiceIsolationEnabled: { [weak self] enabled in
                self?.noiseCancellingController.setEnabled(enabled)
            },
            onSelectVoiceIsolationMic: { [weak self] uid in
                self?.noiseCancellingController.selectMicrophone(uid: uid)
            },
            onInstallVoiceIsolationDriver: { [weak self] in
                self?.noiseCancellingController.installDriverAndRefresh()
            },
            onRefreshApps: { [weak self] in
                guard let self else { return 0 }
                let apps = self.appIndexer.refresh()
                if self.panel.isVisible {
                    self.viewController.reloadResults(resetSelection: false)
                }
                return apps.count
            },
            onOpenYomitanDictionaries: { [weak self] in
                self?.hideSettingsPanel()
                self?.showYomitanPanel(tab: .dictionaries)
            },
            onSaveShortcut: { [weak self] key, spec in
                self?.saveShortcut(spec, forKey: key)
            },
            onRemoveShortcut: { [weak self] key in
                self?.removeShortcut(forKey: key)
            },
            onRecordingStateChanged: { [weak self] isRecording in
                self?.hotkeyMonitor.setRecordingSuspended(isRecording)
            },
            onDismissRequested: { [weak self] in
                self?.hideSettingsPanel()
            }
        )
        settingsPanel.contentViewController = settingsViewController
        settingsPanel.onPerformKeyEquivalent = { [weak self] event in
            self?.settingsViewController.handleKeyEquivalent(event) ?? false
        }
        settingsPanel.onDidBecomeKey = { [weak self] in
            self?.settingsViewController.refreshState()
        }
    }

    private func setupMenuBar() {
        menuBarController = MenuBarController(
            onOpenLauncher: { [weak self] in
                self?.showPanel(mode: .launcher)
            },
            onOpenSettings: { [weak self] in
                self?.showSettingsPanel()
            }
        )
    }

    private func setupHotkeyMonitor() {
        hotkeyMonitor = GlobalHotkeyMonitor(
            onTrigger: { [weak self] in
                self?.togglePanel(mode: .launcher)
            },
            onAppShortcut: { [weak self] key in
                self?.triggerShortcutTarget(forKey: key)
            },
            onWindowSwitcherTab: { [weak self] backward in
                guard let self else { return }
                if self.panel.isVisible {
                    self.hidePanel(restorePreviousApp: false)
                }
                self.windowSwitcherController.handleTabPressed(backward: backward)
            },
            onWindowSwitcherArrow: { [weak self] backward in
                self?.windowSwitcherController.handleArrowPressed(backward: backward)
            },
            onWindowSwitcherCommit: { [weak self] in
                self?.windowSwitcherController.commitSelection()
            },
            onWindowSwitcherCancel: { [weak self] in
                self?.windowSwitcherController.cancel()
            },
            onInstantSpaceAction: { [weak self] action in
                self?.instantSpaceSwitcherController.perform(action)
            },
            onPermissionChanged: { [weak self] granted in
                guard let self else { return }
                self.viewController.setAccessibilityGranted(granted)
                self.settingsViewController?.refreshState()
                self.syncHyperKeyState(accessibilityGranted: granted)
                self.syncMiddleClickState(accessibilityGranted: granted)
                self.syncMouseEnhancementsState(accessibilityGranted: granted)
            }
        )
        hotkeyMonitor.setHyperKeyEnabled(isHyperKeyEnabled)
        hotkeyMonitor.setWindowSwitcherEnabled(isWindowSwitcherEnabled)
        hotkeyMonitor.setInstantSpaceSwitcherEnabled(isInstantSpaceSwitcherEnabled)
        hotkeyMonitor.start(promptIfNeeded: true)
    }

    private func setWindowSwitcherEnabled(_ enabled: Bool) {
        isWindowSwitcherEnabled = enabled
        hotkeyMonitor.setWindowSwitcherEnabled(enabled)
        if !enabled {
            windowSwitcherController.cancel()
        }
    }

    private func setHyperKeyEnabled(_ enabled: Bool) {
        isHyperKeyEnabled = enabled
        let trusted = GlobalHotkeyMonitor.isAccessibilityTrusted(promptIfNeeded: false)
        syncHyperKeyState(accessibilityGranted: trusted)
    }

    private func syncHyperKeyState(accessibilityGranted: Bool) {
        let shouldRun = isHyperKeyEnabled && accessibilityGranted
        hotkeyMonitor.setHyperKeyEnabled(shouldRun)
        if shouldRun {
            hyperKeyRemapper.enable()
        } else {
            hyperKeyRemapper.disable(synchronous: false)
        }
    }

    private func setMiddleClickEnabled(_ enabled: Bool) {
        isMiddleClickEnabled = enabled
        let trusted = GlobalHotkeyMonitor.isAccessibilityTrusted(promptIfNeeded: false)
        syncMiddleClickState(accessibilityGranted: trusted)
    }

    private func syncMiddleClickState(accessibilityGranted: Bool) {
        if isMiddleClickEnabled && accessibilityGranted {
            middleClickController.start()
        } else {
            middleClickController.stop()
        }
    }

    private func setInstantSpaceSwitcherEnabled(_ enabled: Bool) {
        isInstantSpaceSwitcherEnabled = enabled
        hotkeyMonitor.setInstantSpaceSwitcherEnabled(enabled)
    }

    private func setMouseActionsEnabled(_ enabled: Bool) {
        isMouseActionsEnabled = enabled
        let trusted = GlobalHotkeyMonitor.isAccessibilityTrusted(promptIfNeeded: false)
        syncMouseEnhancementsState(accessibilityGranted: trusted)
    }

    private func setReverseMouseScrollEnabled(_ enabled: Bool) {
        isReverseMouseScrollEnabled = enabled
        let trusted = GlobalHotkeyMonitor.isAccessibilityTrusted(promptIfNeeded: false)
        syncMouseEnhancementsState(accessibilityGranted: trusted)
    }

    private func syncMouseEnhancementsState(accessibilityGranted: Bool) {
        guard accessibilityGranted else {
            mouseEnhancementsController.configure(reverseMouseScroll: false, mouseActions: false)
            return
        }
        mouseEnhancementsController.configure(
            reverseMouseScroll: isReverseMouseScrollEnabled,
            mouseActions: isMouseActionsEnabled
        )
    }

    // MARK: - Panel Presentation

    public func togglePanel(mode: LauncherMode = .launcher) {
        if panel.isVisible && panel.isKeyWindow && viewController.mode == mode {
            hidePanel(restorePreviousApp: true)
        } else {
            showPanel(mode: mode)
        }
    }

    public func showPanel(mode: LauncherMode = .launcher) {
        previewPanel.dismiss(notify: false)

        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousFrontmostApp = front
        }

        // Refresh currency rates lazily if stale (>12h) without blocking UI.
        if mode == .launcher {
            currencyService.refreshIfNeeded()
        }

        positionPanelOnActiveScreen()
        viewController.setAccessibilityGranted(GlobalHotkeyMonitor.isAccessibilityTrusted(promptIfNeeded: false))
        viewController.prepareForPresentation(mode: mode, preserveQuery: false)

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        viewController.focusSearchInput()
    }

    public func hidePanel(restorePreviousApp: Bool) {
        previewPanel.dismiss(notify: false)
        guard panel.isVisible else { return }
        viewController.dismissTransientOverlays()
        panel.orderOut(nil)
        if restorePreviousApp, let previous = previousFrontmostApp, !previous.isTerminated {
            previous.activate()
        }
        previousFrontmostApp = nil
    }

    private func togglePreviewClipboardEntry(_ entry: ClipboardEntry) {
        if previewPanel.isVisible {
            previewPanel.dismiss(notify: true)
            return
        }

        suppressAutoHide = true
        let activeScreen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        previewPanel.present(
            entry: entry,
            mediaDirectory: clipboardMediaDirectory,
            onScreen: activeScreen,
            onPaste: { [weak self] targetEntry in
                self?.pasteClipboardEntry(targetEntry)
            },
            onDismissed: { [weak self] in
                guard let self, self.panel.isVisible else { return }
                NSApp.activate(ignoringOtherApps: true)
                self.panel.makeKeyAndOrderFront(nil)
                self.viewController.focusSearchInput()
            }
        )
        DispatchQueue.main.async { [weak self] in
            self?.suppressAutoHide = false
        }
    }

    private func positionPanelOnActiveScreen() {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let screen else { return }
        panel.setContentSize(LauncherPanel.defaultSize)
        let visibleFrame = screen.visibleFrame
        let panelSize = LauncherPanel.defaultSize
        let x = visibleFrame.midX - (panelSize.width / 2.0)
        // Position slightly above vertical center.
        let y = visibleFrame.midY - (panelSize.height / 2.0) + (visibleFrame.height * 0.12)
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    // MARK: - Result Execution & Permissions

    private func activateResult(_ result: SearchResult, query: String) {
        switch result {
        case .command(let cmd, _, _, _):
            executeCommand(cmd, query: query)

        case .systemSetting(let pane, _, _, _):
            openSystemSettingsPane(pane, query: query)

        case .application(let app, _, _, _):
            launchApp(app, query: query)

        case .evaluation(let eval):
            copyToClipboard(eval.copyValue, feedback: "Copied \(eval.copyValue)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.hidePanel(restorePreviousApp: true)
            }

        case .clipboard(let entry, _):
            pasteClipboardEntry(entry)

        case .emoji(let item):
            copyEmojiToClipboard(item)
        }
    }

    private func copyEmojiToClipboard(_ item: EmojiItem) {
        try? database.recordEmojiUse(emoji: item.character)
        copyToClipboard(item.character, feedback: "Copied \(item.character)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.hidePanel(restorePreviousApp: true)
        }
    }

    private func pasteEmoji(_ item: EmojiItem) {
        try? database.recordEmojiUse(emoji: item.character)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.character, forType: .string)
        hidePanel(restorePreviousApp: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            ClipboardPasteService.postCommandV()
        }
    }

    private func pasteClipboardEntry(_ entry: ClipboardEntry) {
        guard ClipboardPasteService.copyToPasteboard(
            entry,
            mediaDirectory: clipboardMediaDirectory,
            monitor: clipboardMonitor
        ) else {
            viewController.showTransientFeedback("File or media missing on disk")
            return
        }

        hidePanel(restorePreviousApp: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            ClipboardPasteService.postCommandV()
        }
    }

    private func togglePinClipboardEntry(_ entry: ClipboardEntry) {
        let newState = !entry.isPinned
        do {
            try database.setClipboardEntryPinned(id: entry.id, isPinned: newState)
            viewController.showTransientFeedback(newState ? "Pinned to top" : "Unpinned")
        } catch {
            viewController.showTransientFeedback("Failed to update pin")
        }
    }

    private func deleteClipboardEntry(_ entry: ClipboardEntry) {
        do {
            let mediaName = try database.deleteClipboardEntry(id: entry.id)
            clipboardMonitor.removeManagedMediaFile(named: mediaName)
            viewController.showTransientFeedback("Deleted entry")
        } catch {
            viewController.showTransientFeedback("Failed to delete entry")
        }
    }

    private func shareClipboardEntry(_ entry: ClipboardEntry, relativeTo anchorView: NSView) {
        let items = ClipboardPasteService.shareItems(for: entry, mediaDirectory: clipboardMediaDirectory)
        guard !items.isEmpty else {
            viewController.showTransientFeedback("Nothing available to share")
            return
        }

        suppressAutoHide = true
        let picker = NSSharingServicePicker(items: items)
        picker.delegate = self
        picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
    }

    public nonisolated func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker,
        didChoose service: NSSharingService?
    ) {
        let choseService = (service != nil)
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.suppressAutoHide = false
            if choseService {
                self.hidePanel(restorePreviousApp: false)
            } else {
                self.viewController.focusSearchInput()
            }
        }
    }

    private func launchApp(_ app: AppEntry, query: String) {
        try? database.recordAppLaunch(
            appKey: app.appKey,
            bundleID: app.bundleID,
            appPath: app.path,
            query: query
        )
        hidePanel(restorePreviousApp: false)
        appIndexer.launch(app)
    }

    private func triggerShortcutTarget(forKey key: String) {
        if let command = LauncherCommand.byKey(key) {
            executeCommand(command, query: "", viaGlobalShortcut: true)
            return
        }
        if let pane = SystemSettingsPane.byKey(key) {
            openSystemSettingsPane(pane, query: "", viaGlobalShortcut: true)
            return
        }
        guard let app = appIndexer.currentApps().first(where: { $0.appKey == key }) else { return }
        launchApp(app, query: "")
    }

    private func openSystemSettingsPane(
        _ pane: SystemSettingsPane,
        query: String,
        viaGlobalShortcut: Bool = false
    ) {
        if !viaGlobalShortcut {
            try? database.recordAppLaunch(
                appKey: pane.paneKey,
                bundleID: nil,
                appPath: pane.urlString,
                query: query
            )
        }

        if pane.paneKey == SystemSettingsPane.sysUtilitiesSettings.paneKey {
            showSettingsPanel()
            return
        }

        hidePanel(restorePreviousApp: false)
        if let url = pane.url {
            NSWorkspace.shared.open(url)
        }
    }

    private func executeCommand(
        _ command: LauncherCommand,
        query: String,
        viaGlobalShortcut: Bool = false
    ) {
        if !viaGlobalShortcut {
            try? database.recordAppLaunch(
                appKey: command.commandKey,
                bundleID: nil,
                appPath: command.commandKey,
                query: query
            )
        }

        switch command.kind {
        case .clipboardHistory:
            if viaGlobalShortcut {
                togglePanel(mode: .clipboard)
            } else {
                showPanel(mode: .clipboard)
            }
        case .emojiPicker:
            if viaGlobalShortcut {
                togglePanel(mode: .emoji)
            } else {
                showPanel(mode: .emoji)
            }
        case .ocrRegion:
            runOCR(fullscreen: false)
        case .ocrFullscreen:
            runOCR(fullscreen: true)
        case .yomitanLookup:
            if viaGlobalShortcut && yomitanPanel.isVisible && yomitanPanel.isKeyWindow {
                hideYomitanPanel()
            } else {
                showYomitanPanel(tab: .lookup)
            }
        case .yomitanOcrLookup:
            runOCR(fullscreen: false, openYomitan: true)
        case .yomitanDictionaries:
            showYomitanPanel(tab: .dictionaries)
        }
    }

    public func showYomitanPanel(tab: YomitanPanelTab, initialQuery: String? = nil) {
        if panel.isVisible {
            hidePanel(restorePreviousApp: false)
        }

        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        if let screen {
            let visibleFrame = screen.visibleFrame
            let size = YomitanPanel.defaultSize
            yomitanPanel.setContentSize(size)
            let x = visibleFrame.midX - (size.width / 2.0)
            let y = visibleFrame.midY - (size.height / 2.0)
            yomitanPanel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
        }

        yomitanViewController.present(tab: tab, initialQuery: initialQuery)
        NSApp.activate(ignoringOtherApps: true)
        yomitanPanel.makeKeyAndOrderFront(nil)
        if tab == .lookup {
            yomitanViewController.focusSearchField()
        }
    }

    public func hideYomitanPanel() {
        yomitanPanel.orderOut(nil)
    }

    public func showSettingsPanel() {
        if panel.isVisible {
            hidePanel(restorePreviousApp: false)
        }

        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        if let screen {
            let visibleFrame = screen.visibleFrame
            let size = SettingsPanel.defaultSize
            settingsPanel.setContentSize(size)
            let x = visibleFrame.midX - (size.width / 2.0)
            let y = visibleFrame.midY - (size.height / 2.0)
            settingsPanel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
        }

        settingsViewController.refreshState()
        NSApp.activate(ignoringOtherApps: true)
        settingsPanel.makeKeyAndOrderFront(nil)
    }

    public func hideSettingsPanel() {
        settingsPanel.orderOut(nil)
    }

    private func runOCR(fullscreen: Bool, openYomitan: Bool = false) {
        guard !isRunningOCR else { return }
        isRunningOCR = true

        let wasLauncherVisible = panel.isVisible
        let wasYomitanVisible = yomitanPanel.isVisible
        if wasLauncherVisible {
            hidePanel(restorePreviousApp: true)
        }
        if wasYomitanVisible {
            yomitanPanel.orderOut(nil)
        }

        let activeScreenRect = OcrService.activeScreenCGRect()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRunningOCR = false }

            // Allow floating panels to finish ordering out before capturing the screen.
            if wasLauncherVisible || wasYomitanVisible {
                try? await Task.sleep(for: .milliseconds(150))
            }

            let outcome: OcrOutcome = if fullscreen {
                await OcrService.captureFullscreenAndRecognize(screenFrameCG: activeScreenRect)
            } else {
                await OcrService.captureRegionAndRecognize()
            }

            switch outcome {
            case .success(let text):
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                if openYomitan {
                    self.showYomitanPanel(tab: .lookup, initialQuery: text)
                } else {
                    self.statusHUDPanel.show(
                        message: "OCR succeeded · copied \(text.count) chars",
                        style: .success
                    )
                }
            case .noTextDetected:
                self.statusHUDPanel.show(message: "OCR failed: no text found", style: .failure)
            case .cancelled:
                self.statusHUDPanel.show(message: "OCR cancelled — nothing captured", style: .failure)
            case .permissionDenied:
                self.statusHUDPanel.show(
                    message: "Enable Screen Recording permission in Settings",
                    style: .failure,
                    duration: 2.5
                )
            case .failure(let message):
                self.statusHUDPanel.show(message: "OCR failed: \(message)", style: .failure)
            }
        }
    }

    private func copyToClipboard(_ value: String, feedback: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        viewController.showTransientFeedback(feedback)
    }

    private func reloadAppShortcuts() {
        let records = (try? database.fetchAllAppShortcuts()) ?? [:]
        appShortcutsByKey = records
        hotkeyMonitor?.setAppShortcuts(records)
        yomitanViewController?.updateOcrButtonTitle(
            shortcut: records[LauncherCommand.yomitanOcrLookup.commandKey]?.spec
        )
        settingsViewController?.refreshState()
    }

    private func saveShortcut(_ spec: HotkeySpec, forKey key: String) {
        do {
            let displacedKey = try database.saveAppShortcut(appKey: key, spec: spec)
            reloadAppShortcuts()
            if let displacedKey {
                let displacedName = LauncherCommand.byKey(displacedKey)?.title
                    ?? SystemSettingsPane.byKey(displacedKey)?.title
                    ?? appIndexer.currentApps().first(where: { $0.appKey == displacedKey })?.name
                if let displacedName {
                    viewController.showTransientFeedback("Set \(spec.displayString) (moved from \(displacedName))")
                    return
                }
            }
            viewController.showTransientFeedback("Shortcut \(spec.displayString) saved")
        } catch {
            viewController.showTransientFeedback("Failed to save shortcut")
        }
    }

    private func removeShortcut(forKey key: String) {
        do {
            try database.removeAppShortcut(forAppKey: key)
            reloadAppShortcuts()
            viewController.showTransientFeedback("Shortcut removed")
        } catch {
            viewController.showTransientFeedback("Failed to remove shortcut")
        }
    }

    private func promptForAccessibility(alwaysOpenSettings: Bool = false) {
        let trusted = GlobalHotkeyMonitor.isAccessibilityTrusted(promptIfNeeded: true)
        viewController.setAccessibilityGranted(trusted)
        settingsViewController?.refreshState()

        if (!trusted || alwaysOpenSettings),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func promptForScreenRecording() {
        let granted = CGPreflightScreenCaptureAccess()
        if !granted {
            _ = CGRequestScreenCaptureAccess()
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        settingsViewController?.refreshState()
    }

    /// Preserves existing SQLite databases, media, and user preferences when upgrading
    /// from the legacy `RaycastLike` (`com.suhas.RaycastLike`) bundle identifier.
    private func migrateLegacyStorageIfNeeded() {
        let fm = FileManager.default
        if let appSupport = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) {
            let legacyDir = appSupport.appendingPathComponent("RaycastLike", isDirectory: true)
            let currentDir = appSupport.appendingPathComponent("SysUtilities", isDirectory: true)
            if fm.fileExists(atPath: legacyDir.path) && !fm.fileExists(atPath: currentDir.path) {
                try? fm.moveItem(at: legacyDir, to: currentDir)
            }
        }

        let migrationKey = "migratedFromRaycastLikePrefs"
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: migrationKey),
           let legacyDefaults = UserDefaults(suiteName: "com.suhas.RaycastLike") {
            let keysToCopy = [
                "hyperKeyEnabled",
                "windowSwitcherEnabled",
                "middleClickEnabled",
                "instantSpaceSwitcherEnabled",
                "mouseActionsEnabled",
                "reverseMouseScrollEnabled",
                "sottoEnabled",
                "sottoMicUID",
            ]
            for key in keysToCopy where defaults.object(forKey: key) == nil {
                if let val = legacyDefaults.object(forKey: key) {
                    defaults.set(val, forKey: key)
                }
            }
            defaults.set(true, forKey: migrationKey)
        }
    }
}
