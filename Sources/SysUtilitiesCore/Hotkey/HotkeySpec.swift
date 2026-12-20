import AppKit
import Carbon
import CoreGraphics
import Foundation

/// Canonical modifier bitmask shared across `CGEventTap` matching, `NSEvent` shortcut recording,
/// SQLite persistence, and UI formatting.
public struct HotkeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let control = HotkeyModifiers(rawValue: 1 << 0)
    public static let option  = HotkeyModifiers(rawValue: 1 << 1)
    public static let shift   = HotkeyModifiers(rawValue: 1 << 2)
    public static let command = HotkeyModifiers(rawValue: 1 << 3)

    /// Converts `NSEvent.ModifierFlags` into normalized `HotkeyModifiers`.
    public init(nsFlags: NSEvent.ModifierFlags) {
        var result: HotkeyModifiers = []
        if nsFlags.contains(.control) { result.insert(.control) }
        if nsFlags.contains(.option)  { result.insert(.option) }
        if nsFlags.contains(.shift)   { result.insert(.shift) }
        if nsFlags.contains(.command) { result.insert(.command) }
        self = result
    }

    /// Converts `CGEventFlags` into normalized `HotkeyModifiers`.
    public init(cgFlags: CGEventFlags) {
        var result: HotkeyModifiers = []
        if cgFlags.contains(.maskControl)   { result.insert(.control) }
        if cgFlags.contains(.maskAlternate) { result.insert(.option) }
        if cgFlags.contains(.maskShift)     { result.insert(.shift) }
        if cgFlags.contains(.maskCommand)   { result.insert(.command) }
        self = result
    }

    /// Whether at least one primary command/control/option modifier is present.
    /// Requiring more than bare `Shift` prevents global shortcuts from hijacking uppercase typing.
    public var hasPrimaryModifier: Bool {
        contains(.command) || contains(.option) || contains(.control)
    }

    /// Canonical macOS symbol order: `⌃⌥⇧⌘`.
    public var displaySymbols: String {
        var out = ""
        if contains(.control) { out += "⌃" }
        if contains(.option)  { out += "⌥" }
        if contains(.shift)   { out += "⇧" }
        if contains(.command) { out += "⌘" }
        return out
    }
}

/// Immutable keyboard shortcut specification (`keyCode` + `modifiers`) with validation and display formatting.
public struct HotkeySpec: Sendable, Hashable {
    public let keyCode: UInt16
    public let modifiers: HotkeyModifiers

    /// Reserved global shortcut for opening/toggling the launcher itself (`Cmd + Space`).
    public static let launcherToggle = HotkeySpec(keyCode: UInt16(kVK_Space), modifiers: .command)

    /// Reserved global shortcut for switching windows (`Cmd + Tab`).
    public static let windowSwitcher = HotkeySpec(keyCode: UInt16(kVK_Tab), modifiers: .command)

    /// Reserved global shortcut for reverse window switching (`Cmd + Shift + Tab`).
    public static let windowSwitcherBackward = HotkeySpec(keyCode: UInt16(kVK_Tab), modifiers: [.command, .shift])

    /// Default shortcut seeded for Clipboard History (`Option + V`; editable via `Cmd + K`).
    public static let defaultClipboardHistory = HotkeySpec(keyCode: UInt16(kVK_ANSI_V), modifiers: .option)

    /// Default shortcut seeded for OCR Screen Region (`Cmd + Shift + T`; editable via `Cmd + K`).
    public static let defaultOcrRegion = HotkeySpec(keyCode: UInt16(kVK_ANSI_T), modifiers: [.command, .shift])

    /// Default shortcut seeded for OCR + Yomitan Lookup (`Cmd + Shift + D`; editable via `Cmd + K`).
    public static let defaultOcrYomitan = HotkeySpec(keyCode: UInt16(kVK_ANSI_D), modifiers: [.command, .shift])

    /// Reserved shortcut inside the launcher for opening the Actions menu (`Cmd + K`).
    public static let openActionsMenu = HotkeySpec(keyCode: UInt16(kVK_ANSI_K), modifiers: .command)

    /// Reserved shortcut inside the launcher for opening Settings (`Cmd + ,`).
    public static let openSettings = HotkeySpec(keyCode: UInt16(kVK_ANSI_Comma), modifiers: .command)

    /// Shortcut inside Clipboard History to preview the selected entry (`Cmd + Y`).
    public static let togglePreview = HotkeySpec(keyCode: UInt16(kVK_ANSI_Y), modifiers: .command)

    /// Shortcut inside Clipboard History to pin/unpin the selected entry (`Cmd + P`).
    public static let togglePin = HotkeySpec(keyCode: UInt16(kVK_ANSI_P), modifiers: .command)

    public init(keyCode: UInt16, modifiers: HotkeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Human-readable symbol string (e.g. `"⌥T"`, `"⌘⇧S"`).
    public var displayString: String {
        modifiers.displaySymbols + Self.keyDisplayName(for: keyCode)
    }

    /// Validates whether this shortcut can safely be bound as an application global shortcut.
    public func validateForAppBinding() -> String? {
        guard modifiers.hasPrimaryModifier else {
            return "Include ⌘, ⌥, or ⌃ in the shortcut"
        }
        guard !Self.isPureModifierKeyCode(keyCode) else {
            return "Press a non-modifier key with your modifiers"
        }
        if self == Self.launcherToggle {
            return "⌘Space is reserved for opening SysUtilities"
        }
        if self == Self.windowSwitcher || self == Self.windowSwitcherBackward {
            return "⌘Tab is reserved for the window switcher"
        }
        return nil
    }

    /// Returns `true` for standalone modifier keyCodes (Shift, Command, Option, Control, Fn, Caps Lock).
    public static func isPureModifierKeyCode(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_Command, kVK_RightCommand,
             kVK_Shift, kVK_RightShift,
             kVK_Option, kVK_RightOption,
             kVK_Control, kVK_RightControl,
             kVK_CapsLock, kVK_Function:
            return true
        default:
            return false
        }
    }

    /// Maps a macOS virtual key code to a concise display label.
    public static func keyDisplayName(for keyCode: UInt16) -> String {
        if let mapped = keyLabels[Int(keyCode)] {
            return mapped
        }
        return "Key\(keyCode)"
    }

    private static let keyLabels: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
        kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
        kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
        kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
        kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=",
        kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";",
        kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",",
        kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_ANSI_Grave: "`",
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
        kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"
    ]
}
