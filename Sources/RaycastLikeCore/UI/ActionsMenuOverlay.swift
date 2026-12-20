import AppKit

/// Keyboard-navigable, filterable Raycast-style Actions popover shown on `Cmd + K`.
@MainActor
public final class ActionsMenuOverlay: NSView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let container = NSVisualEffectView()
    private let headerIconView = NSImageView()
    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let filterField = NSTextField()

    private var allActions: [LauncherAction] = []
    private var filteredActions: [LauncherAction] = []
    private var onDismiss: (() -> Void)?
    private var heightConstraint: NSLayoutConstraint?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Presents the actions menu populated with `actions` and moves focus to the filter input.
    public func present(
        headerTitle: String,
        headerIcon: NSImage?,
        actions: [LauncherAction],
        onDismiss: @escaping () -> Void
    ) {
        self.allActions = actions
        self.filteredActions = actions
        self.onDismiss = onDismiss

        headerTitleLabel.stringValue = headerTitle
        headerIconView.image = headerIcon
        headerIconView.isHidden = (headerIcon == nil)

        filterField.stringValue = ""
        tableView.reloadData()
        if !filteredActions.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        updatePreferredHeight()

        isHidden = false
        window?.makeFirstResponder(filterField)
    }

    /// Hides the actions menu and notifies the caller to restore search focus.
    public func dismiss(notify: Bool = true) {
        guard !isHidden else { return }
        isHidden = true
        let callback = onDismiss
        onDismiss = nil
        if notify {
            callback?()
        }
    }

    private func setupViews() {
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false

        container.translatesAutoresizingMaskIntoConstraints = false
        container.material = .popover
        container.blendingMode = .withinWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 10
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        addSubview(container)

        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false

        headerIconView.translatesAutoresizingMaskIntoConstraints = false
        headerIconView.imageScaling = .scaleProportionallyUpOrDown

        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerTitleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        headerTitleLabel.textColor = .secondaryLabelColor
        headerTitleLabel.lineBreakMode = .byTruncatingTail

        headerView.addSubview(headerIconView)
        headerView.addSubview(headerTitleLabel)

        let topDivider = makeDivider()
        let bottomDivider = makeDivider()

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ActionColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowHeight = 32
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(handleRowClick)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        filterField.translatesAutoresizingMaskIntoConstraints = false
        filterField.isBordered = false
        filterField.drawsBackground = false
        filterField.focusRingType = .none
        filterField.font = .systemFont(ofSize: 12, weight: .regular)
        filterField.placeholderString = "Filter actions… (⎋ close)"
        filterField.delegate = self

        container.addSubview(headerView)
        container.addSubview(topDivider)
        container.addSubview(scrollView)
        container.addSubview(bottomDivider)
        container.addSubview(filterField)

        let height = container.heightAnchor.constraint(equalToConstant: 240)
        heightConstraint = height

        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: leadingAnchor),
            container.trailingAnchor.constraint(equalTo: trailingAnchor),
            container.topAnchor.constraint(equalTo: topAnchor),
            container.bottomAnchor.constraint(equalTo: bottomAnchor),
            container.widthAnchor.constraint(equalToConstant: 310),
            height,

            headerView.topAnchor.constraint(equalTo: container.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 32),

            headerIconView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 10),
            headerIconView.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            headerIconView.widthAnchor.constraint(equalToConstant: 16),
            headerIconView.heightAnchor.constraint(equalToConstant: 16),

            headerTitleLabel.leadingAnchor.constraint(equalTo: headerIconView.trailingAnchor, constant: 7),
            headerTitleLabel.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -10),
            headerTitleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            topDivider.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor, constant: -4),

            bottomDivider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: filterField.topAnchor, constant: -6),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            filterField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            filterField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            filterField.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
            filterField.heightAnchor.constraint(equalToConstant: 20)
        ])
    }

    private func makeDivider() -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.3).cgColor
        return line
    }

    private func updatePreferredHeight() {
        let visibleRows = max(1, min(filteredActions.count, 7))
        // Header (32) + dividers/padding (10) + rows + filter bar (32)
        let targetHeight = CGFloat(visibleRows) * 33.0 + 76.0
        heightConstraint?.constant = targetHeight
    }

    private func applyFilter() {
        let query = filterField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            filteredActions = allActions
        } else {
            filteredActions = allActions.filter {
                FuzzyMatcher.match(query: query, in: $0.title) != nil
            }
        }
        tableView.reloadData()
        if !filteredActions.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        updatePreferredHeight()
    }

    private func moveSelection(delta: Int) {
        guard !filteredActions.isEmpty else { return }
        let current = tableView.selectedRow
        let next = current < 0 ? 0 : (current + delta + filteredActions.count) % filteredActions.count
        tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        tableView.scrollRowToVisible(next)
    }

    private func executeSelectedAction() {
        let row = tableView.selectedRow
        let index = (row >= 0 && row < filteredActions.count) ? row : 0
        guard index < filteredActions.count else { return }
        let action = filteredActions[index]
        dismiss(notify: false)
        action.perform()
    }

    @objc private func handleRowClick() {
        let row = tableView.clickedRow
        guard row >= 0 && row < filteredActions.count else { return }
        let action = filteredActions[row]
        dismiss(notify: false)
        action.perform()
    }

    // MARK: - NSTextFieldDelegate

    public func controlTextDidChange(_ obj: Notification) {
        applyFilter()
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(delta: 1)
            return true
        case #selector(NSResponder.moveUp(_:)):
            moveSelection(delta: -1)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            executeSelectedAction()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            dismiss(notify: true)
            return true
        default:
            return false
        }
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        filteredActions.count
    }

    public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        LauncherTableRowView()
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0 && row < filteredActions.count else { return nil }
        let action = filteredActions[row]
        let cell = (tableView.makeView(withIdentifier: ActionCellView.reuseIdentifier, owner: self) as? ActionCellView)
            ?? ActionCellView(frame: .zero)
        cell.identifier = ActionCellView.reuseIdentifier
        cell.configure(with: action)
        return cell
    }
}

private final class ActionCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ActionCellView")

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .right
        hintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        hintLabel.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(hintLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: hintLabel.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            hintLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    func configure(with action: LauncherAction) {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        iconView.image = NSImage(systemSymbolName: action.systemImage, accessibilityDescription: action.title)?
            .withSymbolConfiguration(config)
        let color: NSColor = action.isDestructive ? .systemRed : .labelColor
        iconView.contentTintColor = action.isDestructive ? .systemRed : .secondaryLabelColor
        titleLabel.textColor = color
        titleLabel.stringValue = action.title
        hintLabel.stringValue = action.shortcutHint ?? ""
    }
}
