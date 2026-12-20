import AppKit
import Carbon

/// Centered modal overlay inside the launcher panel for recording or clearing a global shortcut
/// for a single application.
@MainActor
public final class ShortcutRecorderOverlay: NSView {
    private let backdropView = NSView()
    private let cardView = NSVisualEffectView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let keyPillBox = NSView()
    private let keyPillLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let clearButton = NSButton(title: "Remove Shortcut", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel (⎋)", target: nil, action: nil)

    private var targetApp: AppEntry?
    private nonisolated(unsafe) var localEventMonitor: Any?
    private var onSave: ((AppEntry, HotkeySpec) -> Void)?
    private var onClear: ((AppEntry) -> Void)?
    private var onCancel: (() -> Void)?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    /// Presents the shortcut recorder for `app` and begins capturing keyboard events.
    public func present(
        for app: AppEntry,
        icon: NSImage,
        existingShortcut: HotkeySpec?,
        onSave: @escaping (AppEntry, HotkeySpec) -> Void,
        onClear: @escaping (AppEntry) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.targetApp = app
        self.onSave = onSave
        self.onClear = onClear
        self.onCancel = onCancel

        iconView.image = icon
        titleLabel.stringValue = "Shortcut for \(app.name)"
        keyPillLabel.stringValue = existingShortcut?.displayString ?? "Press shortcut keys…"
        keyPillLabel.textColor = existingShortcut == nil ? .secondaryLabelColor : .labelColor
        statusLabel.stringValue = "Include ⌘, ⌥, or ⌃ (e.g. ⌥T or ⌘⇧S). Press ⎋ to cancel."
        statusLabel.textColor = .secondaryLabelColor
        clearButton.isHidden = (existingShortcut == nil)

        isHidden = false
        installMonitor()
    }

    /// Closes the recorder overlay and removes its local keyboard monitor.
    public func dismiss() {
        removeMonitor()
        isHidden = true
        targetApp = nil
        onSave = nil
        onClear = nil
        onCancel = nil
    }

    private func setupViews() {
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false

        backdropView.translatesAutoresizingMaskIntoConstraints = false
        backdropView.wantsLayer = true
        backdropView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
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

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail

        keyPillBox.translatesAutoresizingMaskIntoConstraints = false
        keyPillBox.wantsLayer = true
        keyPillBox.layer?.cornerRadius = 8
        keyPillBox.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.55).cgColor
        keyPillBox.layer?.borderWidth = 1
        keyPillBox.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.65).cgColor

        keyPillLabel.translatesAutoresizingMaskIntoConstraints = false
        keyPillLabel.font = .monospacedSystemFont(ofSize: 20, weight: .semibold)
        keyPillLabel.alignment = .center
        keyPillBox.addSubview(keyPillLabel)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 11, weight: .regular)
        statusLabel.alignment = .center
        statusLabel.maximumNumberOfLines = 2

        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.bezelStyle = .rounded
        clearButton.controlSize = .small
        clearButton.target = self
        clearButton.action = #selector(handleClear)

        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .small
        cancelButton.target = self
        cancelButton.action = #selector(handleCancel)

        let buttonStack = NSStackView(views: [clearButton, cancelButton])
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.orientation = .horizontal
        buttonStack.spacing = 10

        cardView.addSubview(iconView)
        cardView.addSubview(titleLabel)
        cardView.addSubview(keyPillBox)
        cardView.addSubview(statusLabel)
        cardView.addSubview(buttonStack)

        NSLayoutConstraint.activate([
            backdropView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdropView.topAnchor.constraint(equalTo: topAnchor),
            backdropView.bottomAnchor.constraint(equalTo: bottomAnchor),

            cardView.centerXAnchor.constraint(equalTo: centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: centerYAnchor),
            cardView.widthAnchor.constraint(equalToConstant: 360),

            iconView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 18),
            iconView.centerXAnchor.constraint(equalTo: cardView.centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 34),
            iconView.heightAnchor.constraint(equalToConstant: 34),

            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 8),
            titleLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 18),
            titleLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -18),

            keyPillBox.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 14),
            keyPillBox.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 24),
            keyPillBox.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -24),
            keyPillBox.heightAnchor.constraint(equalToConstant: 44),

            keyPillLabel.leadingAnchor.constraint(equalTo: keyPillBox.leadingAnchor, constant: 10),
            keyPillLabel.trailingAnchor.constraint(equalTo: keyPillBox.trailingAnchor, constant: -10),
            keyPillLabel.centerYAnchor.constraint(equalTo: keyPillBox.centerYAnchor),

            statusLabel.topAnchor.constraint(equalTo: keyPillBox.bottomAnchor, constant: 10),
            statusLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 18),
            statusLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -18),

            buttonStack.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 14),
            buttonStack.centerXAnchor.constraint(equalTo: cardView.centerXAnchor),
            buttonStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -16)
        ])
    }

    private func installMonitor() {
        removeMonitor()
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, !self.isHidden else { return event }
            return self.handleKeyEvent(event) ? nil : event
        }
    }

    private func removeMonitor() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard let app = targetApp else { return false }

        if event.type == .flagsChanged {
            let mods = HotkeyModifiers(nsFlags: event.modifierFlags)
            if !mods.isEmpty {
                keyPillLabel.stringValue = "\(mods.displaySymbols)…"
                keyPillLabel.textColor = .controlAccentColor
            } else {
                keyPillLabel.stringValue = "Press shortcut keys…"
                keyPillLabel.textColor = .secondaryLabelColor
            }
            return true
        }

        let mods = HotkeyModifiers(nsFlags: event.modifierFlags)

        // Plain Esc cancels recording.
        if event.keyCode == UInt16(kVK_Escape) && mods.isEmpty {
            let cancel = onCancel
            dismiss()
            cancel?()
            return true
        }

        // Plain Delete/Backspace clears an existing shortcut.
        if (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)) && mods.isEmpty {
            let clear = onClear
            dismiss()
            clear?(app)
            return true
        }

        let candidate = HotkeySpec(keyCode: event.keyCode, modifiers: mods)
        if let validationError = candidate.validateForAppBinding() {
            statusLabel.stringValue = validationError
            statusLabel.textColor = .systemOrange
            return true
        }

        let save = onSave
        dismiss()
        save?(app, candidate)
        return true
    }

    @objc private func handleClear() {
        guard let app = targetApp else { return }
        let clear = onClear
        dismiss()
        clear?(app)
    }

    @objc private func handleCancel() {
        let cancel = onCancel
        dismiss()
        cancel?()
    }
}
