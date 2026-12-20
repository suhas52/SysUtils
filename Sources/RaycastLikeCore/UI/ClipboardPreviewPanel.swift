import AVFoundation
import AVKit
import AppKit
import Carbon
import QuickLookThumbnailing

/// Dedicated floating preview window that resizes form-fittingly to match the aspect ratio
/// and scale of the previewed clipboard item (image, video, text, or file/folder) while
/// keeping the main launcher/clipboard window at its fixed size.
@MainActor
public final class ClipboardPreviewPanel: NSPanel {
    public nonisolated static let chromeWidthPadding: CGFloat = 16
    public nonisolated static let chromeHeight: CGFloat = 94
    public nonisolated static let minWindowSize = NSSize(width: 380, height: 260)
    public nonisolated static let defaultTextWindowSize = NSSize(width: 760, height: 540)
    public nonisolated static let defaultFileWindowSize = NSSize(width: 560, height: 540)

    public var onDismissed: (() -> Void)?
    public var onResignKeyToExternalApp: (() -> Void)?

    private let visualEffectView = NSVisualEffectView()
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
    private var videoLoadTask: Task<Void, Never>?

    public init() {
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.defaultTextWindowSize),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false

        setupViews()
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func resignKey() {
        super.resignKey()
        onResignKeyToExternalApp?()
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let pressed = HotkeySpec(
            keyCode: event.keyCode,
            modifiers: HotkeyModifiers(nsFlags: event.modifierFlags)
        )
        if pressed == HotkeySpec.togglePreview {
            dismiss(notify: true)
            return true
        }
        if event.keyCode == UInt16(kVK_Escape) && pressed.modifiers.isEmpty {
            dismiss(notify: true)
            return true
        }
        if (event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter))
            && pressed.modifiers.isEmpty {
            pastePreviewButtonTapped()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func cancelOperation(_ sender: Any?) {
        dismiss(notify: true)
    }

    // MARK: - Presentation

    /// Populates the preview window for `entry`, sizes it form-fittingly on `screen`, and shows it.
    public func present(
        entry: ClipboardEntry,
        mediaDirectory: URL,
        onScreen screen: NSScreen?,
        onPaste: @escaping (ClipboardEntry) -> Void,
        onDismissed: @escaping () -> Void
    ) {
        stopPlayback()
        videoLoadTask?.cancel()
        videoLoadTask = nil

        self.currentEntry = entry
        self.onPaste = onPaste
        self.onDismissed = onDismissed

        headerTitleLabel.stringValue = entry.displayTitle
        metaLabel.stringValue = entry.displaySubtitle(mediaDirectory: mediaDirectory)

        imageView.isHidden = true
        imageView.image = nil
        playerView.isHidden = true
        textScrollView.isHidden = true
        missingLabel.isHidden = true

        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var targetWindowSize = Self.defaultTextWindowSize

        switch entry.kind {
        case .text:
            let text = entry.textContent ?? ""
            textView.string = text
            textScrollView.isHidden = false
            targetWindowSize = Self.textWindowSize(for: text, visibleScreenFrame: visibleFrame)

        case .image:
            if let url = entry.primaryMediaURL(mediaDirectory: mediaDirectory),
               let img = NSImage(contentsOf: url) {
                let pixelDims = Self.bestDisplayPixelSize(for: img)
                let windowSize = Self.mediaWindowSize(
                    forContentSize: pixelDims,
                    visibleScreenFrame: visibleFrame
                )
                targetWindowSize = windowSize
                let maxContent = NSSize(
                    width: max(1, windowSize.width - Self.chromeWidthPadding),
                    height: max(1, windowSize.height - Self.chromeHeight)
                )
                imageView.image = Self.scaledPreviewImage(img, maxSize: maxContent)
                imageView.isHidden = false
            } else {
                showMissingMessage(for: entry, mediaDirectory: mediaDirectory)
                targetWindowSize = Self.minWindowSize
            }

        case .video:
            if let url = entry.primaryMediaURL(mediaDirectory: mediaDirectory),
               FileManager.default.fileExists(atPath: url.path) {
                // Start with a spacious 16:9 size, then refine to the video's exact natural aspect ratio.
                targetWindowSize = Self.mediaWindowSize(
                    forContentSize: NSSize(width: 1600, height: 900),
                    visibleScreenFrame: visibleFrame
                )
                let player = AVPlayer(url: url)
                playerView.player = player
                playerView.isHidden = false
                player.play()
                resizeForVideoAspectRatio(url: url, entryID: entry.id, visibleFrame: visibleFrame)
            } else {
                showMissingMessage(for: entry, mediaDirectory: mediaDirectory)
                targetWindowSize = Self.minWindowSize
            }

        case .file:
            if let url = entry.primaryMediaURL(mediaDirectory: mediaDirectory),
               FileManager.default.fileExists(atPath: url.path) {
                targetWindowSize = Self.defaultFileWindowSize
                imageView.image = NSWorkspace.shared.icon(forFile: url.path)
                imageView.isHidden = false
                loadQuickLookThumbnail(for: url, entryID: entry.id, visibleFrame: visibleFrame)
            } else {
                let paths = entry.filePaths.joined(separator: "\n")
                textView.string = paths.isEmpty ? "File unavailable" : paths
                textScrollView.isHidden = false
                targetWindowSize = Self.textWindowSize(for: paths, visibleScreenFrame: visibleFrame)
            }
        }

        positionCentered(size: targetWindowSize, in: visibleFrame)
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(self)
    }

    /// Stops playback, clears image buffers, and hides the preview window.
    public func dismiss(notify: Bool = true) {
        videoLoadTask?.cancel()
        videoLoadTask = nil
        stopPlayback()
        imageView.image = nil

        let wasVisible = isVisible
        if wasVisible {
            orderOut(nil)
        }
        currentEntry = nil
        onPaste = nil

        let callback = onDismissed
        onDismissed = nil
        if notify && wasVisible {
            callback?()
        }
    }

    // MARK: - Form-Fitting Layout Calculations

    /// Computes a form-fitting window size whose inner media area matches `contentSize`'s
    /// aspect ratio up to ~78% of `visibleScreenFrame` (capped at `1120 × 840`).
    public nonisolated static func mediaWindowSize(
        forContentSize contentSize: NSSize,
        visibleScreenFrame: NSRect
    ) -> NSSize {
        let maxWindowWidth = min(floor(visibleScreenFrame.width * 0.78), 1120)
        let maxWindowHeight = min(floor(visibleScreenFrame.height * 0.82), 840)

        let maxContentBox = NSSize(
            width: max(minWindowSize.width - chromeWidthPadding, maxWindowWidth - chromeWidthPadding),
            height: max(minWindowSize.height - chromeHeight, maxWindowHeight - chromeHeight)
        )

        let fittedContent = aspectFitSize(for: contentSize, maxSize: maxContentBox)
        return NSSize(
            width: max(minWindowSize.width, fittedContent.width + chromeWidthPadding),
            height: max(minWindowSize.height, fittedContent.height + chromeHeight)
        )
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

    private nonisolated static func textWindowSize(for text: String, visibleScreenFrame: NSRect) -> NSSize {
        let lineCount = max(1, text.components(separatedBy: .newlines).count)
        let maxLineLen = text.components(separatedBy: .newlines).map(\.count).max() ?? 0

        let desiredWidth = min(max(520, CGFloat(maxLineLen) * 7.8 + 60), min(visibleScreenFrame.width * 0.72, 920))
        let desiredHeight = min(max(280, CGFloat(lineCount) * 18.0 + chromeHeight + 36), min(visibleScreenFrame.height * 0.76, 720))
        return NSSize(width: floor(desiredWidth), height: floor(desiredHeight))
    }

    private static func bestDisplayPixelSize(for image: NSImage) -> NSSize {
        if let rep = image.representations.max(by: { ($0.pixelsWide * $0.pixelsHigh) < ($1.pixelsWide * $1.pixelsHigh) }),
           rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        return image.size
    }

    private static func scaledPreviewImage(_ image: NSImage, maxSize: NSSize) -> NSImage {
        let targetSize = aspectFitSize(for: bestDisplayPixelSize(for: image), maxSize: maxSize)
        return NSImage(size: targetSize, flipped: false) { rect in
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
    }

    private func positionCentered(size: NSSize, in visibleFrame: NSRect) {
        setContentSize(size)
        let x = visibleFrame.midX - (size.width / 2.0)
        let y = visibleFrame.midY - (size.height / 2.0)
        setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    // MARK: - Async Video & Quick Look Sizing

    private func resizeForVideoAspectRatio(url: URL, entryID: Int64, visibleFrame: NSRect) {
        videoLoadTask = Task { [weak self] in
            let asset = AVURLAsset(url: url)
            guard let tracks = try? await asset.loadTracks(withMediaType: .video),
                  let track = tracks.first,
                  let naturalSize = try? await track.load(.naturalSize),
                  let preferredTransform = try? await track.load(.preferredTransform),
                  !Task.isCancelled else {
                return
            }

            let transformed = naturalSize.applying(preferredTransform)
            let displaySize = NSSize(width: abs(transformed.width), height: abs(transformed.height))
            guard displaySize.width > 0, displaySize.height > 0 else { return }

            await MainActor.run { [weak self] in
                guard let self, self.isVisible, self.currentEntry?.id == entryID else { return }
                let fittedWindow = Self.mediaWindowSize(forContentSize: displaySize, visibleScreenFrame: visibleFrame)
                self.positionCentered(size: fittedWindow, in: visibleFrame)
            }
        }
    }

    private func loadQuickLookThumbnail(for url: URL, entryID: Int64, visibleFrame: NSRect) {
        let scale = backingScaleFactor
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 680, height: 680),
            scale: scale,
            representationTypes: .all
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let rep else { return }
            let image = rep.nsImage
            Task { @MainActor [weak self] in
                guard let self, self.isVisible, self.currentEntry?.id == entryID else { return }
                let windowSize = Self.mediaWindowSize(forContentSize: image.size, visibleScreenFrame: visibleFrame)
                self.positionCentered(size: windowSize, in: visibleFrame)
                self.imageView.image = image
            }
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

    // MARK: - View Hierarchy

    private func setupViews() {
        visualEffectView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = 14
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.layer?.borderWidth = 1
        visualEffectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

        let root = NSView()
        root.addSubview(visualEffectView)
        contentView = root

        NSLayoutConstraint.activate([
            visualEffectView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            visualEffectView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            visualEffectView.topAnchor.constraint(equalTo: root.topAnchor),
            visualEffectView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        headerTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headerTitleLabel.textColor = .labelColor
        headerTitleLabel.lineBreakMode = .byTruncatingMiddle

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.bezelStyle = .rounded
        closeButton.controlSize = .small
        closeButton.target = self
        closeButton.action = #selector(closePreviewButtonTapped)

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
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 10, height: 10)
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
        pasteButton.action = #selector(pastePreviewButtonTapped)

        visualEffectView.addSubview(headerTitleLabel)
        visualEffectView.addSubview(closeButton)
        visualEffectView.addSubview(topDivider)
        visualEffectView.addSubview(contentHost)
        visualEffectView.addSubview(bottomDivider)
        visualEffectView.addSubview(metaLabel)
        visualEffectView.addSubview(pasteButton)

        NSLayoutConstraint.activate([
            headerTitleLabel.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor, constant: 14),
            headerTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -10),
            headerTitleLabel.topAnchor.constraint(equalTo: visualEffectView.topAnchor, constant: 11),

            closeButton.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor, constant: -12),
            closeButton.centerYAnchor.constraint(equalTo: headerTitleLabel.centerYAnchor),

            topDivider.topAnchor.constraint(equalTo: headerTitleLabel.bottomAnchor, constant: 10),
            topDivider.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            topDivider.heightAnchor.constraint(equalToConstant: 1),

            contentHost.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 6),
            contentHost.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor, constant: 8),
            contentHost.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor, constant: -8),
            contentHost.bottomAnchor.constraint(equalTo: bottomDivider.topAnchor, constant: -6),

            imageView.centerXAnchor.constraint(equalTo: contentHost.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: contentHost.centerYAnchor),
            imageView.widthAnchor.constraint(lessThanOrEqualTo: contentHost.widthAnchor),
            imageView.heightAnchor.constraint(lessThanOrEqualTo: contentHost.heightAnchor),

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

            bottomDivider.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            bottomDivider.bottomAnchor.constraint(equalTo: pasteButton.topAnchor, constant: -9),
            bottomDivider.heightAnchor.constraint(equalToConstant: 1),

            metaLabel.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor, constant: 14),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: pasteButton.leadingAnchor, constant: -10),
            metaLabel.centerYAnchor.constraint(equalTo: pasteButton.centerYAnchor),

            pasteButton.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor, constant: -12),
            pasteButton.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor, constant: -9)
        ])
    }

    private func makeDivider() -> NSView {
        let line = NSView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.3).cgColor
        return line
    }

    @objc private func closePreviewButtonTapped() {
        dismiss(notify: true)
    }

    @objc private func pastePreviewButtonTapped() {
        guard let entry = currentEntry, let paste = onPaste else { return }
        dismiss(notify: false)
        paste(entry)
    }
}
