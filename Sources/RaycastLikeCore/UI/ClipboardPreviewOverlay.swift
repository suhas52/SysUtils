import AVFoundation
import AVKit
import AppKit
import QuickLookThumbnailing

/// Modal preview overlay inside the launcher for inspecting clipboard entries:
/// - Images (`NSImageView`, both raw screenshots and path-referenced image files)
/// - Videos (`AVPlayerView` with inline playback controls)
/// - Text (full scrollable monospace viewer)
/// - Files/Folders (Quick Look thumbnail + full path listing)
@MainActor
public final class ClipboardPreviewOverlay: NSView {
    /// Maximum bounding box for image/video previews inside the fixed launcher panel.
    public static let maxMediaPreviewSize = NSSize(width: 580, height: 315)

    private let backdropView = NSView()
    private let cardView = NSVisualEffectView()
    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton(title: "Close (⎋)", target: nil, action: nil)

    private let contentHost = NSView()
    private let imageView = NSImageView()
    private let playerView = AVPlayerView()
    private let textScrollView = NSScrollView()
    private let textView = NSTextView()
    private let missingLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let pasteButton = NSButton(title: "Paste ↩", target: nil, action: nil)

    private var currentEntry: ClipboardEntry?
    private var onPaste: ((ClipboardEntry) -> Void)?
    private var onDismiss: (() -> Void)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Presents a live preview for `entry`.
    public func present(
        entry: ClipboardEntry,
        mediaDirectory: URL,
        onPaste: @escaping (ClipboardEntry) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        stopPlayback()
        currentEntry = entry
        self.onPaste = onPaste
        self.onDismiss = onDismiss

        headerTitleLabel.stringValue = entry.displayTitle
        metaLabel.stringValue = entry.displaySubtitle(mediaDirectory: mediaDirectory)

        imageView.isHidden = true
        playerView.isHidden = true
        textScrollView.isHidden = true
        missingLabel.isHidden = true

        switch entry.kind {
        case .text:
            textView.string = entry.textContent ?? ""
            textScrollView.isHidden = false

        case .image:
            if let url = entry.primaryMediaURL(mediaDirectory: mediaDirectory),
               let img = NSImage(contentsOf: url) {
                imageView.image = Self.scaledPreviewImage(img, maxSize: Self.maxMediaPreviewSize)
                imageView.isHidden = false
            } else {
                showMissingMessage(for: entry, mediaDirectory: mediaDirectory)
            }

        case .video:
            if let url = entry.primaryMediaURL(mediaDirectory: mediaDirectory),
               FileManager.default.fileExists(atPath: url.path) {
                let player = AVPlayer(url: url)
                playerView.player = player
                playerView.isHidden = false
                player.play()
            } else {
                showMissingMessage(for: entry, mediaDirectory: mediaDirectory)
            }

        case .file:
            if let url = entry.primaryMediaURL(mediaDirectory: mediaDirectory),
               FileManager.default.fileExists(atPath: url.path) {
                // Show icon immediately, then upgrade to Quick Look thumbnail asynchronously.
                imageView.image = NSWorkspace.shared.icon(forFile: url.path)
                imageView.isHidden = false
                loadQuickLookThumbnail(for: url, entryID: entry.id)
            } else {
                let paths = entry.filePaths.joined(separator: "\n")
                textView.string = paths.isEmpty ? "File unavailable" : paths
                textScrollView.isHidden = false
            }
        }

        isHidden = false
    }

    /// Stops any active media playback and hides the preview overlay.
    public func dismiss(notify: Bool = true) {
        guard !isHidden else { return }
        stopPlayback()
        imageView.image = nil
        isHidden = true
        currentEntry = nil
        let callback = onDismiss
        onDismiss = nil
        onPaste = nil
        if notify {
            callback?()
        }
    }

    private func stopPlayback() {
        playerView.player?.pause()
        playerView.player = nil
    }

    private func showMissingMessage(for entry: ClipboardEntry, mediaDirectory: URL) {
        let path = entry.primaryMediaURL(mediaDirectory: mediaDirectory)?.path ?? "unknown path"
        missingLabel.stringValue = "Preview unavailable — file not found:\n\(path)"
        missingLabel.isHidden = false
    }

