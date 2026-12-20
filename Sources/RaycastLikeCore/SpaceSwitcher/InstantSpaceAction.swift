import Carbon
import Foundation

/// Actions triggered by `Ctrl + Opt + Cmd` (or Hyper Key) + `J / K / 1..0`
/// for instant, animation-free Space switching.
public enum InstantSpaceAction: Sendable, Equatable {
    case next
    case previous
    case space(Int) // 0-based index (0...9 for keys 1...0)

    /// Matches `⌃⌥⌘ + J` (next), `⌃⌥⌘ + K` (previous), or `⌃⌥⌘ + 1..0` (space 0...9).
    public static func from(spec: HotkeySpec) -> InstantSpaceAction? {
        let hyperModifiers: HotkeyModifiers = [.control, .option, .command]
        guard spec.modifiers == hyperModifiers else { return nil }

        switch Int(spec.keyCode) {
        case kVK_ANSI_J:
            return .next
        case kVK_ANSI_K:
            return .previous
        case kVK_ANSI_1:
            return .space(0)
        case kVK_ANSI_2:
            return .space(1)
        case kVK_ANSI_3:
            return .space(2)
        case kVK_ANSI_4:
            return .space(3)
        case kVK_ANSI_5:
            return .space(4)
        case kVK_ANSI_6:
            return .space(5)
        case kVK_ANSI_7:
            return .space(6)
        case kVK_ANSI_8:
            return .space(7)
        case kVK_ANSI_9:
            return .space(8)
        case kVK_ANSI_0:
            return .space(9)
        default:
            return nil
        }
    }
}
