import AppKit

/// Floating spotlight-style panel configured to steal focus on open across all Spaces
/// and keep keyboard focus inside its search input.
public final class LauncherPanel: NSPanel {
    /// Fixed canonical dimensions of the launcher panel across all modes and overlays.
    public static let defaultSize = NSSize(width: 680, height: 470)

    public var onResignKey: (() -> Void)?
    public var onPerformKeyEquivalent: ((NSEvent) -> Bool)?

    public init(contentRect: NSRect = NSRect(origin: .zero, size: LauncherPanel.defaultSize)) {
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
        maxSize = Self.defaultSize
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onPerformKeyEquivalent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