    private func loadQuickLookThumbnail(for url: URL, entryID: Int64) {
        let scale = window?.backingScaleFactor ?? 2.0
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 360, height: 260),
            scale: scale,
            representationTypes: .all
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let rep else { return }
            let image = rep.nsImage
            Task { @MainActor [weak self] in
                guard let self, !self.isHidden, self.currentEntry?.id == entryID else { return }
                self.imageView.image = image
            }
        }
    }

    private func setupViews() {
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false

        backdropView.translatesAutoresizingMaskIntoConstraints = false
        backdropView.wantsLayer = true
        backdropView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
        addSubview(backdropView)

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.material = .popover
        cardView.blendingMode = .withinWindow
        cardView.state = .active
        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 12
        cardView.layer?.masksToBounds = true
        cardView.layer?.borderWidth = 1
        cardView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        addSubview(cardView)

        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headerTitleLabel.lineBreakMode = .byTruncatingMiddle

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.bezelStyle = .rounded
        closeButton.controlSize = .small
        closeButton.target = self
        closeButton.action = #selector(handleClose)

        let topDivider = makeDivider()
        let bottomDivider = makeDivider()

        contentHost.translatesAutoresizingMaskIntoConstraints = false

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyDown
        imageView.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        imageView.setContentCompressionResistancePriority(.init(1), for: .vertical)
        imageView.setContentHuggingPriority(.init(1), for: .horizontal)
        imageView.setContentHuggingPriority(.init(1), for: .vertical)

        playerView.translatesAutoresizingMaskIntoConstraints = false
        playerView.controlsStyle = .inline
        playerView.videoGravity = .resizeAspect
        playerView.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        playerView.setContentCompressionResistancePriority(.init(1), for: .vertical)
        playerView.setContentHuggingPriority(.init(1), for: .horizontal)
        playerView.setContentHuggingPriority(.init(1), for: .vertical)

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        textScrollView.translatesAutoresizingMaskIntoConstraints = false
        textScrollView.documentView = textView
        textScrollView.drawsBackground = false
        textScrollView.hasVerticalScroller = true
        textScrollView.autohidesScrollers = true
        textScrollView.borderType = .noBorder

        missingLabel.translatesAutoresizingMaskIntoConstraints = false
        missingLabel.font = .systemFont(ofSize: 12, weight: .medium)
        missingLabel.textColor = .secondaryLabelColor
        missingLabel.alignment = .center
        missingLabel.maximumNumberOfLines = 4

        contentHost.addSubview(imageView)
        contentHost.addSubview(playerView)
        contentHost.addSubview(textScrollView)
        contentHost.addSubview(missingLabel)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = .systemFont(ofSize: 11, weight: .regular)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingMiddle

        pasteButton.translatesAutoresizingMaskIntoConstraints = false
        pasteButton.bezelStyle = .rounded
        pasteButton.controlSize = .small
        pasteButton.keyEquivalent = "\r"
        pasteButton.target = self
        pasteButton.action = #selector(handlePaste)

        cardView.addSubview(headerTitleLabel)
        cardView.addSubview(closeButton)
        cardView.addSubview(topDivider)
        cardView.addSubview(contentHost)
        cardView.addSubview(bottomDivider)
        cardView.addSubview(metaLabel)
        cardView.addSubview(pasteButton)

        NSLayoutConstraint.activate([
            backdropView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdropView.topAnchor.constraint(equalTo: topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: bottomAnchor),

            cardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            cardView.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),

            headerTitleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 14),
            headerTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -10),
            headerTitleLabel.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 10),

            closeButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: headerTitleLabel.centerYAnchor),

            topDivider.topAnchor.constraint(equalTo: headerTitleLabel.bottomAnchor, constant: 10),
            topDivider.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            contentHost.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 8),
            contentHost.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 10),
            contentHost.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -10),
            contentHost.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor, constant: -8),

            imageView.centerXAnchor.constraint(equalTo: contentHost.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: contentHost.centerYAnchor),
            imageView.widthAnchor.constraint(lessThanOrEqualTo: contentHost.widthAnchor),
            imageView.heightAnchor.constraint(lessThanOrEqualTo: contentHost.heightAnchor),
            imageView.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maxMediaPreviewSize.width),
            imageView.heightAnchor.constraint(lessThanOrEqualToConstant: Self.maxMediaPreviewSize.height),

            playerView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            playerView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            playerView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),

            textScrollView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            textScrollView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            textScrollView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            textScrollView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor),

            missingLabel.centerXAnchor.constraint(equalTo: contentHost.centerXAnchor),
            missingLabel.centerYAnchor.constraint(equalTo: contentHost.centerYAnchor),
            missingLabel.leadingAnchor.constraint(greaterThanOrEqualTo: contentHost.leadingAnchor, constant: 16),
            missingLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentHost.trailingAnchor, constant: -16),

            bottomDivider.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: pasteButton.topAnchor, constant: -8),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            metaLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 14),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: pasteButton.leadingAnchor, constant: -10),
            metaLabel.centerYAnchor.constraint(equalTo: pasteButton.centerYAnchor),

            pasteButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
            pasteButton.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -8)
        ])
    }

    /// Computes an aspect-preserving target size capped at `maxSize` without upscaling small images.
    public nonisolated static func aspectFitSize(for original: NSSize, maxSize: NSSize) -> NSSize {
        guard original.width > 0, original.height > 0, maxSize.width > 0, maxSize.height > 0 else {
            return maxSize
        }
        let scale = min(1.0, min(maxSize.width / original.width, maxSize.height / original.height))
        return NSSize(
            width: max(1, floor(original.width * scale)),
            height: max(1, floor(original.height * scale))
        )
    }

    private static func scaledPreviewImage(_ image: NSImage, maxSize: NSSize) -> NSImage {
        let targetSize = aspectFitSize(for: image.size, maxSize: maxSize)
        if targetSize == image.size {
            return image
        }
        let scaled = NSImage(size: targetSize, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        return scaled
    }

    private func makeDivider() -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.3).cgColor
        return line
    }

    @objc private func handleClose() {
        dismiss(notify: true)
    }

    @objc private func handlePaste() {
        guard let entry = currentEntry, let paste = onPaste else { return }
        dismiss(notify: false)
        paste(entry)
    }
}
