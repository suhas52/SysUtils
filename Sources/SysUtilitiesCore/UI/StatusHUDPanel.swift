import AppKit

/// Compact, non-activating floating HUD pill used to display brief green/red feedback
/// after global actions such as Screen OCR without stealing keyboard focus.
@MainActor
public final class StatusHUDPanel: NSPanel {
    public enum Style {
        case success
        case failure
    }

    private let pillView = NSVisualEffectView()
    private let tintLayerView = NSView()
    private let iconView = NSImageView()
    private let messageLabel = NSTextField(labelWithString: "")
    private var dismissWorkItem: DispatchWorkItem?

    public init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 38),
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
        ignoresMouseEvents = true
        hidesOnDeactivate = false

        setupViews()
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    /// Displays `message` in a compact green or red pill on the active screen for `duration` seconds.
    public func show(message: String, style: Style, duration: TimeInterval = 1.8) {
        dismissWorkItem?.cancel()

        let accent: NSColor
        let symbolName: String
        switch style {
        case .success:
            accent = .systemGreen
            symbolName = "checkmark.circle.fill"
        case .failure:
            accent = .systemRed
            symbolName = "xmark.circle.fill"
        }

        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: message)?
            .withSymbolConfiguration(config)
        iconView.contentTintColor = accent
        messageLabel.stringValue = message

        tintLayerView.layer?.backgroundColor = accent.withAlphaComponent(0.18).cgColor
        pillView.layer?.borderColor = accent.withAlphaComponent(0.65).cgColor

        let textWidth = messageLabel.intrinsicContentSize.width
        let width = min(max(180, ceil(textWidth) + 56), 460)
        let size = NSSize(width: width, height: 38)
        positionOnActiveScreen(size: size)

        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            animator().alphaValue = 1
        }

        let work = DispatchWorkItem { [weak self] in
            self?.fadeOutAndHide()
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func fadeOutAndHide() {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alphaValue == 0 else { return }
                self.orderOut(nil)
            }
        })
    }

    private func positionOnActiveScreen(size: NSSize) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return }

        let visible = screen.visibleFrame
        setContentSize(size)
        let x = visible.midX - (size.width / 2.0)
        let y = visible.minY + 64
        setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    private func setupViews() {
        pillView.translatesAutoresizingMaskIntoConstraints = false
        pillView.material = .hudWindow
        pillView.blendingMode = .behindWindow
        pillView.state = .active
        pillView.wantsLayer = true
        pillView.layer?.cornerRadius = 19
        pillView.layer?.masksToBounds = true
        pillView.layer?.borderWidth = 1

        tintLayerView.translatesAutoresizingMaskIntoConstraints = false
        tintLayerView.wantsLayer = true

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        messageLabel.textColor = .labelColor
        messageLabel.lineBreakMode = .byTruncatingTail

        let root = NSView()
        root.addSubview(pillView)
        pillView.addSubview(tintLayerView)
        pillView.addSubview(iconView)
        pillView.addSubview(messageLabel)
        contentView = root

        NSLayoutConstraint.activate([
            pillView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            pillView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pillView.topAnchor.constraint(equalTo: root.topAnchor),
            pillView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            tintLayerView.leadingAnchor.constraint(equalTo: pillView.leadingAnchor),
            tintLayerView.trailingAnchor.constraint(equalTo: pillView.trailingAnchor),
            tintLayerView.topAnchor.constraint(equalTo: pillView.topAnchor),
            tintLayerView.bottomAnchor.constraint(equalTo: pillView.bottomAnchor),

            iconView.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 13),
            iconView.centerYAnchor.constraint(equalTo: pillView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 17),
            iconView.heightAnchor.constraint(equalToConstant: 17),

            messageLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            messageLabel.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -14),
            messageLabel.centerYAnchor.constraint(equalTo: pillView.centerYAnchor)
        ])
    }
}
