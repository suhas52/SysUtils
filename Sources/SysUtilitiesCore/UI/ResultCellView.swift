import AppKit

/// Table cell rendering either a highlighted application row or a pinned calculation/conversion card.
final class ResultCellView: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ResultCellView")

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let shortcutPillBox = NSView()
    private let shortcutPillLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let textStack = NSStackView()
    private var textTrailingToBadgeConstraint: NSLayoutConstraint?
    private var textTrailingToShortcutConstraint: NSLayoutConstraint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        wantsLayer = true

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = .labelColor

        subtitleLabel.lineBreakMode = .byTruncatingMiddle
        subtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor

        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(subtitleLabel)

        shortcutPillBox.translatesAutoresizingMaskIntoConstraints = false
        shortcutPillBox.wantsLayer = true
        shortcutPillBox.layer?.cornerRadius = 5
        shortcutPillBox.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        shortcutPillBox.layer?.borderWidth = 0.5
        shortcutPillBox.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
        shortcutPillBox.isHidden = true

        shortcutPillLabel.translatesAutoresizingMaskIntoConstraints = false
        shortcutPillLabel.font = .monospacedSystemFont(ofSize: 11, weight: .semibold)
        shortcutPillLabel.textColor = .secondaryLabelColor
        shortcutPillLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        shortcutPillLabel.setContentHuggingPriority(.required, for: .horizontal)
        shortcutPillBox.addSubview(shortcutPillLabel)

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        badgeLabel.textColor = .tertiaryLabelColor
        badgeLabel.alignment = .right
        badgeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        badgeLabel.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(iconView)
        addSubview(textStack)
        addSubview(shortcutPillBox)
        addSubview(badgeLabel)

        let toBadge = textStack.trailingAnchor.constraint(lessThanOrEqualTo: badgeLabel.leadingAnchor, constant: -10)
        let toShortcut = textStack.trailingAnchor.constraint(lessThanOrEqualTo: shortcutPillBox.leadingAnchor, constant: -8)
        toShortcut.isActive = false
        textTrailingToBadgeConstraint = toBadge
        textTrailingToShortcutConstraint = toShortcut

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            toBadge,

            shortcutPillBox.trailingAnchor.constraint(equalTo: badgeLabel.leadingAnchor, constant: -8),
            shortcutPillBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            shortcutPillBox.heightAnchor.constraint(equalToConstant: 20),

            shortcutPillLabel.leadingAnchor.constraint(equalTo: shortcutPillBox.leadingAnchor, constant: 6),
            shortcutPillLabel.trailingAnchor.constraint(equalTo: shortcutPillBox.trailingAnchor, constant: -6),
            shortcutPillLabel.centerYAnchor.constraint(equalTo: shortcutPillBox.centerYAnchor),

            badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    func configure(
        with result: SearchResult,
        appIndexer: AppIndexer,
        clipboardMediaDirectory: URL,
        shortcut: HotkeySpec?,
        isSelected: Bool
    ) {
        switch result {
        case .evaluation(let eval):
            shortcutPillBox.isHidden = true
            textTrailingToShortcutConstraint?.isActive = false
            textTrailingToBadgeConstraint?.isActive = true
            let symbolName: String
            let badgeText: String
            let tint: NSColor

            switch eval.kind {
            case .calculation:
                symbolName = "equal.square.fill"
                badgeText = "Calculation  ↩ Copy"
                tint = .systemBlue
            case .unitConversion:
                symbolName = "arrow.left.arrow.right.square.fill"
                badgeText = "Unit  ↩ Copy"
                tint = .systemTeal
            case .currencyConversion:
                symbolName = "dollarsign.square.fill"
                badgeText = "Currency  ↩ Copy"
                tint = .systemGreen
            case .timezoneConversion:
                symbolName = "clock.fill"
                badgeText = "Time  ↩ Copy"
                tint = .systemOrange
            }

            let config = NSImage.SymbolConfiguration(pointSize: 22, weight: .medium)
            let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: badgeText)?
                .withSymbolConfiguration(config)
            iconView.image = symbol
            iconView.contentTintColor = tint

            titleLabel.attributedStringValue = NSAttributedString(
                string: eval.formattedAnswer,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                    .foregroundColor: NSColor.labelColor
                ]
            )
            subtitleLabel.stringValue = eval.detail
            subtitleLabel.isHidden = false
            badgeLabel.stringValue = badgeText

        case .application(let app, _, let launchCount, let matchedIndices):
            iconView.contentTintColor = nil
            iconView.image = appIndexer.icon(for: app)

            titleLabel.attributedStringValue = Self.highlightedTitle(
                app.name,
                matchedIndices: matchedIndices
            )

            if app.aliases.isEmpty {
                subtitleLabel.stringValue = Self.compactPath(app.path)
            } else {
                subtitleLabel.stringValue = "\(app.aliases[0]) · \(Self.compactPath(app.path))"
            }
            subtitleLabel.isHidden = false

            if let shortcut {
                shortcutPillLabel.stringValue = shortcut.displayString
                shortcutPillBox.isHidden = false
                textTrailingToBadgeConstraint?.isActive = false
                textTrailingToShortcutConstraint?.isActive = true
            } else {
                shortcutPillBox.isHidden = true
                textTrailingToShortcutConstraint?.isActive = false
                textTrailingToBadgeConstraint?.isActive = true
            }

            if isSelected {
                badgeLabel.stringValue = "Open  ↩"
            } else if launchCount > 0 {
                badgeLabel.stringValue = "\(launchCount)×"
            } else {
                badgeLabel.stringValue = "App"
            }

        case .command(let cmd, _, let launchCount, let matchedIndices):
            iconView.image = cmd.iconImage(pointSize: 20)
            iconView.contentTintColor = .controlAccentColor

            titleLabel.attributedStringValue = Self.highlightedTitle(
                cmd.title,
                matchedIndices: matchedIndices
            )
            subtitleLabel.stringValue = cmd.subtitle
            subtitleLabel.isHidden = cmd.subtitle.isEmpty

            if let shortcut {
                shortcutPillLabel.stringValue = shortcut.displayString
                shortcutPillBox.isHidden = false
                textTrailingToBadgeConstraint?.isActive = false
                textTrailingToShortcutConstraint?.isActive = true
            } else {
                shortcutPillBox.isHidden = true
                textTrailingToShortcutConstraint?.isActive = false
                textTrailingToBadgeConstraint?.isActive = true
            }

            if isSelected {
                badgeLabel.stringValue = "Run  ↩"
            } else if launchCount > 0 {
                badgeLabel.stringValue = "\(launchCount)×"
            } else {
                badgeLabel.stringValue = "Command"
            }

        case .systemSetting(let pane, _, let launchCount, let matchedIndices):
            iconView.image = pane.iconImage(pointSize: 20)
            iconView.contentTintColor = .secondaryLabelColor

            titleLabel.attributedStringValue = Self.highlightedTitle(
                pane.title,
                matchedIndices: matchedIndices
            )
            subtitleLabel.stringValue = pane.subtitle
            subtitleLabel.isHidden = false

            if let shortcut {
                shortcutPillLabel.stringValue = shortcut.displayString
                shortcutPillBox.isHidden = false
                textTrailingToBadgeConstraint?.isActive = false
                textTrailingToShortcutConstraint?.isActive = true
            } else {
                shortcutPillBox.isHidden = true
                textTrailingToShortcutConstraint?.isActive = false
                textTrailingToBadgeConstraint?.isActive = true
            }

            if isSelected {
                badgeLabel.stringValue = "Open  ↩"
            } else if launchCount > 0 {
                badgeLabel.stringValue = "\(launchCount)×"
            } else {
                badgeLabel.stringValue = "Setting"
            }

        case .clipboard(let entry, let matchedIndices):
            configureClipboard(
                entry: entry,
                matchedIndices: matchedIndices,
                mediaDirectory: clipboardMediaDirectory,
                isSelected: isSelected
            )

        case .emoji(let item):
            shortcutPillBox.isHidden = true
            textTrailingToShortcutConstraint?.isActive = false
            textTrailingToBadgeConstraint?.isActive = true
            iconView.image = nil
            titleLabel.stringValue = "\(item.character)  \(item.displayName)"
            subtitleLabel.stringValue = item.category.rawValue
            subtitleLabel.isHidden = false
            badgeLabel.stringValue = isSelected ? "Copy  ↩" : "Emoji"
        }
    }

    @MainActor
    private static let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 150
        return cache
    }()

    @MainActor
    private func configureClipboard(
        entry: ClipboardEntry,
        matchedIndices: [Int],
        mediaDirectory: URL,
        isSelected: Bool
    ) {
        titleLabel.attributedStringValue = Self.highlightedTitle(
            entry.displayTitle,
            matchedIndices: matchedIndices
        )
        subtitleLabel.stringValue = entry.displaySubtitle(mediaDirectory: mediaDirectory)
        subtitleLabel.isHidden = false

        if entry.isPinned {
            shortcutPillLabel.stringValue = "Pinned"
            shortcutPillBox.isHidden = false
            textTrailingToBadgeConstraint?.isActive = false
            textTrailingToShortcutConstraint?.isActive = true
        } else {
            shortcutPillBox.isHidden = true
            textTrailingToShortcutConstraint?.isActive = false
            textTrailingToBadgeConstraint?.isActive = true
        }

        let kindLabel: String
        switch entry.kind {
        case .text:
            kindLabel = "Text"
            let config = NSImage.SymbolConfiguration(pointSize: 20, weight: .medium)
            iconView.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: "Text")?
                .withSymbolConfiguration(config)
            iconView.contentTintColor = .systemBlue

        case .image:
            kindLabel = "Image"
            if let url = entry.primaryMediaURL(mediaDirectory: mediaDirectory),
               let thumb = Self.cachedImageThumbnail(for: url) {
                iconView.contentTintColor = nil
                iconView.image = thumb
            } else {
                let config = NSImage.SymbolConfiguration(pointSize: 20, weight: .medium)
                iconView.image = NSImage(systemSymbolName: "photo", accessibilityDescription: "Image")?
                    .withSymbolConfiguration(config)
                iconView.contentTintColor = .systemTeal
            }

        case .video:
            kindLabel = "Video"
            let config = NSImage.SymbolConfiguration(pointSize: 20, weight: .medium)
            iconView.image = NSImage(systemSymbolName: "film", accessibilityDescription: "Video")?
                .withSymbolConfiguration(config)
            iconView.contentTintColor = .systemPurple

        case .file:
            kindLabel = entry.filePaths.count > 1 ? "\(entry.filePaths.count) Files" : "File"
            if let firstPath = entry.filePaths.first,
               FileManager.default.fileExists(atPath: firstPath) {
                iconView.contentTintColor = nil
                let fileIcon = NSWorkspace.shared.icon(forFile: firstPath)
                fileIcon.size = NSSize(width: 28, height: 28)
                iconView.image = fileIcon
            } else {
                let config = NSImage.SymbolConfiguration(pointSize: 20, weight: .medium)
                iconView.image = NSImage(systemSymbolName: "doc", accessibilityDescription: "File")?
                    .withSymbolConfiguration(config)
                iconView.contentTintColor = .secondaryLabelColor
            }
        }

        badgeLabel.stringValue = isSelected ? "Paste  ↩" : kindLabel
    }

    @MainActor
    private static func cachedImageThumbnail(for url: URL) -> NSImage? {
        let key = url.path as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        guard FileManager.default.fileExists(atPath: url.path),
              let full = NSImage(contentsOf: url) else {
            return nil
        }
        let boxSize = NSSize(width: 28, height: 28)
        let fit = ClipboardPreviewPanel.aspectFitSize(for: full.size, maxSize: boxSize)
        let thumb = NSImage(size: boxSize, flipped: false) { _ in
            let drawRect = NSRect(
                x: (boxSize.width - fit.width) / 2.0,
                y: (boxSize.height - fit.height) / 2.0,
                width: fit.width,
                height: fit.height
            )
            full.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        thumbnailCache.setObject(thumb, forKey: key)
        return thumb
    }

    private static func highlightedTitle(_ name: String, matchedIndices: [Int]) -> NSAttributedString {
        let baseFont = NSFont.systemFont(ofSize: 14, weight: .medium)
        let boldFont = NSFont.systemFont(ofSize: 14, weight: .bold)
        let attributed = NSMutableAttributedString(
            string: name,
            attributes: [
                .font: baseFont,
                .foregroundColor: NSColor.labelColor
            ]
        )

        guard !matchedIndices.isEmpty else { return attributed }
        let chars = Array(name)
        let matchSet = Set(matchedIndices)

        // Map Character indices to NSRange UTF-16 offsets safely.
        var utf16Offset = 0
        for (charIndex, ch) in chars.enumerated() {
            let len = ch.utf16.count
            if matchSet.contains(charIndex) {
                attributed.addAttributes(
                    [
                        .font: boldFont,
                        .foregroundColor: NSColor.controlAccentColor
                    ],
                    range: NSRange(location: utf16Offset, length: len)
                )
            }
            utf16Offset += len
        }
        return attributed
    }

    private static func compactPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

/// Custom row view for clean rounded selection highlight.
final class LauncherTableRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let insetRect = bounds.insetBy(dx: 8, dy: 2)
        let path = NSBezierPath(roundedRect: insetRect, xRadius: 8, yRadius: 8)
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        path.fill()
    }
}
