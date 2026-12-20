import AppKit

/// Minimal menu-bar status item providing quick access, index refresh, Accessibility status, and Quit.
@MainActor
public final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let clipboardMenuItem = NSMenuItem(title: "Clipboard History", action: nil, keyEquivalent: "")
    private let ocrRegionMenuItem = NSMenuItem(title: "OCR Screen Region", action: nil, keyEquivalent: "")
    private let ocrFullscreenMenuItem = NSMenuItem(title: "OCR Whole Screen", action: nil, keyEquivalent: "")
    private let yomitanLookupMenuItem = NSMenuItem(title: "Yomitan Dictionary Lookup", action: nil, keyEquivalent: "")
    private let yomitanOcrMenuItem = NSMenuItem(title: "OCR + Yomitan Lookup", action: nil, keyEquivalent: "")
    private let yomitanDictionariesMenuItem = NSMenuItem(title: "Manage Yomitan Dictionaries", action: nil, keyEquivalent: "")
    private let hyperKeyMenuItem = NSMenuItem(title: "Hyper Key (Caps Lock → ⌃⌥⌘)", action: nil, keyEquivalent: "")
    private let windowSwitcherMenuItem = NSMenuItem(title: "Window Switcher (⌘Tab)", action: nil, keyEquivalent: "")
    private let accessibilityMenuItem = NSMenuItem(title: "Accessibility: Checking...", action: nil, keyEquivalent: "")

    private let onOpenLauncher: () -> Void
    private let onOpenClipboardHistory: () -> Void
    private let onRunOcrRegion: () -> Void
    private let onRunOcrFullscreen: () -> Void
    private let onOpenYomitanLookup: () -> Void
    private let onRunOcrYomitan: () -> Void
    private let onOpenYomitanDictionaries: () -> Void
    private let onRefreshApps: () -> Void
    private let onToggleHyperKey: () -> Void
    private let onToggleWindowSwitcher: () -> Void
    private let onRequestAccessibility: () -> Void

    public init(
        onOpenLauncher: @escaping () -> Void,
        onOpenClipboardHistory: @escaping () -> Void,
        onRunOcrRegion: @escaping () -> Void,
        onRunOcrFullscreen: @escaping () -> Void,
        onOpenYomitanLookup: @escaping () -> Void,
        onRunOcrYomitan: @escaping () -> Void,
        onOpenYomitanDictionaries: @escaping () -> Void,
        onRefreshApps: @escaping () -> Void,
        onToggleHyperKey: @escaping () -> Void,
        onToggleWindowSwitcher: @escaping () -> Void,
        onRequestAccessibility: @escaping () -> Void
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.onOpenLauncher = onOpenLauncher
        self.onOpenClipboardHistory = onOpenClipboardHistory
        self.onRunOcrRegion = onRunOcrRegion
        self.onRunOcrFullscreen = onRunOcrFullscreen
        self.onOpenYomitanLookup = onOpenYomitanLookup
        self.onRunOcrYomitan = onRunOcrYomitan
        self.onOpenYomitanDictionaries = onOpenYomitanDictionaries
        self.onRefreshApps = onRefreshApps
        self.onToggleHyperKey = onToggleHyperKey
        self.onToggleWindowSwitcher = onToggleWindowSwitcher
        self.onRequestAccessibility = onRequestAccessibility
        super.init()
        setupMenu()
    }

    public func setWindowSwitcherEnabled(_ enabled: Bool) {
        windowSwitcherMenuItem.state = enabled ? .on : .off
    }

    public func updateCommandShortcuts(
        clipboard: HotkeySpec?,
        ocrRegion: HotkeySpec?,
        ocrFullscreen: HotkeySpec?,
        yomitanLookup: HotkeySpec?,
        yomitanOcr: HotkeySpec?,
        yomitanDictionaries: HotkeySpec?
    ) {
        clipboardMenuItem.title = clipboard.map { "Clipboard History (\($0.displayString))" } ?? "Clipboard History"
        ocrRegionMenuItem.title = ocrRegion.map { "OCR Screen Region (\($0.displayString))" } ?? "OCR Screen Region"
        ocrFullscreenMenuItem.title = ocrFullscreen.map { "OCR Whole Screen (\($0.displayString))" } ?? "OCR Whole Screen"
        yomitanLookupMenuItem.title = yomitanLookup.map { "Yomitan Dictionary Lookup (\($0.displayString))" } ?? "Yomitan Dictionary Lookup"
        yomitanOcrMenuItem.title = yomitanOcr.map { "OCR + Yomitan Lookup (\($0.displayString))" } ?? "OCR + Yomitan Lookup"
        yomitanDictionariesMenuItem.title = yomitanDictionaries.map { "Manage Yomitan Dictionaries (\($0.displayString))" } ?? "Manage Yomitan Dictionaries"
    }

    public func setHyperKeyEnabled(_ enabled: Bool) {
        hyperKeyMenuItem.state = enabled ? .on : .off
    }

    public func setAccessibilityGranted(_ granted: Bool) {
        accessibilityMenuItem.title = granted
            ? "Accessibility: Granted (⌘Space active)"
            : "Accessibility: Click to Grant ⌘Space"
        accessibilityMenuItem.isEnabled = !granted
    }

    private func setupMenu() {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "command.square", accessibilityDescription: "RaycastLike")
            button.image?.isTemplate = true
        }

        let menu = NSMenu()

        let openItem = NSMenuItem(title: "Open Launcher (⌘Space)", action: #selector(handleOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        clipboardMenuItem.target = self
        clipboardMenuItem.action = #selector(handleOpenClipboard)
        menu.addItem(clipboardMenuItem)

        ocrRegionMenuItem.target = self
        ocrRegionMenuItem.action = #selector(handleOcrRegion)
        menu.addItem(ocrRegionMenuItem)

        ocrFullscreenMenuItem.target = self
        ocrFullscreenMenuItem.action = #selector(handleOcrFullscreen)
        menu.addItem(ocrFullscreenMenuItem)

        menu.addItem(.separator())

        yomitanLookupMenuItem.target = self
        yomitanLookupMenuItem.action = #selector(handleOpenYomitanLookup)
        menu.addItem(yomitanLookupMenuItem)

        yomitanOcrMenuItem.target = self
        yomitanOcrMenuItem.action = #selector(handleRunOcrYomitan)
        menu.addItem(yomitanOcrMenuItem)

        yomitanDictionariesMenuItem.target = self
        yomitanDictionariesMenuItem.action = #selector(handleOpenYomitanDictionaries)
        menu.addItem(yomitanDictionariesMenuItem)

        menu.addItem(.separator())

        let refreshItem = NSMenuItem(title: "Refresh Applications", action: #selector(handleRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        hyperKeyMenuItem.target = self
        hyperKeyMenuItem.action = #selector(handleToggleHyperKey)
        hyperKeyMenuItem.state = .on
        menu.addItem(hyperKeyMenuItem)

        windowSwitcherMenuItem.target = self
        windowSwitcherMenuItem.action = #selector(handleToggleWindowSwitcher)
        windowSwitcherMenuItem.state = .on
        menu.addItem(windowSwitcherMenuItem)

        accessibilityMenuItem.target = self
        accessibilityMenuItem.action = #selector(handleAccessibility)
        menu.addItem(accessibilityMenuItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit RaycastLike", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func handleOpen() {
        onOpenLauncher()
    }

    @objc private func handleOpenClipboard() {
        onOpenClipboardHistory()
    }

    @objc private func handleOcrRegion() {
        onRunOcrRegion()
    }

    @objc private func handleOcrFullscreen() {
        onRunOcrFullscreen()
    }

    @objc private func handleOpenYomitanLookup() {
        onOpenYomitanLookup()
    }

    @objc private func handleRunOcrYomitan() {
        onRunOcrYomitan()
    }

    @objc private func handleOpenYomitanDictionaries() {
        onOpenYomitanDictionaries()
    }

    @objc private func handleRefresh() {
        onRefreshApps()
    }

    @objc private func handleToggleHyperKey() {
        onToggleHyperKey()
    }

    @objc private func handleToggleWindowSwitcher() {
        onToggleWindowSwitcher()
    }

    @objc private func handleAccessibility() {
        onRequestAccessibility()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
