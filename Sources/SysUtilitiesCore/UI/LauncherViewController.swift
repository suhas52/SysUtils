import AppKit
import Carbon

/// Active presentation mode for the unified launcher panel.
public enum LauncherMode: Sendable, Equatable {
    case launcher
    case clipboard
    case emoji
}

/// Main launcher view controller hosting the search input, optional permission banner,
/// keyboard-navigable results list, `Cmd + K` actions menu, shortcut recorder, and clipboard preview.
@MainActor
public final class LauncherViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let searchEngine: SearchEngine
    private let clipboardMediaDirectory: URL
    private let onActivateResult: (SearchResult, String) -> Void
    private let onDismissRequested: () -> Void
    private let onRequestAccessibility: () -> Void
    private let shortcutForKey: (String) -> HotkeySpec?
    private let onSaveShortcut: (String, HotkeySpec) -> Void
    private let onRemoveShortcut: (String) -> Void
    private let onRevealApp: (AppEntry) -> Void
    private let onCopyText: (String, String) -> Void
    private let onTogglePinClipboardEntry: (ClipboardEntry) -> Void
    private let onDeleteClipboardEntry: (ClipboardEntry) -> Void
    private let onPreviewClipboardEntry: (ClipboardEntry) -> Void
    private let onShareClipboardEntry: (ClipboardEntry, NSView) -> Void
    private let onPasteEmoji: (EmojiItem) -> Void
    private let onRecordingStateChanged: (Bool) -> Void
    private let onOpenSettings: () -> Void

    private let visualEffectView = NSVisualEffectView()
    private let searchIconView = NSImageView()
    private let searchField = NSTextField()
    private let statusBadge = NSTextField(labelWithString: "")

    private let permissionBanner = NSView()
    private let permissionLabel = NSTextField(labelWithString: "Grant Accessibility permission so ⌘Space overrides Spotlight.")
    private let permissionButton = NSButton(title: "Enable ⌘Space", target: nil, action: nil)
    private var permissionBannerHeightConstraint: NSLayoutConstraint?

    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let emojiGridView = EmojiGridContainerView()
    private let emptyStateLabel = NSTextField(labelWithString: "No matching apps or expressions")
    private let footerLabel = NSTextField(labelWithString: "↑↓ Navigate · ↩ Open / Copy · ⎋ Close")
    private let actionsButton = NSButton(title: "Actions ⌘K", target: nil, action: nil)
    private let feedbackLabel = NSTextField(labelWithString: "")

    private let actionsMenuOverlay = ActionsMenuOverlay()
    private let shortcutRecorderOverlay = ShortcutRecorderOverlay()

    public private(set) var mode: LauncherMode = .launcher
    private var results: [SearchResult] = []
    private var emojiItems: [EmojiItem] = []
    private var accessibilityGranted = true
    private var feedbackClearWorkItem: DispatchWorkItem?

    public init(
        searchEngine: SearchEngine,
        clipboardMediaDirectory: URL,
        shortcutForKey: @escaping (String) -> HotkeySpec?,
        onActivateResult: @escaping (SearchResult, String) -> Void,
        onSaveShortcut: @escaping (String, HotkeySpec) -> Void,
        onRemoveShortcut: @escaping (String) -> Void,
        onRevealApp: @escaping (AppEntry) -> Void,
        onCopyText: @escaping (String, String) -> Void,
        onTogglePinClipboardEntry: @escaping (ClipboardEntry) -> Void,
        onDeleteClipboardEntry: @escaping (ClipboardEntry) -> Void,
        onPreviewClipboardEntry: @escaping (ClipboardEntry) -> Void,
        onShareClipboardEntry: @escaping (ClipboardEntry, NSView) -> Void,
        onPasteEmoji: @escaping (EmojiItem) -> Void = { _ in },
        onRecordingStateChanged: @escaping (Bool) -> Void,
        onOpenSettings: @escaping () -> Void,
        onDismissRequested: @escaping () -> Void,
        onRequestAccessibility: @escaping () -> Void
    ) {
        self.searchEngine = searchEngine
        self.clipboardMediaDirectory = clipboardMediaDirectory
        self.shortcutForKey = shortcutForKey
        self.onActivateResult = onActivateResult
        self.onSaveShortcut = onSaveShortcut
        self.onRemoveShortcut = onRemoveShortcut
        self.onRevealApp = onRevealApp
        self.onCopyText = onCopyText
        self.onTogglePinClipboardEntry = onTogglePinClipboardEntry
        self.onDeleteClipboardEntry = onDeleteClipboardEntry
        self.onPreviewClipboardEntry = onPreviewClipboardEntry
        self.onShareClipboardEntry = onShareClipboardEntry
        self.onPasteEmoji = onPasteEmoji
        self.onRecordingStateChanged = onRecordingStateChanged
        self.onOpenSettings = onOpenSettings
        self.onDismissRequested = onDismissRequested
        self.onRequestAccessibility = onRequestAccessibility
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 680, height: 470))
        self.view = root
        setupLayout()
        reloadResults(resetSelection: true)
    }

    /// Switches into `mode`, clears the query (unless `preserveQuery` is true), dismisses transient
    /// overlays, reloads ranked results, and ensures the search input becomes first responder immediately.
    public func prepareForPresentation(mode: LauncherMode, preserveQuery: Bool = false) {
        self.mode = mode
        applyModeChrome()
        dismissTransientOverlays()
        if !preserveQuery {
            searchField.stringValue = ""
        }
        reloadResults(resetSelection: true)
        focusSearchInput()
    }

    /// Closes any open `Cmd + K` actions menu or shortcut recorder.
    public func dismissTransientOverlays() {
        actionsMenuOverlay.dismiss(notify: false)
        if !shortcutRecorderOverlay.isHidden {
            shortcutRecorderOverlay.dismiss()
        }
        onRecordingStateChanged(false)
    }

    /// Handles window-level key equivalents such as `Cmd + K` (Actions), `Cmd + Y` (Preview),
    /// and `Cmd + P` (Pin).
    public func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        // While recording a global shortcut, let the recorder capture any key combination untouched.
        guard shortcutRecorderOverlay.isHidden else { return false }

        let pressed = HotkeySpec(
            keyCode: event.keyCode,
            modifiers: HotkeyModifiers(nsFlags: event.modifierFlags)
        )

        if pressed == HotkeySpec.openSettings {
            dismissTransientOverlays()
            onOpenSettings()
            return true
        }

        if pressed == HotkeySpec.openActionsMenu {
            toggleActionsMenu()
            return true
        }

        if mode == .clipboard {
            if pressed == HotkeySpec.togglePreview {
                previewSelectedClipboardEntry()
                return true
            }
            if pressed == HotkeySpec.togglePin, case .clipboard(let entry, _) = selectedResult() {
                onTogglePinClipboardEntry(entry)
                reloadResults(resetSelection: false)
                return true
            }
        }
        if mode == .emoji {
            if pressed == HotkeySpec(keyCode: UInt16(kVK_Return), modifiers: .command),
               let item = emojiGridView.selectedEmoji {
                onPasteEmoji(item)
                return true
            }
        }
        return false
    }

    /// Forces keyboard focus onto the search text field and places the caret at the end.
    public func focusSearchInput() {
        view.window?.makeFirstResponder(searchField)
        if let editor = searchField.currentEditor() {
            let len = searchField.stringValue.utf16.count
            editor.selectedRange = NSRange(location: len, length: 0)
        }
    }

    /// Re-runs the search query against current index/database state.
    public func reloadResults(resetSelection: Bool = false) {
        if mode == .emoji {
            let previousChar = resetSelection ? nil : emojiGridView.selectedEmoji?.character
            emojiItems = searchEngine.searchEmojis(query: searchField.stringValue)
            emojiGridView.update(items: emojiItems, preserveSelectionFor: previousChar)
            emptyStateLabel.isHidden = !emojiItems.isEmpty
            updateStatusBadge()
            return
        }

        let previousID: String? = (!resetSelection && tableView.selectedRow >= 0 && tableView.selectedRow < results.count)
            ? results[tableView.selectedRow].id
            : nil

        results = switch mode {
        case .launcher:
            searchEngine.search(query: searchField.stringValue)
        case .clipboard:
            searchEngine.searchClipboard(query: searchField.stringValue)
        case .emoji:
            []
        }
        tableView.reloadData()

        emptyStateLabel.isHidden = !results.isEmpty
        updateStatusBadge()

        if results.isEmpty {
            tableView.deselectAll(nil)
        } else if let previousID, let restoredIndex = results.firstIndex(where: { $0.id == previousID }) {
            selectRow(restoredIndex)
        } else if mode == .clipboard && searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let entries: [ClipboardEntry] = results.compactMap {
                if case .clipboard(let entry, _) = $0 { return entry }
                return nil
            }
            selectRow(ClipboardEntry.defaultSelectionIndex(in: entries) ?? 0)
        } else {
            selectRow(0)
        }
    }

    private func applyModeChrome() {
        scrollView.isHidden = (mode == .emoji)
        emojiGridView.isHidden = (mode != .emoji)

        let symbolName: String
        switch mode {
        case .launcher:
            symbolName = "magnifyingglass"
            searchField.placeholderString = "Search apps, calculate, or convert units & currencies..."
            emptyStateLabel.stringValue = "No matching apps or expressions"
            footerLabel.stringValue = "↑↓ Navigate · ↩ Open / Copy · ⌘, Settings · ⎋ Close"
        case .clipboard:
            symbolName = "doc.on.clipboard"
            searchField.placeholderString = "Search clipboard history (text, images, videos, files)..."
            emptyStateLabel.stringValue = "No clipboard history yet"
            footerLabel.stringValue = "↑↓ Navigate · ↩ Paste · ⌘Y Preview · ⌘P Pin · ⎋ Close"
        case .emoji:
            symbolName = "face.smiling"
            searchField.placeholderString = "Search emojis (e.g. fire, heart, laugh, rocket)..."
            emptyStateLabel.stringValue = "No matching emojis"
            footerLabel.stringValue = "↑↓←→ Navigate · ↩ Copy · ⌘↩ Paste · ⎋ Close"
        }

        let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        searchIconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Search")?
            .withSymbolConfiguration(config)
    }

    /// Updates visibility of the Accessibility permission prompt banner.
    public func setAccessibilityGranted(_ granted: Bool) {
        accessibilityGranted = granted
        permissionBanner.isHidden = granted
        permissionBannerHeightConstraint?.constant = granted ? 0 : 38
    }

    /// Displays a brief transient status message in the footer (e.g., `"Copied 42"`).
    public func showTransientFeedback(_ text: String) {
        feedbackClearWorkItem?.cancel()
        feedbackLabel.stringValue = text
        feedbackLabel.isHidden = false

        let item = DispatchWorkItem { [weak self] in
            self?.feedbackLabel.isHidden = true
        }
        feedbackClearWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: item)
    }

    // MARK: - Layout

    private func setupLayout() {
        visualEffectView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = 14
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.layer?.borderWidth = 1
        visualEffectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        view.addSubview(visualEffectView)

        NSLayoutConstraint.activate([
            visualEffectView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            visualEffectView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            visualEffectView.topAnchor.constraint(equalTo: view.topAnchor),
            visualEffectView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            visualEffectView.widthAnchor.constraint(equalToConstant: LauncherPanel.defaultSize.width),
            visualEffectView.heightAnchor.constraint(equalToConstant: LauncherPanel.defaultSize.height)
        ])

        // Search header row
        let searchContainer = NSView()
        searchContainer.translatesAutoresizingMaskIntoConstraints = false

        let magConfig = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        searchIconView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")?
            .withSymbolConfiguration(magConfig)
        searchIconView.contentTintColor = .secondaryLabelColor
        searchIconView.translatesAutoresizingMaskIntoConstraints = false

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 20, weight: .regular)
        searchField.textColor = .labelColor
        searchField.placeholderString = "Search apps, calculate, or convert units & currencies..."
        searchField.delegate = self

        statusBadge.translatesAutoresizingMaskIntoConstraints = false
        statusBadge.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        statusBadge.textColor = .tertiaryLabelColor
        statusBadge.alignment = .right
        statusBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusBadge.setContentHuggingPriority(.required, for: .horizontal)

        let topDivider = makeDivider()

        searchContainer.addSubview(searchIconView)
        searchContainer.addSubview(searchField)
        searchContainer.addSubview(statusBadge)

        // Optional Accessibility banner
        permissionBanner.translatesAutoresizingMaskIntoConstraints = false
        permissionBanner.wantsLayer = true
        permissionBanner.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
        permissionBanner.isHidden = accessibilityGranted

        permissionLabel.translatesAutoresizingMaskIntoConstraints = false
        permissionLabel.font = .systemFont(ofSize: 12, weight: .medium)
        permissionLabel.textColor = .labelColor

        permissionButton.translatesAutoresizingMaskIntoConstraints = false
        permissionButton.bezelStyle = .rounded
        permissionButton.controlSize = .small
        permissionButton.target = self
        permissionButton.action = #selector(handlePermissionButton)

        permissionBanner.addSubview(permissionLabel)
        permissionBanner.addSubview(permissionButton)
        let bannerHeight = permissionBanner.heightAnchor.constraint(equalToConstant: accessibilityGranted ? 0 : 38)
        permissionBannerHeightConstraint = bannerHeight

        // Results table
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ResultColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.rowHeight = 46
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(handleTableDoubleClick)
        tableView.action = #selector(handleTableSingleClick)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        emojiGridView.translatesAutoresizingMaskIntoConstraints = false
        emojiGridView.isHidden = true
        emojiGridView.onSelectEmoji = { [weak self] _ in
            self?.focusSearchInput()
        }
        emojiGridView.onActivateEmoji = { [weak self] item in
            guard let self else { return }
            self.onActivateResult(.emoji(item: item), self.searchField.stringValue)
        }

        emptyStateLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyStateLabel.font = .systemFont(ofSize: 14, weight: .medium)
        emptyStateLabel.textColor = .tertiaryLabelColor
        emptyStateLabel.isHidden = true

        // Footer bar
        let bottomDivider = makeDivider()
        let footerView = NSView()
        footerView.translatesAutoresizingMaskIntoConstraints = false

        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        footerLabel.font = .systemFont(ofSize: 11, weight: .regular)
        footerLabel.textColor = .tertiaryLabelColor

        feedbackLabel.translatesAutoresizingMaskIntoConstraints = false
        feedbackLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        feedbackLabel.textColor = .systemGreen
        feedbackLabel.isHidden = true

        actionsButton.translatesAutoresizingMaskIntoConstraints = false
        actionsButton.isBordered = false
        actionsButton.font = .systemFont(ofSize: 11, weight: .medium)
        actionsButton.contentTintColor = .secondaryLabelColor
        actionsButton.target = self
        actionsButton.action = #selector(handleActionsButton)
        actionsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionsButton.setContentHuggingPriority(.required, for: .horizontal)

        footerView.addSubview(footerLabel)
        footerView.addSubview(feedbackLabel)
        footerView.addSubview(actionsButton)

        visualEffectView.addSubview(searchContainer)
        visualEffectView.addSubview(topDivider)
        visualEffectView.addSubview(permissionBanner)
        visualEffectView.addSubview(scrollView)
        visualEffectView.addSubview(emojiGridView)
        visualEffectView.addSubview(emptyStateLabel)
        visualEffectView.addSubview(bottomDivider)
        visualEffectView.addSubview(footerView)
        visualEffectView.addSubview(actionsMenuOverlay)
        visualEffectView.addSubview(shortcutRecorderOverlay)

        NSLayoutConstraint.activate([
            searchContainer.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            searchContainer.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            searchContainer.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            searchContainer.heightAnchor.constraint(equalToConstant: 58),

            searchIconView.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 18),
            searchIconView.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchIconView.widthAnchor.constraint(equalToConstant: 20),
            searchIconView.heightAnchor.constraint(equalToConstant: 20),

            searchField.leadingAnchor.constraint(equalTo: searchIconView.trailingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: statusBadge.leadingAnchor, constant: -10),
            searchField.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),

            statusBadge.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -16),
            statusBadge.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),

            topDivider.topAnchor.constraint(equalTo: searchContainer.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            permissionBanner.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            permissionBanner.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            permissionBanner.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            bannerHeight,

            permissionLabel.leadingAnchor.constraint(equalTo: permissionBanner.leadingAnchor, constant: 16),
            permissionLabel.centerYAnchor.constraint(equalTo: permissionBanner.centerYAnchor),

            permissionButton.trailingAnchor.constraint(equalTo: permissionBanner.trailingAnchor, constant: -14),
            permissionButton.centerYAnchor.constraint(equalTo: permissionBanner.centerYAnchor),

            scrollView.topAnchor.constraint(equalTo: permissionBanner.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor, constant: -4),

            emojiGridView.topAnchor.constraint(equalTo: permissionBanner.bottomAnchor, constant: 4),
            emojiGridView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            emojiGridView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            emojiGridView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor, constant: -4),

            emptyStateLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyStateLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            bottomDivider.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: footerView.topAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            footerView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            footerView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            footerView.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),
            footerView.heightAnchor.constraint(equalToConstant: 30),

            footerLabel.leadingAnchor.constraint(equalTo: footerView.leadingAnchor, constant: 16),
            footerLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            actionsButton.trailingAnchor.constraint(equalTo: footerView.trailingAnchor, constant: -14),
            actionsButton.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            feedbackLabel.trailingAnchor.constraint(equalTo: actionsButton.leadingAnchor, constant: -12),
            feedbackLabel.centerYAnchor.constraint(equalTo: footerView.centerYAnchor),

            actionsMenuOverlay.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor, constant: -12),
            actionsMenuOverlay.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor, constant: -6),

            shortcutRecorderOverlay.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            shortcutRecorderOverlay.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            shortcutRecorderOverlay.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            shortcutRecorderOverlay.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor)
        ])
    }

    private func makeDivider() -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.3).cgColor
        return line
    }

    private func updateStatusBadge() {
        let trimmed = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            switch mode {
            case .launcher:
                statusBadge.stringValue = "\(results.count) apps"
            case .clipboard:
                statusBadge.stringValue = "\(results.count) items"
            case .emoji:
                statusBadge.stringValue = "\(emojiItems.count) emojis"
            }
        } else {
            let count = (mode == .emoji) ? emojiItems.count : results.count
            statusBadge.stringValue = "\(count) results"
        }
    }

    // MARK: - Selection & Activation

    private func selectRow(_ index: Int) {
        guard !results.isEmpty else { return }
        let clamped = max(0, min(index, results.count - 1))
        tableView.selectRowIndexes(IndexSet(integer: clamped), byExtendingSelection: false)
        tableView.scrollRowToVisible(clamped)
    }

    private func moveSelection(delta: Int) {
        guard !results.isEmpty else { return }
        let current = tableView.selectedRow
        let next: Int
        if current < 0 {
            next = 0
        } else {
            next = (current + delta + results.count) % results.count
        }
        selectRow(next)
        // Refresh visible rows so the active row badge (`Open ↩`) stays accurate.
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: 0..<results.count), columnIndexes: IndexSet(integer: 0))
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
    }

    private func selectedResult() -> SearchResult? {
        if mode == .emoji {
            return emojiGridView.selectedEmoji.map { .emoji(item: $0) }
        }
        guard !results.isEmpty else { return nil }
        let row = tableView.selectedRow
        let index = (row >= 0 && row < results.count) ? row : 0
        return results[index]
    }

    private func activateSelectedRow() {
        guard let result = selectedResult() else { return }
        onActivateResult(result, searchField.stringValue)
    }

    private func toggleActionsMenu() {
        if !actionsMenuOverlay.isHidden {
            actionsMenuOverlay.dismiss(notify: true)
            return
        }
        guard let result = selectedResult() else { return }

        let query = searchField.stringValue
        let context = ActionContext(
            appIcon: { [weak self] app in
                self?.searchEngine.appIndexer.icon(for: app) ?? NSImage()
            },
            currentShortcut: { [weak self] key in
                self?.shortcutForKey(key)
            },
            openApp: { [weak self] app in
                self?.onActivateResult(
                    .application(app: app, score: 0, launchCount: 0, matchedIndices: []),
                    query
                )
            },
            runCommand: { [weak self] cmd in
                self?.onActivateResult(
                    .command(command: cmd, score: 0, launchCount: 0, matchedIndices: []),
                    query
                )
            },
            openSetting: { [weak self] pane in
                self?.onActivateResult(
                    .systemSetting(pane: pane, score: 0, launchCount: 0, matchedIndices: []),
                    query
                )
            },
            openShortcutRecorder: { [weak self] key, title, icon in
                self?.presentShortcutRecorder(targetKey: key, title: title, icon: icon)
            },
            removeShortcut: { [weak self] key in
                self?.onRemoveShortcut(key)
                self?.reloadResults(resetSelection: false)
                self?.focusSearchInput()
            },
            copyText: { [weak self] text, feedback in
                self?.onCopyText(text, feedback)
                self?.focusSearchInput()
            },
            revealInFinder: { [weak self] app in
                self?.onRevealApp(app)
            },
            pasteClipboardEntry: { [weak self] entry in
                self?.onActivateResult(.clipboard(entry: entry, matchedIndices: []), query)
            },
            previewClipboardEntry: { [weak self] entry in
                self?.presentPreview(for: entry)
            },
            togglePinClipboardEntry: { [weak self] entry in
                self?.onTogglePinClipboardEntry(entry)
                self?.reloadResults(resetSelection: false)
                self?.focusSearchInput()
            },
            shareClipboardEntry: { [weak self] entry in
                guard let self else { return }
                let anchor = self.shareAnchorView()
                self.onShareClipboardEntry(entry, anchor)
            },
            deleteClipboardEntry: { [weak self] entry in
                self?.onDeleteClipboardEntry(entry)
                self?.reloadResults(resetSelection: false)
                self?.focusSearchInput()
            },
            copyEmoji: { [weak self] item in
                guard let self else { return }
                self.onActivateResult(.emoji(item: item), query)
            },
            pasteEmoji: { [weak self] item in
                self?.onPasteEmoji(item)
            }
        )

        let built = LauncherActionBuilder.actions(for: result, context: context)
        actionsMenuOverlay.present(
            headerTitle: built.headerTitle,
            headerIcon: built.headerIcon,
            actions: built.actions,
            onDismiss: { [weak self] in
                self?.focusSearchInput()
            }
        )
    }

    private func presentShortcutRecorder(targetKey: String, title: String, icon: NSImage) {
        onRecordingStateChanged(true)
        let existing = shortcutForKey(targetKey)

        shortcutRecorderOverlay.present(
            title: title,
            icon: icon,
            existingShortcut: existing,
            onSave: { [weak self] spec in
                guard let self else { return }
                self.onRecordingStateChanged(false)
                self.onSaveShortcut(targetKey, spec)
                self.reloadResults(resetSelection: false)
                self.focusSearchInput()
            },
            onClear: { [weak self] in
                guard let self else { return }
                self.onRecordingStateChanged(false)
                self.onRemoveShortcut(targetKey)
                self.reloadResults(resetSelection: false)
                self.focusSearchInput()
            },
            onCancel: { [weak self] in
                guard let self else { return }
                self.onRecordingStateChanged(false)
                self.focusSearchInput()
            }
        )
    }

    private func previewSelectedClipboardEntry() {
        guard case .clipboard(let entry, _) = selectedResult() else { return }
        presentPreview(for: entry)
    }

    private func presentPreview(for entry: ClipboardEntry) {
        actionsMenuOverlay.dismiss(notify: false)
        onPreviewClipboardEntry(entry)
    }

    private func shareAnchorView() -> NSView {
        let row = tableView.selectedRow
        if row >= 0 && row < results.count, let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) {
            return rowView
        }
        return actionsButton
    }

    @objc private func handleActionsButton() {
        toggleActionsMenu()
    }

    @objc private func handlePermissionButton() {
        onRequestAccessibility()
    }

    @objc private func handleTableSingleClick() {
        if !actionsMenuOverlay.isHidden {
            actionsMenuOverlay.dismiss(notify: false)
        }
        let clicked = tableView.clickedRow
        guard clicked >= 0 && clicked < results.count else { return }
        selectRow(clicked)
        focusSearchInput()
    }

    @objc private func handleTableDoubleClick() {
        let clicked = tableView.clickedRow
        guard clicked >= 0 && clicked < results.count else { return }
        onActivateResult(results[clicked], searchField.stringValue)
    }

    // MARK: - NSTextFieldDelegate

    public func controlTextDidBeginEditing(_ obj: Notification) {
        if (obj.object as? NSTextField) === searchField, !actionsMenuOverlay.isHidden {
            actionsMenuOverlay.dismiss(notify: false)
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        reloadResults(resetSelection: true)
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if mode == .emoji {
            switch commandSelector {
            case #selector(NSResponder.moveDown(_:)):
                emojiGridView.moveRow(deltaRows: 1)
                return true
            case #selector(NSResponder.moveUp(_:)):
                emojiGridView.moveRow(deltaRows: -1)
                return true
            case #selector(NSResponder.insertTab(_:)):
                emojiGridView.moveSelection(delta: 1)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                emojiGridView.moveSelection(delta: -1)
                return true
            case #selector(NSResponder.moveLeft(_:)):
                if searchField.stringValue.isEmpty {
                    emojiGridView.moveSelection(delta: -1)
                    return true
                }
                return false
            case #selector(NSResponder.moveRight(_:)):
                let selectedRange = textView.selectedRange()
                let textLen = (textView.string as NSString).length
                if searchField.stringValue.isEmpty || (selectedRange.length == 0 && selectedRange.location == textLen) {
                    emojiGridView.moveSelection(delta: 1)
                    return true
                }
                return false
            case #selector(NSResponder.insertNewline(_:)):
                activateSelectedRow()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                onDismissRequested()
                return true
            default:
                return false
            }
        }

        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(delta: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(delta: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            activateSelectedRow()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onDismissRequested()
            return true
        default:
            return false
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        results.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        LauncherTableRowView()
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < results.count else { return nil }
        let cell = (tableView.makeView(withIdentifier: ResultCellView.reuseIdentifier, owner: self) as? ResultCellView)
            ?? ResultCellView(frame: .zero)
        cell.identifier = ResultCellView.reuseIdentifier
        let result = results[row]
        let shortcut: HotkeySpec? = switch result {
        case .application(let app, _, _, _):
            shortcutForKey(app.appKey)
        case .command(let cmd, _, _, _):
            shortcutForKey(cmd.commandKey)
        case .systemSetting(let pane, _, _, _):
            shortcutForKey(pane.paneKey)
        case .evaluation, .clipboard, .emoji:
            nil
        }
        cell.configure(
            with: result,
            appIndexer: searchEngine.appIndexer,
            clipboardMediaDirectory: clipboardMediaDirectory,
            shortcut: shortcut,
            isSelected: row == tableView.selectedRow
        )
        return cell
    }
}
