import Carbon
import CoreGraphics
import Foundation

/// Action returned by ``HyperKeyProcessor`` for an incoming keyboard event.
public enum HyperKeyAction: Equatable, Sendable {
    /// Swallow the event completely (e.g., Caps Lock / Hyper trigger press or release).
    case swallow
    /// Forward the event with its original flags untouched.
    case passThrough
    /// Forward the event with Hyper modifiers (`Control + Command + Option`) applied.
    case rewriteFlags(CGEventFlags)
}

/// Pure, testable state machine turning a dedicated trigger key (`F18`, remapped from physical
/// Caps Lock at the HID layer) into a system-wide Hyper modifier (`Control + Command + Option`)
/// while ensuring a quick tap-and-release produces no action at all.
public struct HyperKeyProcessor: Sendable {
    /// Virtual key code emitted by the HID Caps Lock -> F18 remap (`0x700000039` -> `0x70000006D`).
    public static let triggerKeyCode: UInt16 = UInt16(kVK_F18)

    /// Modifier flags injected while the Hyper key is held: Control + Command + Option (no Shift).
    public static let hyperFlags: CGEventFlags = [.maskControl, .maskCommand, .maskAlternate]

    public var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHyperHeld = false
            }
        }
    }

    public private(set) var isHyperHeld: Bool = false

    public init(isEnabled: Bool = true) {
        self.isEnabled = isEnabled
    }

    /// Resets held state (e.g., on sleep/wake or tap timeout) so modifiers never get stuck.
    public mutating func reset() {
        isHyperHeld = false
    }

    /// Processes a keyboard event (`keyDown`, `keyUp`, or `flagsChanged`) and returns
    /// whether it should be swallowed, passed through, or rewritten with Hyper modifiers.
    public mutating func process(
        type: CGEventType,
        keyCode: UInt16,
        flags: CGEventFlags
    ) -> HyperKeyAction {
        guard isEnabled else {
            return .passThrough
        }

        if keyCode == Self.triggerKeyCode {
            switch type {
            case .keyDown:
                isHyperHeld = true
                return .swallow
            case .keyUp:
                isHyperHeld = false
                return .swallow
            default:
                return .swallow
            }
        }

        guard isHyperHeld else {
            return .passThrough
        }

        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            var rewritten = flags.union(Self.hyperFlags)
            rewritten.remove(.maskAlphaShift)
            return .rewriteFlags(rewritten)
        default:
            return .passThrough
        }
    }
}
