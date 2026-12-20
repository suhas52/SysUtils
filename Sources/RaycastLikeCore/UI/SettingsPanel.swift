import AppKit

/// Dedicated floating frosted-glass Settings panel accessible from the menu bar
/// or via `Cmd + ,` inside the App Launcher.
@MainActor
public final class SettingsPanel: NSPanel {
    public nonisolated static let defaultSize = NSSize(width: 600, height: 660)

    public var onPerformKeyEquivalent: ((NSEvent) -> Bool)?
    public var onDidBecomeKey: (() -> Void)?

    public init(contentRect: NSRect = NSRect(origin: .zero, size: SettingsPanel.defaultSize)) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        minSize = Self.defaultSize
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func becomeKey() {
        super.becomeKey()
        onDidBecomeKey?()
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onPerformKeyEquivalent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }
}
