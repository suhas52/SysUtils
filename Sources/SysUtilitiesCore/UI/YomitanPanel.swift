import AppKit
import Carbon

/// Dedicated floating frosted-glass panel hosting the pure Swift Yomitan entry viewer
/// and dictionary manager. Stays visible across clicks (including modal file-open sheets)
/// until dismissed via Escape or the close button.
@MainActor
public final class YomitanPanel: NSPanel {
    public nonisolated static let defaultSize = NSSize(width: 860, height: 600)

    public var onPerformKeyEquivalent: ((NSEvent) -> Bool)?

    public init(contentRect: NSRect = NSRect(origin: .zero, size: YomitanPanel.defaultSize)) {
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
