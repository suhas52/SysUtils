import AppKit
import Carbon
import Foundation

/// Built-in launcher utility commands exposed alongside applications, with customizable
/// global shortcuts persisted in the same SQLite `app_shortcuts` table.
public struct LauncherCommand: Sendable, Equatable, Hashable {
    public enum Kind: String, Sendable, Equatable, Hashable {
        case clipboardHistory = "cmd.clipboard"
        case ocrRegion = "cmd.ocr.region"
        case ocrFullscreen = "cmd.ocr.fullscreen"
        case yomitanLookup = "cmd.yomitan.lookup"
        case yomitanOcrLookup = "cmd.yomitan.ocr"
        case yomitanDictionaries = "cmd.yomitan.dictionaries"
        case emojiPicker = "cmd.emoji"
    }

    public let kind: Kind
    public let title: String
    public let shortLabel: String
    public let subtitle: String
    public let symbolName: String
    public let aliases: [String]
    public let defaultShortcut: HotkeySpec?

    public var commandKey: String { kind.rawValue }

    public static let clipboardHistory = LauncherCommand(
        kind: .clipboardHistory,
        title: "Clipboard History",
        shortLabel: "Clipboard",
        subtitle: "",
        symbolName: "doc.on.clipboard",
        aliases: ["clipboard", "paste", "history", "copy"],
        defaultShortcut: HotkeySpec(keyCode: UInt16(kVK_ANSI_V), modifiers: .option)
    )

    public static let ocrRegion = LauncherCommand(
        kind: .ocrRegion,
        title: "OCR Screen Region",
        shortLabel: "OCR Region",
        subtitle: "",
        symbolName: "text.viewfinder",
        aliases: ["ocr", "screenocr", "capture", "scan", "japanese", "crop", "text"],
        defaultShortcut: HotkeySpec.defaultOcrRegion
    )

    public static let ocrFullscreen = LauncherCommand(
        kind: .ocrFullscreen,
        title: "OCR Whole Screen",
        shortLabel: "OCR Screen",
        subtitle: "",
        symbolName: "rectangle.dashed.badge.record",
        aliases: ["ocr", "fullscreen", "whole screen", "screenocr", "japanese", "text"],
        defaultShortcut: nil
    )

    public static let yomitanLookup = LauncherCommand(
        kind: .yomitanLookup,
        title: "Yomitan Dictionary Lookup",
        shortLabel: "Yomitan",
        subtitle: "",
        symbolName: "character.book.closed.ja",
        aliases: ["yomitan", "yomichan", "japanese", "dictionary", "kanji", "lookup", "jisho"],
        defaultShortcut: nil
    )

    public static let yomitanOcrLookup = LauncherCommand(
        kind: .yomitanOcrLookup,
        title: "OCR + Yomitan Lookup",
        shortLabel: "OCR Yomitan",
        subtitle: "",
        symbolName: "doc.text.magnifyingglass",
        aliases: ["ocr", "yomitan", "yomichan", "scan", "japanese", "lookup", "translate"],
        defaultShortcut: HotkeySpec.defaultOcrYomitan
    )

    public static let yomitanDictionaries = LauncherCommand(
        kind: .yomitanDictionaries,
        title: "Manage Yomitan Dictionaries",
        shortLabel: "Dictionaries",
        subtitle: "",
        symbolName: "books.vertical",
        aliases: ["yomitan", "yomichan", "import", "dictionary", "zip", "manage"],
        defaultShortcut: nil
    )

    public static let emojiPicker = LauncherCommand(
        kind: .emojiPicker,
        title: "Emoji Picker",
        shortLabel: "Emoji",
        subtitle: "",
        symbolName: "face.smiling",
        aliases: ["emoji", "emojis", "emoji selector", "selector", "emoticon", "smiley", "face", "symbol", "symbols", "unicode"],
        defaultShortcut: nil
    )

    /// Ordered list of all built-in commands.
    public static let all: [LauncherCommand] = [
        .clipboardHistory,
        .emojiPicker,
        .ocrRegion,
        .ocrFullscreen,
        .yomitanLookup,
        .yomitanOcrLookup,
        .yomitanDictionaries
    ]

    public static func byKey(_ key: String) -> LauncherCommand? {
        guard let kind = Kind(rawValue: key) else { return nil }
        return all.first { $0.kind == kind }
    }

    /// Default shortcuts seeded once on initial install (remaining editable/removable afterward).
    public static var defaultShortcutSeeds: [(key: String, spec: HotkeySpec)] {
        all.compactMap { cmd in
            guard let spec = cmd.defaultShortcut else { return nil }
            return (cmd.commandKey, spec)
        }
    }

    @MainActor
    public func iconImage(pointSize: CGFloat = 20) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        return NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(config) ?? NSImage()
    }
}
