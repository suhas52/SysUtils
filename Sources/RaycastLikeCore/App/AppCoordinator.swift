import AppKit

/// Top-level application coordinator wiring database persistence, app indexing,
/// expression/currency evaluation, global `Cmd + Space` hotkey interception, and UI presentation.
@MainActor
public final class AppCoordinator: NSObject, NSApplicationDelegate, NSSharingServicePickerDelegate {
    private var database: DatabaseManager!
    private var appIndexer: AppIndexer!
    private var currencyService: CurrencyService!
    private var evaluator: ExpressionEvaluator!
    private var searchEngine: SearchEngine!
    private var clipboardMonitor: ClipboardMonitor!
    private var clipboardMediaDirectory: URL!

    private var panel: LauncherPanel!
    private var previewPanel: ClipboardPreviewPanel!
    private var viewController: LauncherViewController!
    private var hotkeyMonitor: GlobalHotkeyMonitor!
    private var hyperKeyRemapper: HyperKeyRemapper!
    private var menuBarController: MenuBarController!

    private var previousFrontmostApp: NSRunningApplication?
    private var appShortcutsByKey: [String: AppShortcutRecord] = [:]
    private var wakeObserver: NSObjectProtocol?
    private var suppressAutoHide = false

    private static let hyperKeyPreferenceKey = "hyperKeyEnabled"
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

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        do {
            database = try DatabaseManager()
        } catch {
            NSLog("RaycastLike failed to open SQLite database, falling back to in-memory DB: \(error)")
            database = try! DatabaseManager(inMemory: true)
        }

        appIndexer = AppIndexer()
        _ = appIndexer.refresh()

        currencyService = CurrencyService(database: database)
        currencyService.refreshIfNeeded()

        evaluator = ExpressionEvaluator(currencyService: currencyService)
        searchEngine = SearchEngine(
            appIndexer: appIndexer,
            database: database,
            evaluator: evaluator
        )

        clipboardMediaDirectory = (try? ClipboardEntry.defaultMediaDirectory())
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("RaycastLikeClipboardMedia", isDirectory: true)
        clipboardMonitor = ClipboardMonitor(
            database: database,
            mediaDirectory: clipboardMediaDirectory
        )
        clipboardMonitor.onEntriesChanged = { [weak self] in
            guard let self, self.panel.isVisible, self.viewController.mode == .clipboard else { return }
            self.viewController.reloadResults(resetSelection: false)
        }

        hyperKeyRemapper = HyperKeyRemapper()

        setupPanel()
        setupMenuBar()
        setupHotkeyMonitor()
        reloadAppShortcuts()
        clipboardMonitor.start()

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.hotkeyMonitor?.resetHyperState()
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
        hotkeyMonitor?.stop()
        clipboardMonitor?.stop()
        appIndexer?.stopWatching()
    }

    // MARK: - Setup

    private func setupPanel() {
        panel = LauncherPanel()
        previewPanel = ClipboardPreviewPanel()

        viewController = LauncherViewController(
            searchEngine: searchEngine,
            clipboardMediaDirectory: clipboardMediaDirectory,
            shortcutForApp: { [weak self] app in
                self?.appShortcutsByKey[app.appKey]?.spec
            },
            onActivateResult: { [weak self] result, query in
                self?.activateResult(result, query: query)
            },
            onSaveAppShortcut: { [weak self] app, spec in
                self?.saveShortcut(spec, for: app)
            },
            onRemoveAppShortcut: { [weak self] app in
                self?.removeShortcut(for: app)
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
            onRecordingStateChanged: { [weak self] isRecording in
                self?.hotkeyMonitor.setRecordingSuspended(isRecording)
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
    }

    private func setupMenuBar() {
        menuBarController = MenuBarController(
            onOpenLauncher: { [weak self] in
                self?.showPanel(mode: .launcher)
            },
            onOpenClipboardHistory: { [weak self] in
                self?.showPanel(mode: .clipboard)
            },
            onRefreshApps: { [weak self] in
                _ = self?.appIndexer.refresh()
                self?.viewController.reloadResults(resetSelection: false)
            },
            onToggleHyperKey: { [weak self] in
                self?.toggleHyperKey()
            },
            onRequestAccessibility: { [weak self] in
                self?.promptForAccessibility()
            }
        )
        menuBarController.setHyperKeyEnabled(isHyperKeyEnabled)
    }

    private func setupHotkeyMonitor() {
        hotkeyMonitor = GlobalHotkeyMonitor(
            onTrigger: { [weak self] in
                self?.togglePanel(mode: .launcher)
            },
            onClipboardTrigger: { [weak self] in
                self?.togglePanel(mode: .clipboard)
            },
            onAppShortcut: { [weak self] appKey in
                self?.launchAppByKey(appKey)
            },
            onPermissionChanged: { [weak self] granted in
                guard let self else { return }
                self.viewController.setAccessibilityGranted(granted)
                self.menuBarController.setAccessibilityGranted(granted)
                self.syncHyperKeyState(accessibilityGranted: granted)
            }
        )
        hotkeyMonitor.setHyperKeyEnabled(isHyperKeyEnabled)
        hotkeyMonitor.start(promptIfNeeded: true)
    }

    private func toggleHyperKey() {
        isHyperKeyEnabled.toggle()
        menuBarController.setHyperKeyEnabled(isHyperKeyEnabled)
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
        // Position slightly above vertical center (Spotlight/Raycast style).
        let y = visibleFrame.midY - (panelSize.height / 2.0) + (visibleFrame.height * 0.12)
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    // MARK: - Result Execution & Permissions

    private func activateResult(_ result: SearchResult, query: String) {
        switch result {
        case .application(let app, _, _, _):
            launchApp(app, query: query)

        case .evaluation(let eval):
            copyToClipboard(eval.copyValue, feedback: "Copied \(eval.copyValue)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.hidePanel(restorePreviousApp: true)
            }

        case .clipboard(let entry, _):
            pasteClipboardEntry(entry)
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

    private func launchAppByKey(_ appKey: String) {
        guard let app = appIndexer.currentApps().first(where: { $0.appKey == appKey }) else { return }
        launchApp(app, query: "")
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
    }

    private func saveShortcut(_ spec: HotkeySpec, for app: AppEntry) {
        do {
            let displacedKey = try database.saveAppShortcut(appKey: app.appKey, spec: spec)
            reloadAppShortcuts()
            if let displacedKey,
               let displacedApp = appIndexer.currentApps().first(where: { $0.appKey == displacedKey }) {
                viewController.showTransientFeedback("Set \(spec.displayString) (moved from \(displacedApp.name))")
            } else {
                viewController.showTransientFeedback("Shortcut \(spec.displayString) saved")
            }
        } catch {
            viewController.showTransientFeedback("Failed to save shortcut")
        }
    }

    private func removeShortcut(for app: AppEntry) {
        do {
            try database.removeAppShortcut(forAppKey: app.appKey)
            reloadAppShortcuts()
            viewController.showTransientFeedback("Shortcut removed")
        } catch {
            viewController.showTransientFeedback("Failed to remove shortcut")
        }
    }

    private func promptForAccessibility() {
        let trusted = GlobalHotkeyMonitor.isAccessibilityTrusted(promptIfNeeded: true)
        viewController.setAccessibilityGranted(trusted)
        menuBarController.setAccessibilityGranted(trusted)

        if !trusted,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
