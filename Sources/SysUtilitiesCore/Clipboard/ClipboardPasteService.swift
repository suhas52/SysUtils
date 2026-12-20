import AppKit
import Carbon
import CoreGraphics
import Foundation

/// Writes clipboard history entries back onto `NSPasteboard.general`, synthesizes `Cmd + V`
/// into the previously active app, and prepares items for the native macOS Share sheet.
@MainActor
public enum ClipboardPasteService {
    /// Copies `entry` onto `NSPasteboard.general`, suppressing self-capture in `monitor`.
    ///
    /// - Returns: `true` if the pasteboard was populated, `false` if referenced files/media are missing.
    @discardableResult
    public static func copyToPasteboard(
        _ entry: ClipboardEntry,
        mediaDirectory: URL,
        monitor: ClipboardMonitor?
    ) -> Bool {
        let pasteboard = NSPasteboard.general

        switch entry.kind {
        case .text:
            guard let text = entry.textContent else { return false }
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            monitor?.suppressNextChange(pasteboard.changeCount)
            return true

        case .image:
            if entry.isFileBacked {
                return writeFileURLs(entry.filePaths, to: pasteboard, monitor: monitor)
            }
            guard let mediaURL = entry.primaryMediaURL(mediaDirectory: mediaDirectory),
                  let image = NSImage(contentsOf: mediaURL) else {
                return false
            }
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
            monitor?.suppressNextChange(pasteboard.changeCount)
            return true

        case .video, .file:
            if entry.isFileBacked {
                return writeFileURLs(entry.filePaths, to: pasteboard, monitor: monitor)
            }
            let urls = entry.allURLs(mediaDirectory: mediaDirectory)
            guard !urls.isEmpty, urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                return false
            }
            pasteboard.clearContents()
            pasteboard.writeObjects(urls as [NSURL])
            monitor?.suppressNextChange(pasteboard.changeCount)
            return true
        }
    }

    /// Synthesizes `Cmd + V` (`kVK_ANSI_V` with `.maskCommand`) into the active application.
    public static func postCommandV() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    /// Builds items suitable for `NSSharingServicePicker(items:)`.
    public static func shareItems(for entry: ClipboardEntry, mediaDirectory: URL) -> [Any] {
        switch entry.kind {
        case .text:
            return entry.textContent.map { [$0] } ?? []
        case .image:
            if entry.isFileBacked {
                return entry.allURLs(mediaDirectory: mediaDirectory).filter {
                    FileManager.default.fileExists(atPath: $0.path)
                }
            }
            if let url = entry.primaryMediaURL(mediaDirectory: mediaDirectory),
               let image = NSImage(contentsOf: url) {
                return [image]
            }
            return []
        case .video, .file:
            return entry.allURLs(mediaDirectory: mediaDirectory).filter {
                FileManager.default.fileExists(atPath: $0.path)
            }
        }
    }

    private static func writeFileURLs(
        _ paths: [String],
        to pasteboard: NSPasteboard,
        monitor: ClipboardMonitor?
    ) -> Bool {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty, urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            return false
        }
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        monitor?.suppressNextChange(pasteboard.changeCount)
        return true
    }
}
