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
        subtitle: "Browse text, images, videos & copied file paths",
        symbolName: "doc.on.clipboard",
        aliases: ["clipboard", "paste", "history", "copy"],
        defaultShortcut: HotkeySpec(keyCode: UInt16(kVK_ANSI_V), modifiers: .option)
    )

    public static let ocrRegion = LauncherCommand(
        kind: .ocrRegion,
        title: "OCR Screen Region",
        shortLabel: "OCR Region",
        subtitle: "Select screen area to copy English & Japanese text",
        symbolName: "text.viewfinder",
        aliases: ["ocr", "screenocr", "capture", "scan", "japanese", "crop", "text"],
        defaultShortcut: HotkeySpec.defaultOcrRegion
    )

    public static let ocrFullscreen = LauncherCommand(
        kind: .ocrFullscreen,
        title: "OCR Whole Screen",
        shortLabel: "OCR Screen",
        subtitle: "Capture active screen to copy English & Japanese text",
        symbolName: "rectangle.dashed.badge.record",
        aliases: ["ocr", "fullscreen", "whole screen", "screenocr", "japanese", "text"],
        defaultShortcut: nil
    )

    public static let yomitanLookup = LauncherCommand(
        kind: .yomitanLookup,
        title: "Yomitan Dictionary Lookup",
        shortLabel: "Yomitan",
        subtitle: "Search Japanese & bilingual Yomitan dictionaries with deinflection",
        symbolName: "character.book.closed.ja",
        aliases: ["yomitan", "yomichan", "japanese", "dictionary", "kanji", "lookup", "jisho"],
        defaultShortcut: nil
    )

    public static let yomitanOcrLookup = LauncherCommand(
        kind: .yomitanOcrLookup,
        title: "OCR + Yomitan Lookup",
        shortLabel: "OCR Yomitan",
        subtitle: "Select screen text via OCR and look up words in Yomitan",
        symbolName: "doc.text.magnifyingglass",
        aliases: ["ocr", "yomitan", "yomichan", "scan", "japanese", "lookup", "translate"],
        defaultShortcut: HotkeySpec.defaultOcrYomitan
    )

    public static let yomitanDictionaries = LauncherCommand(
        kind: .yomitanDictionaries,
        title: "Manage Yomitan Dictionaries",
        shortLabel: "Dictionaries",
        subtitle: "Import .zip Yomitan dictionaries, reorder priority, or toggle active decks",
        symbolName: "books.vertical",
        aliases: ["yomitan", "yomichan", "import", "dictionary", "zip", "manage"],
        defaultShortcut: nil
    )

    /// Ordered list of all built-in commands.
    public static let all: [LauncherCommand] = [
        .clipboardHistory,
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
