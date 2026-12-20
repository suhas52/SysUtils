import CoreGraphics
import Foundation

/// Pure geometry and action helpers mirroring the Hammerspoon `mouse_actions` and
/// `reverse_mouse_scroll` scripts.
public enum MouseActionsLogic: Sendable {
    public static let notchWidth: CGFloat = 176
    public static let notchHeight: CGFloat = 30
    public static let notchCooldown: TimeInterval = 0.01
    public static let doubleClickWindow: TimeInterval = 0.20

    /// Returns whether `cursorLocation` (CoreGraphics top-left coordinates) lies inside the
    /// centered `176×30`pt notch region at the top of `displayBounds`.
    public static func isUnderNotch(cursorLocation: CGPoint, displayBounds: CGRect) -> Bool {
        let centerX = displayBounds.midX
        return abs(cursorLocation.x - centerX) <= (notchWidth / 2.0)
            && cursorLocation.y >= displayBounds.minY
            && cursorLocation.y <= displayBounds.minY + notchHeight
    }

    /// Reverses discrete mouse wheel deltas while passing continuous trackpad scroll events untouched.
    public static func reversedMouseScrollDeltas(
        deltaY: Int64,
        deltaX: Int64,
        isContinuous: Int64
    ) -> (deltaY: Int64, deltaX: Int64)? {
        guard isContinuous != 1 else { return nil }
        return (-deltaY, -deltaX)
    }
}
