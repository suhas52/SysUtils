import AppKit

/// Individual emoji tile inside the 8-column Emoji Picker `NSCollectionView`.
@MainActor
final class EmojiTileItem: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("EmojiTileItem")

    private let glyphLabel = NSTextField(labelWithString: "")

    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    override func loadView() {
        let root = EmojiTileContainerView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 10
        root.layer?.borderWidth = 1
        root.layer?.borderColor = NSColor.clear.cgColor
        root.onClick = { [weak self] clickCount in
            guard let self else { return }
            if clickCount >= 2 {
                self.onDoubleClick?()
            } else {
                self.onSingleClick?()
            }
        }

        glyphLabel.translatesAutoresizingMaskIntoConstraints = false
        glyphLabel.font = .systemFont(ofSize: 30)
        glyphLabel.alignment = .center
        glyphLabel.lineBreakMode = .byClipping

        root.addSubview(glyphLabel)
        NSLayoutConstraint.activate([
            glyphLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            glyphLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        self.view = root
    }

    func configure(with emoji: EmojiItem, isSelected: Bool) {
        glyphLabel.stringValue = emoji.character
        view.toolTip = emoji.displayName
        updateSelectionAppearance(isSelected)
    }

    override var isSelected: Bool {
        didSet {
            updateSelectionAppearance(isSelected)
        }
    }

    private func updateSelectionAppearance(_ selected: Bool) {
        if selected {
            view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.24).cgColor
            view.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
        } else {
            view.layer?.backgroundColor = NSColor.clear.cgColor
            view.layer?.borderColor = NSColor.clear.cgColor
        }
    }
}

private final class EmojiTileContainerView: NSView {
    var onClick: ((Int) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onClick?(event.clickCount)
    }
}

/// Raycast/Spotlight-style 8-column emoji grid with a bottom info bar for the active selection.
@MainActor
final class EmojiGridContainerView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    static let columnsCount = 8

    private let scrollView = NSScrollView()
    private let collectionView = NSCollectionView()
    private let infoDivider = NSView()
    private let infoBar = NSView()
    private let previewGlyphLabel = NSTextField(labelWithString: "")
    private let nameLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "↩ Copy")

    private var items: [EmojiItem] = []
    private(set) var selectedIndex: Int = 0

    var onSelectEmoji: ((EmojiItem) -> Void)?
    var onActivateEmoji: ((EmojiItem) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var selectedEmoji: EmojiItem? {
        guard !items.isEmpty, selectedIndex >= 0, selectedIndex < items.count else { return nil }
        return items[selectedIndex]
    }

    func update(items: [EmojiItem], preserveSelectionFor previousCharacter: String?) {
        self.items = items
        collectionView.reloadData()

        guard !items.isEmpty else {
            selectedIndex = 0
            updateInfoBar()
            return
        }

        if let previousCharacter,
           let restored = items.firstIndex(where: { $0.character == previousCharacter }) {
            selectIndex(restored)
        } else {
            selectIndex(0)
        }
    }

    func selectIndex(_ index: Int) {
        guard !items.isEmpty else {
            selectedIndex = 0
            updateInfoBar()
            return
        }
        let clamped = max(0, min(index, items.count - 1))
        selectedIndex = clamped

        let indexPath = IndexPath(item: clamped, section: 0)
        collectionView.selectionIndexPaths = [indexPath]
        if let attrs = collectionView.layoutAttributesForItem(at: indexPath) {
            collectionView.scrollToVisible(attrs.frame.insetBy(dx: 0, dy: -8))
        }
        updateInfoBar()
        onSelectEmoji?(items[clamped])
    }

    func moveSelection(delta: Int) {
        guard !items.isEmpty else { return }
        let target = selectedIndex + delta
        if target < 0 {
            selectIndex(0)
        } else if target >= items.count {
            selectIndex(items.count - 1)
        } else {
            selectIndex(target)
        }
    }

    func moveRow(deltaRows: Int) {
        guard !items.isEmpty else { return }
        let candidate = selectedIndex + deltaRows * Self.columnsCount
        if candidate >= 0 && candidate < items.count {
            selectIndex(candidate)
        } else if deltaRows > 0 {
            selectIndex(items.count - 1)
        } else if deltaRows < 0 {
            selectIndex(0)
        }
    }

    // MARK: - Layout

    private func setupViews() {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 74, height: 64)
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 6
        layout.sectionInset = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)

        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(
            EmojiTileItem.self,
            forItemWithIdentifier: EmojiTileItem.reuseIdentifier
        )

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        infoDivider.translatesAutoresizingMaskIntoConstraints = false
        infoDivider.wantsLayer = true
        infoDivider.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.28).cgColor

        infoBar.translatesAutoresizingMaskIntoConstraints = false

        previewGlyphLabel.translatesAutoresizingMaskIntoConstraints = false
        previewGlyphLabel.font = .systemFont(ofSize: 20)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        hintLabel.setContentHuggingPriority(.required, for: .horizontal)

        infoBar.addSubview(previewGlyphLabel)
        infoBar.addSubview(nameLabel)
        infoBar.addSubview(metaLabel)
        infoBar.addSubview(hintLabel)

        addSubview(scrollView)
        addSubview(infoDivider)
        addSubview(infoBar)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: infoDivider.topAnchor),

            infoDivider.leadingAnchor.constraint(equalTo: leadingAnchor),
            infoDivider.trailingAnchor.constraint(equalTo: trailingAnchor),
            infoDivider.bottomAnchor.constraint(equalTo: infoBar.topAnchor),
            infoDivider.heightAnchor.constraint(equalToConstant: 1),

            infoBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            infoBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            infoBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            infoBar.heightAnchor.constraint(equalToConstant: 34),

            previewGlyphLabel.leadingAnchor.constraint(equalTo: infoBar.leadingAnchor, constant: 16),
            previewGlyphLabel.centerYAnchor.constraint(equalTo: infoBar.centerYAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: previewGlyphLabel.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: infoBar.centerYAnchor),

            metaLabel.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 8),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: hintLabel.leadingAnchor, constant: -10),
            metaLabel.centerYAnchor.constraint(equalTo: infoBar.centerYAnchor),

            hintLabel.trailingAnchor.constraint(equalTo: infoBar.trailingAnchor, constant: -16),
            hintLabel.centerYAnchor.constraint(equalTo: infoBar.centerYAnchor),
        ])
    }

    private func updateInfoBar() {
        guard let item = selectedEmoji else {
            previewGlyphLabel.stringValue = ""
            nameLabel.stringValue = ""
            metaLabel.stringValue = ""
            hintLabel.isHidden = true
            return
        }
        previewGlyphLabel.stringValue = item.character
        nameLabel.stringValue = item.displayName
        if item.keywords.isEmpty {
            metaLabel.stringValue = item.category.rawValue
        } else {
            metaLabel.stringValue = "\(item.category.rawValue) · \(item.keywordsSummary)"
        }
        hintLabel.isHidden = false
    }

    // MARK: - NSCollectionViewDataSource

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item = collectionView.makeItem(
            withIdentifier: EmojiTileItem.reuseIdentifier,
            for: indexPath
        ) as! EmojiTileItem
        let index = indexPath.item
        guard index >= 0, index < items.count else { return item }
        let emoji = items[index]
        item.configure(with: emoji, isSelected: index == selectedIndex)
        item.onSingleClick = { [weak self] in
            self?.selectIndex(index)
        }
        item.onDoubleClick = { [weak self] in
            guard let self, index < self.items.count else { return }
            self.selectIndex(index)
            self.onActivateEmoji?(self.items[index])
        }
        return item
    }
}
