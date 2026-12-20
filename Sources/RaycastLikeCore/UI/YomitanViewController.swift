import AppKit
import Carbon
import UniformTypeIdentifiers

public enum YomitanPanelTab: Equatable, Sendable {
    case lookup
    case dictionaries
}

/// Flipped NSView container so `NSStackView` inside an `NSScrollView` anchors cleanly to the top-left.
@MainActor
private final class FlippedClipDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// Information-rich pure AppKit view controller for Yomitan dictionary lookup & dictionary management.
@MainActor
public final class YomitanViewController: NSViewController,
    NSTextFieldDelegate,
    NSTableViewDataSource,
    NSTableViewDelegate
{
    private let database: YomitanDatabase
    private let lookupEngine: YomitanLookupEngine
    private let onCopyText: (String, String) -> Void
    private let onRunOcrLookup: () -> Void
    private let onDismissRequested: () -> Void

    private var activeTab: YomitanPanelTab = .lookup
    private var currentOutcome: YomitanLookupOutcome?
    private var displayedTerms: [YomitanTermResult] = []
    private var isSentenceOverview = false
    private var tokenCandidateIndices: [Int] = []
    private var selectedTokenIndex: Int?
    private var dictionaries: [YomitanDictionarySummary] = []
    private var lookupTask: Task<Void, Never>?
    private var importTask: Task<Void, Never>?
    private var lookupGeneration: Int = 0
    private var isImporting = false

    // Chrome & Header
    private let visualEffectView = NSVisualEffectView()
    private let searchField = NSTextField()
    private let ocrButton = NSButton(title: "OCR", target: nil, action: nil)
    private let tabToggleButton = NSButton(title: "Dictionaries", target: nil, action: nil)
    private let closeButton = NSButton(title: "⎋", target: nil, action: nil)

    // Lookup Containers
    private let lookupContainer = NSView()
    private let tokenScrollView = NSScrollView()
    private let tokenStack = NSStackView()
    private var tokenBarHeightConstraint: NSLayoutConstraint!
    private let termsScrollView = NSScrollView()
    private let termsTableView = NSTableView()
    private let detailScrollView = NSScrollView()
    private let detailDocumentView = FlippedClipDocumentView()
    private let detailStack = NSStackView()
    private let lookupStatusLabel = NSTextField(labelWithString: "")

    // Dictionary Manager Containers
    private let dictionariesContainer = NSView()
    private let dictHeaderLabel = NSTextField(labelWithString: "Installed Dictionaries")
    private let importZipButton = NSButton(title: "Import .zip Dictionary…", target: nil, action: nil)
    private let importRaycastButton = NSButton(title: "Import Raycast Yomitan DB", target: nil, action: nil)
    private let importProgressBar = NSProgressIndicator()
    private let importStatusLabel = NSTextField(labelWithString: "")
    private let dictsScrollView = NSScrollView()
    private let dictsTableView = NSTableView()

    public init(
        database: YomitanDatabase,
        lookupEngine: YomitanLookupEngine,
        onCopyText: @escaping (String, String) -> Void,
        onRunOcrLookup: @escaping () -> Void,
        onDismissRequested: @escaping () -> Void
    ) {
        self.database = database
        self.lookupEngine = lookupEngine
        self.onCopyText = onCopyText
        self.onRunOcrLookup = onRunOcrLookup
        self.onDismissRequested = onDismissRequested
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: YomitanPanel.defaultSize))
        self.view = root
        setupLayout(in: root)
    }

    public func present(tab: YomitanPanelTab, initialQuery: String? = nil) {
        reloadDictionaries()
        switchTab(tab)

        if let initialQuery {
            searchField.stringValue = initialQuery
            triggerLookup(query: initialQuery)
        } else if tab == .lookup {
            if !searchField.stringValue.isEmpty {
                triggerLookup(query: searchField.stringValue)
            } else {
                renderDetailEmptyState(hasEnabled: dictionaries.contains(where: \.enabled))
            }
        }

        if tab == .lookup {
            focusSearchField()
        }
    }

    public func focusSearchField() {
        view.window?.makeFirstResponder(searchField)
        if let editor = searchField.currentEditor() {
            let len = (searchField.stringValue as NSString).length
            editor.selectedRange = NSRange(location: len, length: 0)
        }
    }

    public func updateOcrButtonTitle(shortcut: HotkeySpec?) {
        ocrButton.title = shortcut.map { "OCR \($0.displayString)" } ?? "OCR"
    }

    public func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == UInt16(kVK_Escape), flags.isEmpty {
            if activeTab == .dictionaries {
                switchTab(.lookup)
                focusSearchField()
            } else {
                onDismissRequested()
            }
            return true
        }

        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "w" {
            onDismissRequested()
            return true
        }

        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "l" {
            switchTab(.lookup)
            focusSearchField()
            searchField.selectText(nil)
            return true
        }

        if activeTab == .lookup {
            let rowCount = currentLeftRowCount
            if event.keyCode == UInt16(kVK_DownArrow), flags.isEmpty, rowCount > 0 {
                let nextRow = min(rowCount - 1, max(0, termsTableView.selectedRow + 1))
                selectTermRow(nextRow)
                return true
            }
            if event.keyCode == UInt16(kVK_UpArrow), flags.isEmpty, rowCount > 0 {
                let prevRow = max(0, termsTableView.selectedRow - 1)
                selectTermRow(prevRow)
                return true
            }
            if isSentenceOverview, event.keyCode == UInt16(kVK_Tab), flags.subtracting([.shift]).isEmpty {
                cycleActiveTokenCandidate(forward: !flags.contains(.shift))
                return true
            }
            if isSentenceOverview, flags == [.option],
               event.keyCode == UInt16(kVK_RightArrow) || event.keyCode == UInt16(kVK_LeftArrow) {
                cycleActiveTokenCandidate(forward: event.keyCode == UInt16(kVK_RightArrow))
                return true
            }
        }

        return false
    }

    // MARK: - Layout Setup

    private func setupLayout(in root: NSView) {
        visualEffectView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = 16
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.layer?.borderWidth = 1
        visualEffectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        root.addSubview(visualEffectView)

        NSLayoutConstraint.activate([
            visualEffectView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            visualEffectView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            visualEffectView.topAnchor.constraint(equalTo: root.topAnchor),
            visualEffectView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        // Top Header Bar
        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.addSubview(headerView)

        let titleBadge = NSTextField(labelWithString: "あ")
        titleBadge.translatesAutoresizingMaskIntoConstraints = false
        titleBadge.font = .systemFont(ofSize: 16, weight: .bold)
        titleBadge.textColor = .controlAccentColor
        titleBadge.alignment = .center

        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.isBordered = false
        searchField.focusRingType = .none
        searchField.drawsBackground = false
        searchField.font = .systemFont(ofSize: 18, weight: .regular)
        searchField.placeholderString = "Look up Japanese word, kana, romaji, or OCR sentence…"
        searchField.delegate = self

        ocrButton.translatesAutoresizingMaskIntoConstraints = false
        ocrButton.bezelStyle = .rounded
        ocrButton.controlSize = .small
        ocrButton.target = self
        ocrButton.action = #selector(ocrButtonTapped)

        tabToggleButton.translatesAutoresizingMaskIntoConstraints = false
        tabToggleButton.bezelStyle = .rounded
        tabToggleButton.controlSize = .small
        tabToggleButton.target = self
        tabToggleButton.action = #selector(toggleTabTapped)

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.bezelStyle = .rounded
        closeButton.controlSize = .small
        closeButton.target = self
        closeButton.action = #selector(closeTapped)

        headerView.addSubview(titleBadge)
        headerView.addSubview(searchField)
        headerView.addSubview(ocrButton)
        headerView.addSubview(tabToggleButton)
        headerView.addSubview(closeButton)

        let headerDivider = NSBox()
        headerDivider.boxType = .separator
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.addSubview(headerDivider)

        setupLookupContainer()
        setupDictionariesContainer()

        visualEffectView.addSubview(lookupContainer)
        visualEffectView.addSubview(dictionariesContainer)

        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            headerView.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 54),

            titleBadge.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 16),
            titleBadge.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            titleBadge.widthAnchor.constraint(equalToConstant: 24),

            searchField.leadingAnchor.constraint(equalTo: titleBadge.trailingAnchor, constant: 8),
            searchField.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            ocrButton.leadingAnchor.constraint(equalTo: searchField.trailingAnchor, constant: 10),
            ocrButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            tabToggleButton.leadingAnchor.constraint(equalTo: ocrButton.trailingAnchor, constant: 6),
            tabToggleButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            closeButton.leadingAnchor.constraint(equalTo: tabToggleButton.trailingAnchor, constant: 6),
            closeButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -14),
            closeButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerDivider.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            headerDivider.topAnchor.constraint(equalTo: headerView.bottomAnchor),

            lookupContainer.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            lookupContainer.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            lookupContainer.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            lookupContainer.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),

            dictionariesContainer.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            dictionariesContainer.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            dictionariesContainer.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            dictionariesContainer.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),
        ])
    }

    private func setupLookupContainer() {
        lookupContainer.translatesAutoresizingMaskIntoConstraints = false

        // Segmented OCR Token Strip (collapsed when <= 1 token)
        tokenScrollView.translatesAutoresizingMaskIntoConstraints = false
        tokenScrollView.drawsBackground = false
        tokenScrollView.hasHorizontalScroller = false
        tokenScrollView.hasVerticalScroller = false
        tokenScrollView.borderType = .noBorder

        tokenStack.translatesAutoresizingMaskIntoConstraints = false
        tokenStack.orientation = .horizontal
        tokenStack.spacing = 6
        tokenStack.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        tokenScrollView.documentView = tokenStack

        let tokenDivider = NSBox()
        tokenDivider.boxType = .separator
        tokenDivider.translatesAutoresizingMaskIntoConstraints = false

        // Left Term List
        let termsColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("TermColumn"))
        termsColumn.resizingMask = .autoresizingMask
        termsTableView.addTableColumn(termsColumn)
        termsTableView.headerView = nil
        termsTableView.backgroundColor = .clear
        termsTableView.rowHeight = 52
        termsTableView.intercellSpacing = NSSize(width: 0, height: 2)
        termsTableView.selectionHighlightStyle = .regular
        termsTableView.dataSource = self
        termsTableView.delegate = self

        termsScrollView.translatesAutoresizingMaskIntoConstraints = false
        termsScrollView.drawsBackground = false
        termsScrollView.hasVerticalScroller = true
        termsScrollView.autohidesScrollers = true
        termsScrollView.documentView = termsTableView

        let verticalDivider = NSBox()
        verticalDivider.boxType = .separator
        verticalDivider.translatesAutoresizingMaskIntoConstraints = false

        // Right Detail Pane
        detailScrollView.translatesAutoresizingMaskIntoConstraints = false
        detailScrollView.drawsBackground = false
        detailScrollView.hasVerticalScroller = true
        detailScrollView.autohidesScrollers = true

        detailDocumentView.translatesAutoresizingMaskIntoConstraints = false
        detailStack.translatesAutoresizingMaskIntoConstraints = false
        detailStack.orientation = .vertical
        detailStack.alignment = .leading
        detailStack.spacing = 14
        detailStack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 20, right: 20)

        detailDocumentView.addSubview(detailStack)
        detailScrollView.documentView = detailDocumentView

        // Footer bar
        let footerDivider = NSBox()
        footerDivider.boxType = .separator
        footerDivider.translatesAutoresizingMaskIntoConstraints = false

        lookupStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        lookupStatusLabel.font = .systemFont(ofSize: 11)
        lookupStatusLabel.textColor = .secondaryLabelColor

        lookupContainer.addSubview(tokenScrollView)
        lookupContainer.addSubview(tokenDivider)
        lookupContainer.addSubview(termsScrollView)
        lookupContainer.addSubview(verticalDivider)
        lookupContainer.addSubview(detailScrollView)
        lookupContainer.addSubview(footerDivider)
        lookupContainer.addSubview(lookupStatusLabel)

        tokenBarHeightConstraint = tokenScrollView.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            tokenScrollView.leadingAnchor.constraint(equalTo: lookupContainer.leadingAnchor),
            tokenScrollView.trailingAnchor.constraint(equalTo: lookupContainer.trailingAnchor),
            tokenScrollView.topAnchor.constraint(equalTo: lookupContainer.topAnchor),
            tokenBarHeightConstraint,

            tokenDivider.leadingAnchor.constraint(equalTo: lookupContainer.leadingAnchor),
            tokenDivider.trailingAnchor.constraint(equalTo: lookupContainer.trailingAnchor),
            tokenDivider.topAnchor.constraint(equalTo: tokenScrollView.bottomAnchor),

            termsScrollView.leadingAnchor.constraint(equalTo: lookupContainer.leadingAnchor),
            termsScrollView.topAnchor.constraint(equalTo: tokenDivider.bottomAnchor),
            termsScrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),
            termsScrollView.widthAnchor.constraint(equalToConstant: 264),

            verticalDivider.leadingAnchor.constraint(equalTo: termsScrollView.trailingAnchor),
            verticalDivider.topAnchor.constraint(equalTo: tokenDivider.bottomAnchor),
            verticalDivider.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            detailScrollView.leadingAnchor.constraint(equalTo: verticalDivider.trailingAnchor),
            detailScrollView.trailingAnchor.constraint(equalTo: lookupContainer.trailingAnchor),
            detailScrollView.topAnchor.constraint(equalTo: tokenDivider.bottomAnchor),
            detailScrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            detailDocumentView.widthAnchor.constraint(equalTo: detailScrollView.contentView.widthAnchor),
            detailStack.leadingAnchor.constraint(equalTo: detailDocumentView.leadingAnchor),
            detailStack.trailingAnchor.constraint(equalTo: detailDocumentView.trailingAnchor),
            detailStack.topAnchor.constraint(equalTo: detailDocumentView.topAnchor),
            detailStack.bottomAnchor.constraint(equalTo: detailDocumentView.bottomAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: lookupContainer.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: lookupContainer.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: lookupContainer.bottomAnchor, constant: -28),

            lookupStatusLabel.leadingAnchor.constraint(equalTo: lookupContainer.leadingAnchor, constant: 14),
            lookupStatusLabel.trailingAnchor.constraint(equalTo: lookupContainer.trailingAnchor, constant: -14),
            lookupStatusLabel.bottomAnchor.constraint(equalTo: lookupContainer.bottomAnchor, constant: -7),
        ])
    }

    private func setupDictionariesContainer() {
        dictionariesContainer.translatesAutoresizingMaskIntoConstraints = false
        dictionariesContainer.isHidden = true

        let topBar = NSView()
        topBar.translatesAutoresizingMaskIntoConstraints = false

        dictHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        dictHeaderLabel.font = .systemFont(ofSize: 14, weight: .semibold)

        importZipButton.translatesAutoresizingMaskIntoConstraints = false
        importZipButton.bezelStyle = .rounded
        importZipButton.target = self
        importZipButton.action = #selector(importZipTapped)

        importRaycastButton.translatesAutoresizingMaskIntoConstraints = false
        importRaycastButton.bezelStyle = .rounded
        importRaycastButton.target = self
        importRaycastButton.action = #selector(importRaycastTapped)
        importRaycastButton.isHidden = (YomitanDatabase.raycastLegacyDatabaseURL() == nil)

        topBar.addSubview(dictHeaderLabel)
        topBar.addSubview(importRaycastButton)
        topBar.addSubview(importZipButton)

        importProgressBar.translatesAutoresizingMaskIntoConstraints = false
        importProgressBar.isIndeterminate = false
        importProgressBar.minValue = 0
        importProgressBar.maxValue = 1
        importProgressBar.isHidden = true

        importStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        importStatusLabel.font = .systemFont(ofSize: 11.5)
        importStatusLabel.textColor = .secondaryLabelColor
        importStatusLabel.stringValue = "Import Yomitan v1/v3 .zip archives or clone your existing Raycast Yomitan database."

        let dictColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("DictColumn"))
        dictColumn.resizingMask = .autoresizingMask
        dictsTableView.addTableColumn(dictColumn)
        dictsTableView.headerView = nil
        dictsTableView.backgroundColor = .clear
        dictsTableView.rowHeight = 56
        dictsTableView.intercellSpacing = NSSize(width: 0, height: 4)
        dictsTableView.selectionHighlightStyle = .none
        dictsTableView.dataSource = self
        dictsTableView.delegate = self

        dictsScrollView.translatesAutoresizingMaskIntoConstraints = false
        dictsScrollView.drawsBackground = false
        dictsScrollView.hasVerticalScroller = true
        dictsScrollView.autohidesScrollers = true
        dictsScrollView.documentView = dictsTableView

        dictionariesContainer.addSubview(topBar)
        dictionariesContainer.addSubview(importProgressBar)
        dictionariesContainer.addSubview(importStatusLabel)
        dictionariesContainer.addSubview(dictsScrollView)

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: dictionariesContainer.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(equalTo: dictionariesContainer.trailingAnchor, constant: -16),
            topBar.topAnchor.constraint(equalTo: dictionariesContainer.topAnchor, constant: 14),
            topBar.heightAnchor.constraint(equalToConstant: 30),

            dictHeaderLabel.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            dictHeaderLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            importZipButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            importZipButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            importRaycastButton.trailingAnchor.constraint(equalTo: importZipButton.leadingAnchor, constant: -8),
            importRaycastButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            importStatusLabel.leadingAnchor.constraint(equalTo: dictionariesContainer.leadingAnchor, constant: 16),
            importStatusLabel.trailingAnchor.constraint(equalTo: dictionariesContainer.trailingAnchor, constant: -16),
            importStatusLabel.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 6),

            importProgressBar.leadingAnchor.constraint(equalTo: dictionariesContainer.leadingAnchor, constant: 16),
            importProgressBar.trailingAnchor.constraint(equalTo: dictionariesContainer.trailingAnchor, constant: -16),
            importProgressBar.topAnchor.constraint(equalTo: importStatusLabel.bottomAnchor, constant: 6),

            dictsScrollView.leadingAnchor.constraint(equalTo: dictionariesContainer.leadingAnchor, constant: 12),
            dictsScrollView.trailingAnchor.constraint(equalTo: dictionariesContainer.trailingAnchor, constant: -12),
            dictsScrollView.topAnchor.constraint(equalTo: importProgressBar.bottomAnchor, constant: 10),
            dictsScrollView.bottomAnchor.constraint(equalTo: dictionariesContainer.bottomAnchor, constant: -12),
        ])
    }

    // MARK: - Actions & Tab Switching

    @objc private func ocrButtonTapped() {
        onRunOcrLookup()
    }

    @objc private func toggleTabTapped() {
        switchTab(activeTab == .lookup ? .dictionaries : .lookup)
    }

    @objc private func closeTapped() {
        onDismissRequested()
    }

    private func switchTab(_ tab: YomitanPanelTab) {
        activeTab = tab
        lookupContainer.isHidden = (tab != .lookup)
        dictionariesContainer.isHidden = (tab != .dictionaries)
        searchField.isEnabled = (tab == .lookup)

        if tab == .dictionaries {
            tabToggleButton.title = "← Lookup"
            reloadDictionaries()
        } else {
            let enabledCount = dictionaries.filter(\.enabled).count
            tabToggleButton.title = "Dictionaries (\(enabledCount))"
            focusSearchField()
        }
    }

    public func controlTextDidChange(_ obj: Notification) {
        guard activeTab == .lookup else { return }
        triggerLookup(query: searchField.stringValue)
    }

    // MARK: - Lookup Pipeline

    private func triggerLookup(query: String) {
        lookupTask?.cancel()
        lookupGeneration += 1
        let gen = lookupGeneration
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            currentOutcome = nil
            isSentenceOverview = false
            tokenCandidateIndices = []
            displayedTerms = []
            selectedTokenIndex = nil
            rebuildTokenStrip(outcome: nil)
            termsTableView.reloadData()
            renderDetailEmptyState(hasEnabled: dictionaries.contains(where: \.enabled))
            lookupStatusLabel.stringValue = "Enter Japanese, kana, or romaji · ↑↓ navigate · ⎋ close"
            return
        }

        let engine = self.lookupEngine
        lookupTask = Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = engine.lookup(trimmed, maxResults: 35)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.lookupGeneration == gen else { return }
                self.applyLookupOutcome(outcome)
            }
        }
    }

    private func applyLookupOutcome(_ outcome: YomitanLookupOutcome) {
        currentOutcome = outcome
        selectedTokenIndex = nil

        if !outcome.hasEnabledDictionaries {
            isSentenceOverview = false
            tokenCandidateIndices = []
            displayedTerms = []
            rebuildTokenStrip(outcome: nil)
            termsTableView.reloadData()
            renderDetailEmptyState(hasEnabled: false)
            lookupStatusLabel.stringValue = "No enabled dictionaries"
            return
        }

        if outcome.tokens.count > 1 {
            isSentenceOverview = true
            tokenCandidateIndices = Array(repeating: 0, count: outcome.tokens.count)
            selectedTokenIndex = 0
            displayedTerms = outcome.terms
            rebuildTokenStrip(outcome: outcome)
            termsTableView.reloadData()
            selectTermRow(0)
            lookupStatusLabel.stringValue = "\(outcome.tokens.count) words in sentence · ↑↓ switch word · ⇥ switch candidate · ⎋ close"
            return
        }

        isSentenceOverview = false
        tokenCandidateIndices = []
        displayedTerms = outcome.terms
        rebuildTokenStrip(outcome: outcome)

        termsTableView.reloadData()
        if !displayedTerms.isEmpty {
            selectTermRow(0)
        } else {
            renderNoMatchState(outcome: outcome)
        }

        lookupStatusLabel.stringValue = "\(displayedTerms.count) entries · \(outcome.kanji.count) kanji · ↑↓ navigate · ⎋ close"
    }

    private var currentLeftRowCount: Int {
        if isSentenceOverview {
            return currentOutcome?.tokens.count ?? 0
        }
        return displayedTerms.count
    }

    private func selectTermRow(_ row: Int) {
        guard row >= 0, row < currentLeftRowCount else { return }
        termsTableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        termsTableView.scrollRowToVisible(row)

        if isSentenceOverview, let outcome = currentOutcome, row < outcome.tokens.count {
            selectedTokenIndex = row
            refreshTokenButtonStates()
            let token = outcome.tokens[row]
            let candIdx = tokenCandidateIndices[row]
            if candIdx < token.results.count {
                renderTermDetail(token.results[candIdx], outcome: outcome, activeToken: token, selectedCandidateIndex: candIdx)
            } else {
                renderNoMatchState(outcome: outcome)
            }
            return
        }

        if row < displayedTerms.count {
            renderTermDetail(displayedTerms[row], outcome: currentOutcome)
        }
    }

    private func cycleActiveTokenCandidate(forward: Bool) {
        guard isSentenceOverview,
              let outcome = currentOutcome else { return }
        let row = termsTableView.selectedRow
        guard row >= 0, row < outcome.tokens.count else { return }
        let count = outcome.tokens[row].results.count
        guard count > 1 else { return }

        let current = tokenCandidateIndices[row]
        let next = (current + (forward ? 1 : -1) + count) % count
        tokenCandidateIndices[row] = next
        renderTermDetail(
            outcome.tokens[row].results[next],
            outcome: outcome,
            activeToken: outcome.tokens[row],
            selectedCandidateIndex: next
        )
        termsTableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        termsTableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    // MARK: - Segmented OCR Token Strip

    private func rebuildTokenStrip(outcome: YomitanLookupOutcome?) {
        tokenStack.arrangedSubviews.forEach {
            tokenStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }

        guard let outcome, outcome.tokens.count > 1 else {
            tokenBarHeightConstraint.constant = 0
            return
        }

        let sentenceBtn = NSButton(title: "Sentence (\(outcome.tokens.count))", target: self, action: #selector(tokenPillTapped(_:)))
        sentenceBtn.tag = -2
        sentenceBtn.bezelStyle = .rounded
        sentenceBtn.controlSize = .small
        tokenStack.addArrangedSubview(sentenceBtn)

        if !outcome.terms.isEmpty && outcome.terms != outcome.tokens.first?.results {
            let fullBtn = NSButton(title: "Full Match", target: self, action: #selector(tokenPillTapped(_:)))
            fullBtn.tag = -1
            fullBtn.bezelStyle = .rounded
            fullBtn.controlSize = .small
            tokenStack.addArrangedSubview(fullBtn)
        }

        for (idx, token) in outcome.tokens.enumerated() {
            let label = token.results.isEmpty ? token.surface : "\(token.surface) (\(token.reading.isEmpty ? token.baseExpression : token.reading))"
            let btn = NSButton(title: label, target: self, action: #selector(tokenPillTapped(_:)))
            btn.tag = idx
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            btn.isEnabled = !token.results.isEmpty
            tokenStack.addArrangedSubview(btn)
        }

        tokenBarHeightConstraint.constant = 38
        refreshTokenButtonStates()
    }

    private func refreshTokenButtonStates() {
        for case let button as NSButton in tokenStack.arrangedSubviews {
            let isSelected: Bool
            if button.tag == -2 {
                isSelected = isSentenceOverview
            } else if button.tag == -1 {
                isSelected = !isSentenceOverview
            } else {
                isSelected = isSentenceOverview && (button.tag == selectedTokenIndex)
            }
            button.contentTintColor = isSelected ? .controlAccentColor : nil
        }
    }

    @objc private func tokenPillTapped(_ sender: NSButton) {
        guard let outcome = currentOutcome else { return }
        if sender.tag == -1 {
            isSentenceOverview = false
            selectedTokenIndex = nil
            displayedTerms = outcome.terms
            refreshTokenButtonStates()
            termsTableView.reloadData()
            if !displayedTerms.isEmpty {
                selectTermRow(0)
            } else {
                renderNoMatchState(outcome: outcome)
            }
            return
        }

        if sender.tag == -2 {
            isSentenceOverview = true
            let row = max(0, min(selectedTokenIndex ?? 0, outcome.tokens.count - 1))
            refreshTokenButtonStates()
            termsTableView.reloadData()
            selectTermRow(row)
            return
        }

        if sender.tag >= 0 && sender.tag < outcome.tokens.count {
            if !isSentenceOverview {
                isSentenceOverview = true
                termsTableView.reloadData()
            }
            selectTermRow(sender.tag)
        }
    }

    // MARK: - Detail Rendering

    private func clearDetailStack() {
        detailStack.arrangedSubviews.forEach {
            detailStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
    }

    private func renderDetailEmptyState(hasEnabled: Bool) {
        clearDetailStack()

        let heading = NSTextField(labelWithString: hasEnabled ? "Ready to Look Up" : "No Yomitan Dictionaries Loaded")
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        detailStack.addArrangedSubview(heading)

        let bodyText = hasEnabled
            ? "Type Japanese text, kana, romaji (e.g. taberu, 食べた), or run OCR + Yomitan on screen regions."
            : "Import a Yomitan .zip dictionary (JMdict, Kanjidic, Kanjium, JPDB Freq) or clone your existing Raycast Yomitan database."
        let body = makeWrappingLabel(bodyText, font: .systemFont(ofSize: 13), color: .secondaryLabelColor)
        detailStack.addArrangedSubview(body)

        if !hasEnabled {
            let openDictsBtn = NSButton(title: "Open Dictionary Manager", target: self, action: #selector(openDictManagerFromEmpty))
            openDictsBtn.bezelStyle = .rounded
            detailStack.addArrangedSubview(openDictsBtn)
        }
    }

    @objc private func openDictManagerFromEmpty() {
        switchTab(.dictionaries)
    }

    private func renderNoMatchState(outcome: YomitanLookupOutcome) {
        clearDetailStack()

        let title = NSTextField(labelWithString: "No exact dictionary entries for \"\(outcome.query)\"")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        detailStack.addArrangedSubview(title)

        if !outcome.kanji.isEmpty {
            addKanjiBreakdownSection(kanjiList: outcome.kanji, outcome: outcome)
        }
    }

    private func renderTermDetail(
        _ term: YomitanTermResult,
        outcome: YomitanLookupOutcome?,
        activeToken: YomitanSentenceToken? = nil,
        selectedCandidateIndex: Int = 0
    ) {
        clearDetailStack()

        if let activeToken, activeToken.results.count > 1 {
            let switcherRow = NSStackView()
            switcherRow.orientation = .horizontal
            switcherRow.alignment = .centerY
            switcherRow.spacing = 6

            let countLabel = NSTextField(labelWithString: "Matches (\(selectedCandidateIndex + 1)/\(activeToken.results.count)):")
            countLabel.font = .systemFont(ofSize: 11, weight: .semibold)
            countLabel.textColor = .secondaryLabelColor
            switcherRow.addArrangedSubview(countLabel)

            for (idx, cand) in activeToken.results.prefix(8).enumerated() {
                let btn = NSButton(title: cand.expression, target: self, action: #selector(candidateChipTapped(_:)))
                btn.tag = idx
                btn.bezelStyle = .rounded
                btn.controlSize = .small
                btn.contentTintColor = (idx == selectedCandidateIndex) ? .controlAccentColor : nil
                switcherRow.addArrangedSubview(btn)
            }

            let hintLabel = NSTextField(labelWithString: "⇥ cycle")
            hintLabel.font = .systemFont(ofSize: 10.5)
            hintLabel.textColor = .tertiaryLabelColor
            switcherRow.addArrangedSubview(hintLabel)

            detailStack.addArrangedSubview(switcherRow)
        }

        // 1. Headword + Reading + Copy Actions
        let headRow = NSStackView()
        headRow.orientation = .horizontal
        headRow.alignment = .firstBaseline
        headRow.spacing = 10

        let exprLabel = NSTextField(labelWithString: term.expression)
        exprLabel.font = .systemFont(ofSize: 28, weight: .bold)
        exprLabel.isSelectable = true
        headRow.addArrangedSubview(exprLabel)

        if !term.reading.isEmpty && term.reading != term.expression {
            let readingLabel = NSTextField(labelWithString: "【\(term.reading)】")
            readingLabel.font = .systemFont(ofSize: 16, weight: .medium)
            readingLabel.textColor = .secondaryLabelColor
            readingLabel.isSelectable = true
            headRow.addArrangedSubview(readingLabel)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headRow.addArrangedSubview(spacer)

        let copyWordBtn = NSButton(title: "Copy", target: self, action: #selector(copyButtonTapped(_:)))
        copyWordBtn.bezelStyle = .rounded
        copyWordBtn.controlSize = .small
        copyWordBtn.identifier = NSUserInterfaceItemIdentifier(term.expression)
        headRow.addArrangedSubview(copyWordBtn)

        if !term.reading.isEmpty && term.reading != term.expression {
            let copyReadingBtn = NSButton(title: "Copy Reading", target: self, action: #selector(copyButtonTapped(_:)))
            copyReadingBtn.bezelStyle = .rounded
            copyReadingBtn.controlSize = .small
            copyReadingBtn.identifier = NSUserInterfaceItemIdentifier(term.reading)
            headRow.addArrangedSubview(copyReadingBtn)
        }

        detailStack.addArrangedSubview(headRow)
        headRow.widthAnchor.constraint(equalTo: detailStack.widthAnchor, constant: -40).isActive = true

        // 2. Deinflection + Tags + Frequencies Pill Wrap Row
        var pills: [NSView] = []
        if !term.deinflectionReasons.isEmpty {
            let chain = ([term.matchedSurface] + term.deinflectionReasons).joined(separator: " ← ")
            pills.append(makeBadge(text: chain, color: .systemPurple))
        }
        for freq in term.frequencies.prefix(5) {
            pills.append(makeBadge(text: "\(freq.dictionary): #\(freq.displayValue)", color: .systemGreen))
        }
        for tag in term.allTags.prefix(8) {
            let tagColor = tagColorForCategory(outcome?.tagCatalog[tag]?.category)
            pills.append(makeBadge(text: tag, color: tagColor))
        }
        if !pills.isEmpty {
            let flow = buildPillFlowRows(pills: pills)
            detailStack.addArrangedSubview(flow)
        }

        // 3. Pitch Accent Section
        if !term.pitches.isEmpty {
            let pitchHeader = NSTextField(labelWithString: "Pitch Accent")
            pitchHeader.font = .systemFont(ofSize: 11.5, weight: .semibold)
            pitchHeader.textColor = .secondaryLabelColor
            detailStack.addArrangedSubview(pitchHeader)

            let pitchWrap = NSStackView()
            pitchWrap.orientation = .vertical
            pitchWrap.alignment = .leading
            pitchWrap.spacing = 6

            let effectiveReading = term.reading.isEmpty ? term.expression : term.reading
            for pitch in term.pitches.prefix(4) {
                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = 8
                row.addArrangedSubview(YomitanPitchAccentView(reading: effectiveReading, pattern: pitch))
                let dictBadge = makeBadge(text: pitch.dictionary, color: .secondaryLabelColor)
                row.addArrangedSubview(dictBadge)
                pitchWrap.addArrangedSubview(row)
            }
            detailStack.addArrangedSubview(pitchWrap)
        }

        // 4. Dictionary Definitions
        let defsHeader = NSTextField(labelWithString: "Definitions")
        defsHeader.font = .systemFont(ofSize: 11.5, weight: .semibold)
        defsHeader.textColor = .secondaryLabelColor
        detailStack.addArrangedSubview(defsHeader)

        for (index, defBlock) in term.definitions.enumerated() {
            let card = makeDefinitionCard(block: defBlock, index: index + 1)
            detailStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: detailStack.widthAnchor, constant: -40).isActive = true
        }

        // 5. Kanji Breakdown
        if let allKanji = outcome?.kanji, !allKanji.isEmpty {
            let exprKanjiChars = Set(term.expression.unicodeScalars.filter { YomitanJapanese.isKanji($0) }.map(String.init))
            let filtered = allKanji.filter { exprKanjiChars.contains($0.character) }
            let toDisplay = filtered.isEmpty ? allKanji : filtered
            if !toDisplay.isEmpty {
                addKanjiBreakdownSection(kanjiList: toDisplay, outcome: outcome)
            }
        }
    }

    private func addKanjiBreakdownSection(kanjiList: [YomitanKanjiResult], outcome: YomitanLookupOutcome?) {
        let header = NSTextField(labelWithString: "Kanji Breakdown")
        header.font = .systemFont(ofSize: 11.5, weight: .semibold)
        header.textColor = .secondaryLabelColor
        detailStack.addArrangedSubview(header)

        // Group entries by character so multiple kanji dicts don't spam cards
        var seen = Set<String>()
        for entry in kanjiList {
            if seen.contains(entry.character) { continue }
            seen.insert(entry.character)

            let card = makeCardContainer()
            let row = NSStackView()
            row.translatesAutoresizingMaskIntoConstraints = false
            row.orientation = .horizontal
            row.alignment = .top
            row.spacing = 12

            let charLabel = NSTextField(labelWithString: entry.character)
            charLabel.font = .systemFont(ofSize: 26, weight: .bold)
            charLabel.isSelectable = true
            charLabel.setContentHuggingPriority(.required, for: .horizontal)

            let infoStack = NSStackView()
            infoStack.orientation = .vertical
            infoStack.alignment = .leading
            infoStack.spacing = 4

            if !entry.meanings.isEmpty {
                let mLabel = makeWrappingLabel(
                    entry.meanings.joined(separator: ", "),
                    font: .systemFont(ofSize: 13, weight: .semibold),
                    color: .labelColor
                )
                infoStack.addArrangedSubview(mLabel)
            }

            var readingsParts: [String] = []
            if !entry.onyomi.isEmpty { readingsParts.append("音: \(entry.onyomi.joined(separator: "・"))") }
            if !entry.kunyomi.isEmpty { readingsParts.append("訓: \(entry.kunyomi.joined(separator: "・"))") }
            if !readingsParts.isEmpty {
                let rLabel = makeWrappingLabel(
                    readingsParts.joined(separator: "   "),
                    font: .systemFont(ofSize: 12),
                    color: .secondaryLabelColor
                )
                infoStack.addArrangedSubview(rLabel)
            }

            var metaParts: [String] = [entry.dictionary]
            if let strokes = entry.stats["strokes"] { metaParts.append("\(strokes) strokes") }
            if let jlpt = entry.stats["jlpt"] { metaParts.append("JLPT \(jlpt)") }
            if let grade = entry.stats["grade"] { metaParts.append("Grade \(grade)") }
            for freq in entry.frequencies.prefix(2) {
                metaParts.append("#\(freq.displayValue)")
            }
            let metaLabel = makeWrappingLabel(
                metaParts.joined(separator: " · "),
                font: .systemFont(ofSize: 11),
                color: .tertiaryLabelColor
            )
            infoStack.addArrangedSubview(metaLabel)

            row.addArrangedSubview(charLabel)
            row.addArrangedSubview(infoStack)

            card.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
                row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            ])
            detailStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: detailStack.widthAnchor, constant: -40).isActive = true
        }
    }

    @objc private func candidateChipTapped(_ sender: NSButton) {
        guard isSentenceOverview, let outcome = currentOutcome else { return }
        let row = termsTableView.selectedRow
        guard row >= 0, row < outcome.tokens.count else { return }
        let token = outcome.tokens[row]
        let idx = sender.tag
        guard idx >= 0, idx < token.results.count else { return }

        tokenCandidateIndices[row] = idx
        renderTermDetail(
            token.results[idx],
            outcome: outcome,
            activeToken: token,
            selectedCandidateIndex: idx
        )
        termsTableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        termsTableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    private func makeDefinitionCard(block: YomitanDefinitionBlock, index: Int) -> NSView {
        let card = makeCardContainer()
        let inner = NSStackView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 6

        let metaRow = NSStackView()
        metaRow.orientation = .horizontal
        metaRow.spacing = 6
        metaRow.addArrangedSubview(makeBadge(text: "\(index). \(block.dictionary)", color: .controlAccentColor))
        for tag in (block.definitionTags + block.termTags).prefix(5) {
            metaRow.addArrangedSubview(makeBadge(text: tag, color: .secondaryLabelColor))
        }
        for attr in block.attributions.prefix(2) {
            metaRow.addArrangedSubview(makeBadge(text: attr, color: .tertiaryLabelColor))
        }
        inner.addArrangedSubview(metaRow)

        if block.glossaryLines.isEmpty {
            inner.addArrangedSubview(makeWrappingLabel("(No text gloss)", font: .systemFont(ofSize: 13), color: .secondaryLabelColor))
        } else {
            var pendingBodyLines: [String] = []
            func flushBodyLines() {
                guard !pendingBodyLines.isEmpty else { return }
                let text = pendingBodyLines.joined(separator: "\n")
                pendingBodyLines.removeAll(keepingCapacity: true)
                inner.addArrangedSubview(makeWrappingLabel(text, font: .systemFont(ofSize: 13), color: .labelColor))
            }

            for line in block.glossaryLines {
                if line.hasPrefix("["), line.hasSuffix("]"), line.count > 2 {
                    flushBodyLines()
                    let tagText = String(line.dropFirst().dropLast())
                    let tagBadge = makeBadge(text: tagText, color: .secondaryLabelColor)
                    inner.addArrangedSubview(tagBadge)
                } else if line.hasPrefix("例: ") || line.hasPrefix("   ") {
                    flushBodyLines()
                    inner.addArrangedSubview(makeWrappingLabel(line, font: .systemFont(ofSize: 12), color: .secondaryLabelColor))
                } else {
                    pendingBodyLines.append(line.hasPrefix("• ") ? line : "• \(line)")
                }
            }
            flushBodyLines()
        }

        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])
        return card
    }

    private func makeCardContainer() -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.32).cgColor
        card.layer?.cornerRadius = 8
        card.layer?.borderWidth = 0.5
        card.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        return card
    }

    private func makeWrappingLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.isSelectable = true
        label.lineBreakMode = .byWordWrapping
        return label
    }

    private func makeBadge(text: String, color: NSColor) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.wantsLayer = true
        container.layer?.backgroundColor = color.withAlphaComponent(0.14).cgColor
        container.layer?.cornerRadius = 4

        let label = NSTextField(labelWithString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 10.5, weight: .medium)
        label.textColor = color

        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -2),
        ])
        return container
    }

    private func buildPillFlowRows(pills: [NSView]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4

        var row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 6
        var approxWidth: CGFloat = 0

        for pill in pills {
            let size = pill.fittingSize
            if approxWidth + size.width > 500, !row.arrangedSubviews.isEmpty {
                stack.addArrangedSubview(row)
                row = NSStackView()
                row.orientation = .horizontal
                row.spacing = 6
                approxWidth = 0
            }
            row.addArrangedSubview(pill)
            approxWidth += size.width + 6
        }
        if !row.arrangedSubviews.isEmpty {
            stack.addArrangedSubview(row)
        }
        return stack
    }

    private func tagColorForCategory(_ category: String?) -> NSColor {
        switch category {
        case "partOfSpeech": .systemBlue
        case "expression": .systemTeal
        case "frequent", "popular": .systemGreen
        case "archaism": .systemOrange
        default: .secondaryLabelColor
        }
    }

    @objc private func copyButtonTapped(_ sender: NSButton) {
        guard let text = sender.identifier?.rawValue, !text.isEmpty else { return }
        onCopyText(text, "Copied \(text)")
    }

    // MARK: - Dictionary Manager Actions

    private func reloadDictionaries() {
        dictionaries = (try? database.getDictionaries()) ?? []
        dictHeaderLabel.stringValue = "Installed Dictionaries (\(dictionaries.count))"
        importRaycastButton.isHidden = (YomitanDatabase.raycastLegacyDatabaseURL() == nil)
        dictsTableView.reloadData()
        if activeTab == .lookup {
            let enabledCount = dictionaries.filter(\.enabled).count
            tabToggleButton.title = "Dictionaries (\(enabledCount))"
        }
    }

    @objc private func importZipTapped() {
        guard !isImporting else { return }
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = true
        openPanel.allowedContentTypes = [.zip]
        openPanel.message = "Select one or more Yomitan dictionary .zip archives"

        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, !openPanel.urls.isEmpty else { return }
            self.runZipImport(urls: openPanel.urls)
        }

        if let window = view.window {
            openPanel.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(openPanel.runModal())
        }
    }

    private func runZipImport(urls: [URL]) {
        isImporting = true
        importZipButton.isEnabled = false
        importRaycastButton.isEnabled = false
        importProgressBar.isHidden = false
        importProgressBar.doubleValue = 0

        let db = self.database
        let engine = self.lookupEngine
        let urlCount = urls.count
        let applyProgress: @MainActor (Int, String, YomitanImportProgress) -> Void = { [weak self] idx, fileName, progress in
            guard let self else { return }
            let fraction = progress.total > 0 ? Double(progress.current) / Double(progress.total) : 0
            self.importProgressBar.doubleValue = fraction
            self.importStatusLabel.stringValue = "[\(idx + 1)/\(urlCount)] \(fileName): \(progress.phase)"
        }
        let applyCompletion: @MainActor (Int, String?) -> Void = { [weak self] importedCount, lastError in
            guard let self else { return }
            self.isImporting = false
            self.importZipButton.isEnabled = true
            self.importRaycastButton.isEnabled = true
            self.importProgressBar.isHidden = true
            self.reloadDictionaries()
            if let lastError {
                self.importStatusLabel.stringValue = "Imported \(importedCount)/\(urlCount). Error: \(lastError)"
            } else {
                self.importStatusLabel.stringValue = "Imported \(importedCount) dictionary archive(s) successfully."
            }
        }

        importTask = Task.detached(priority: .userInitiated) {
            var importedCount = 0
            var lastError: String?

            for (index, url) in urls.enumerated() {
                let fileName = url.lastPathComponent
                do {
                    _ = try await YomitanImporter.importZip(
                        at: url,
                        into: db,
                        replaceExisting: true,
                        onProgress: { progress in
                            Task { @MainActor in
                                applyProgress(index, fileName, progress)
                            }
                        }
                    )
                    importedCount += 1
                } catch {
                    lastError = error.localizedDescription
                }
            }

            engine.invalidateCaches()
            await applyCompletion(importedCount, lastError)
        }
    }

    @objc private func importRaycastTapped() {
        guard !isImporting, let legacyURL = YomitanDatabase.raycastLegacyDatabaseURL() else { return }

        isImporting = true
        importZipButton.isEnabled = false
        importRaycastButton.isEnabled = false
        importProgressBar.isHidden = false
        importProgressBar.isIndeterminate = true
        importProgressBar.startAnimation(nil)
        importStatusLabel.stringValue = "Cloning Raycast Yomitan SQLite database…"

        let db = self.database
        let engine = self.lookupEngine

        Task.detached(priority: .userInitiated) { [weak self] in
            var cloneError: String?
            do {
                try db.cloneDatabase(from: legacyURL)
                engine.invalidateCaches()
            } catch {
                cloneError = error.localizedDescription
            }

            await MainActor.run {
                guard let self else { return }
                self.isImporting = false
                self.importZipButton.isEnabled = true
                self.importRaycastButton.isEnabled = true
                self.importProgressBar.stopAnimation(nil)
                self.importProgressBar.isIndeterminate = false
                self.importProgressBar.isHidden = true
                self.reloadDictionaries()
                if let cloneError {
                    self.importStatusLabel.stringValue = "Clone failed: \(cloneError)"
                } else {
                    self.importStatusLabel.stringValue = "Cloned \(self.dictionaries.count) dictionaries from Raycast Yomitan."
                }
            }
        }
    }

    @objc private func toggleDictEnabledTapped(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < dictionaries.count else { return }
        let dict = dictionaries[row]
        try? database.setDictionaryEnabled(title: dict.title, enabled: sender.state == .on)
        lookupEngine.invalidateCaches()
        reloadDictionaries()
        if !searchField.stringValue.isEmpty {
            triggerLookup(query: searchField.stringValue)
        }
    }

    @objc private func moveDictUpTapped(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < dictionaries.count else { return }
        try? database.moveDictionaryPriority(title: dictionaries[row].title, up: true)
        lookupEngine.invalidateCaches()
        reloadDictionaries()
    }

    @objc private func moveDictDownTapped(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < dictionaries.count else { return }
        try? database.moveDictionaryPriority(title: dictionaries[row].title, up: false)
        lookupEngine.invalidateCaches()
        reloadDictionaries()
    }

    @objc private func deleteDictTapped(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < dictionaries.count else { return }
        let title = dictionaries[row].title

        let alert = NSAlert()
        alert.messageText = "Delete \"\(title)\"?"
        alert.informativeText = "All terms, pitch accents, frequencies, and kanji data from this dictionary will be removed."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning

        let performDelete: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            try? self.database.deleteDictionary(title: title)
            self.lookupEngine.invalidateCaches()
            self.reloadDictionaries()
        }

        if let window = view.window {
            alert.beginSheetModal(for: window, completionHandler: performDelete)
        } else {
            performDelete(alert.runModal())
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === termsTableView {
            return currentLeftRowCount
        }
        if tableView === dictsTableView {
            return dictionaries.count
        }
        return 0
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === termsTableView {
            return makeTermRowView(row: row)
        }
        if tableView === dictsTableView {
            return makeDictRowView(row: row)
        }
        return nil
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard let tableView = notification.object as? NSTableView, tableView === termsTableView else { return }
        let row = termsTableView.selectedRow
        guard row >= 0, row < currentLeftRowCount else { return }

        if isSentenceOverview, let outcome = currentOutcome, row < outcome.tokens.count {
            selectedTokenIndex = row
            refreshTokenButtonStates()
            let token = outcome.tokens[row]
            let candIdx = tokenCandidateIndices[row]
            if candIdx < token.results.count {
                renderTermDetail(
                    token.results[candIdx],
                    outcome: outcome,
                    activeToken: token,
                    selectedCandidateIndex: candIdx
                )
            } else {
                renderNoMatchState(outcome: outcome)
            }
            return
        }

        if row < displayedTerms.count {
            renderTermDetail(displayedTerms[row], outcome: currentOutcome)
        }
    }

    private func makeTermRowView(row: Int) -> NSView {
        let term: YomitanTermResult
        let surfacePrefix: String?
        if isSentenceOverview, let outcome = currentOutcome, row < outcome.tokens.count {
            let token = outcome.tokens[row]
            let candIdx = tokenCandidateIndices[row]
            if let resolved = candIdx < token.results.count ? token.results[candIdx] : token.results.first {
                term = resolved
            } else {
                let fallback = NSTableCellView()
                let label = NSTextField(labelWithString: token.surface)
                label.font = .systemFont(ofSize: 14, weight: .semibold)
                label.frame = NSRect(x: 10, y: 16, width: 220, height: 20)
                fallback.addSubview(label)
                return fallback
            }
            surfacePrefix = token.surface != term.expression ? "\(token.surface) → " : nil
        } else {
            term = displayedTerms[row]
            surfacePrefix = nil
        }

        let cell = NSTableCellView()

        let headwordText = (surfacePrefix ?? "") + term.expression
        let headword = NSTextField(labelWithString: headwordText)
        headword.font = .systemFont(ofSize: 14, weight: .semibold)
        headword.lineBreakMode = .byTruncatingTail

        let readingText = (!term.reading.isEmpty && term.reading != term.expression) ? term.reading : ""
        let readingLabel = NSTextField(labelWithString: readingText)
        readingLabel.font = .systemFont(ofSize: 11.5)
        readingLabel.textColor = .secondaryLabelColor
        readingLabel.lineBreakMode = .byTruncatingTail

        let firstGloss = term.definitions.first?.glossaryLines.first(where: { !$0.hasPrefix("[") && !$0.hasPrefix("例:") })
            ?? term.definitions.first?.glossaryLines.first
            ?? ""
        let subLabel = NSTextField(labelWithString: firstGloss)
        subLabel.font = .systemFont(ofSize: 11)
        subLabel.textColor = .tertiaryLabelColor
        subLabel.lineBreakMode = .byTruncatingTail

        var metaBadges: [String] = []
        if let pitch = term.pitches.first { metaBadges.append("[\(pitch.position)]") }
        if let freq = term.frequencies.first { metaBadges.append("#\(freq.displayValue)") }
        let badgeLabel = NSTextField(labelWithString: metaBadges.joined(separator: " "))
        badgeLabel.font = .monospacedSystemFont(ofSize: 10.5, weight: .medium)
        badgeLabel.textColor = .systemGreen
        badgeLabel.alignment = .right
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)

        let topRow = NSStackView(views: [headword, readingLabel, NSView(), badgeLabel])
        topRow.orientation = .horizontal
        topRow.spacing = 6
        topRow.alignment = .firstBaseline

        let vStack = NSStackView(views: [topRow, subLabel])
        vStack.translatesAutoresizingMaskIntoConstraints = false
        vStack.orientation = .vertical
        vStack.alignment = .leading
        vStack.spacing = 2

        cell.addSubview(vStack)
        NSLayoutConstraint.activate([
            vStack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            vStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -10),
            vStack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            topRow.widthAnchor.constraint(equalTo: vStack.widthAnchor),
        ])
        return cell
    }

    private func makeDictRowView(row: Int) -> NSView {
        let dict = dictionaries[row]
        let cell = NSTableCellView()
        cell.wantsLayer = true
        cell.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.28).cgColor
        cell.layer?.cornerRadius = 8

        let toggle = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleDictEnabledTapped(_:)))
        toggle.state = dict.enabled ? .on : .off
        toggle.tag = row
        toggle.setContentHuggingPriority(.required, for: .horizontal)

        let titleLabel = NSTextField(labelWithString: "\(dict.title)  \(dict.revision)")
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        let statsLabel = NSTextField(
            labelWithString: "\(dict.termCount) terms · \(dict.kanjiCount) kanji · \(dict.termMetaCount) meta · v\(dict.version)"
        )
        statsLabel.font = .systemFont(ofSize: 11)
        statsLabel.textColor = .secondaryLabelColor

        let infoStack = NSStackView(views: [titleLabel, statsLabel])
        infoStack.orientation = .vertical
        infoStack.alignment = .leading
        infoStack.spacing = 2

        let upBtn = NSButton(title: "↑", target: self, action: #selector(moveDictUpTapped(_:)))
        upBtn.tag = row
        upBtn.bezelStyle = .rounded
        upBtn.controlSize = .small
        upBtn.isEnabled = row > 0

        let downBtn = NSButton(title: "↓", target: self, action: #selector(moveDictDownTapped(_:)))
        downBtn.tag = row
        downBtn.bezelStyle = .rounded
        downBtn.controlSize = .small
        downBtn.isEnabled = row < dictionaries.count - 1

        let delBtn = NSButton(title: "Delete", target: self, action: #selector(deleteDictTapped(_:)))
        delBtn.tag = row
        delBtn.bezelStyle = .rounded
        delBtn.controlSize = .small
        delBtn.contentTintColor = .systemRed

        let hStack = NSStackView(views: [toggle, infoStack, NSView(), upBtn, downBtn, delBtn])
        hStack.translatesAutoresizingMaskIntoConstraints = false
        hStack.orientation = .horizontal
        hStack.alignment = .centerY
        hStack.spacing = 8

        cell.addSubview(hStack)
        NSLayoutConstraint.activate([
            hStack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 12),
            hStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12),
            hStack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
