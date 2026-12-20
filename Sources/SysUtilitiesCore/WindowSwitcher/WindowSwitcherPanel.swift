import AppKit

/// Non-activating floating pill overlay styled like AltTab's icon+title switcher:
/// shows each window as its own card (small app icon + window title above a large app icon)
/// with a blue selection border on the currently targeted window.
@MainActor
public final class WindowSwitcherPanel: NSPanel {
    private static let cardSize = NSSize(width: 132, height: 132)
    private static let cardSpacing: CGFloat = 10
    private static let outerPadding: CGFloat = 16

    public var onSelectIndex: ((Int) -> Void)?

    private let pillView = NSVisualEffectView()
    private let rowsStack = NSStackView()
    private var itemViews: [WindowCardView] = []

    public init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 164),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false

        setupViews()
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Populates the switcher with `windows`, highlights `selectedIndex`, sizes to fit, and shows.
    public func show(windows: [SwitchableWindow], selectedIndex: Int, onScreen screen: NSScreen?) {
        guard !windows.isEmpty else { return }

        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxRowWidth = floor(visibleFrame.width * 0.88)
        let stepWidth = Self.cardSize.width + Self.cardSpacing
        let maxColumns = max(1, Int((maxRowWidth - Self.outerPadding * 2 + Self.cardSpacing) / stepWidth))

        rebuildGrid(windows: windows, selectedIndex: selectedIndex, maxColumns: maxColumns)

        let columnCount = min(windows.count, maxColumns)
        let rowCount = Int(ceil(Double(windows.count) / Double(maxColumns)))
        let panelWidth = Self.outerPadding * 2
            + CGFloat(columnCount) * Self.cardSize.width
            + CGFloat(max(0, columnCount - 1)) * Self.cardSpacing
        let panelHeight = Self.outerPadding * 2
            + CGFloat(rowCount) * Self.cardSize.height
            + CGFloat(max(0, rowCount - 1)) * Self.cardSpacing

        let size = NSSize(width: panelWidth, height: panelHeight)
        setContentSize(size)
        let x = visibleFrame.midX - (size.width / 2.0)
        let y = visibleFrame.midY - (size.height / 2.0)
        setFrameOrigin(NSPoint(x: round(x), y: round(y)))

        orderFrontRegardless()
    }

    /// Updates only the selection highlight while the panel is already visible.
    public func updateSelection(_ selectedIndex: Int) {
        for (idx, card) in itemViews.enumerated() {
            card.setSelected(idx == selectedIndex)
        }
    }

    /// Hides the switcher overlay and clears temporary card views.
    public func hide() {
        if isVisible {
            orderOut(nil)
        }
        clearGrid()
    }

    // MARK: - Grid Layout

    private func rebuildGrid(windows: [SwitchableWindow], selectedIndex: Int, maxColumns: Int) {
        clearGrid()

        var currentRowStack: NSStackView?
        for (index, window) in windows.enumerated() {
            if index % maxColumns == 0 {
                let row = NSStackView()
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = Self.cardSpacing
                row.translatesAutoresizingMaskIntoConstraints = false
                rowsStack.addArrangedSubview(row)
                currentRowStack = row
            }

            let card = WindowCardView(
                window: window,
                isSelected: index == selectedIndex,
                onClick: { [weak self] in
                    self?.onSelectIndex?(index)
                }
            )
            NSLayoutConstraint.activate([
                card.widthAnchor.constraint(equalToConstant: Self.cardSize.width),
                card.heightAnchor.constraint(equalToConstant: Self.cardSize.height)
            ])
            itemViews.append(card)
            currentRowStack?.addArrangedSubview(card)
        }
    }

    private func clearGrid() {
        for arranged in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        itemViews.removeAll()
    }

    private func setupViews() {
        pillView.translatesAutoresizingMaskIntoConstraints = false
        pillView.material = .hudWindow
        pillView.blendingMode = .behindWindow
        pillView.state = .active
        pillView.wantsLayer = true
        pillView.layer?.cornerRadius = 22
        pillView.layer?.masksToBounds = true
        pillView.layer?.borderWidth = 1
        pillView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = Self.cardSpacing

        let root = NSView()
        root.addSubview(pillView)
        pillView.addSubview(rowsStack)
        contentView = root

        NSLayoutConstraint.activate([
            pillView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pillView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pillView.topAnchor.constraint(equalTo: root.topAnchor),
            pillView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            rowsStack.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: Self.outerPadding),
            rowsStack.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -Self.outerPadding),
            rowsStack.topAnchor.constraint(equalTo: pillView.topAnchor, constant: Self.outerPadding),
            rowsStack.bottomAnchor.constraint(equalTo: pillView.bottomAnchor, constant: -Self.outerPadding)
        ])
    }
}

/// Individual AltTab-style window tile: `[small icon + window title]` header above a large app icon.
@MainActor
private final class WindowCardView: NSView {
    private let onClick: () -> Void
    private let miniIconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let appIconView = NSImageView()
    private var trackingArea: NSTrackingArea?
    private var isSelected = false
    private var isHovered = false

    init(window: SwitchableWindow, isSelected: Bool, onClick: @escaping () -> Void) {
        self.onClick = onClick
        self.isSelected = isSelected
        super.init(frame: .zero)
        setupViews(window: window)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSelected(_ selected: Bool) {
        guard isSelected != selected else { return }
        isSelected = selected
        updateAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return }
        onClick()
    }

    private func updateAppearance() {
        if isSelected {
            layer?.borderWidth = 2.5
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.11).cgColor
        } else if isHovered {
            layer?.borderWidth = 1.5
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        } else {
            layer?.borderWidth = 0
            layer?.borderColor = nil
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }

    private func setupViews(window: SwitchableWindow) {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        toolTip = "\(window.appName) — \(window.displayTitle)"

        miniIconView.translatesAutoresizingMaskIntoConstraints = false
        miniIconView.image = window.appIcon
        miniIconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = window.displayTitle
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        let headerStack = NSStackView(views: [miniIconView, titleLabel])
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = 6

        appIconView.translatesAutoresizingMaskIntoConstraints = false
        appIconView.image = window.appIcon
        appIconView.imageScaling = .scaleProportionallyUpOrDown

        addSubview(headerStack)
        addSubview(appIconView)

        NSLayoutConstraint.activate([
            miniIconView.widthAnchor.constraint(equalToConstant: 16),
            miniIconView.heightAnchor.constraint(equalToConstant: 16),

            headerStack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            headerStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),

            appIconView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 6),
            appIconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            appIconView.widthAnchor.constraint(equalToConstant: 82),
            appIconView.heightAnchor.constraint(equalToConstant: 82)
        ])
    }
}
