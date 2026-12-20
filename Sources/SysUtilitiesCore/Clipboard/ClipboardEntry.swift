import Foundation
import UniformTypeIdentifiers

/// Classification of a captured clipboard entry.
public enum ClipboardItemKind: String, Sendable, Equatable {
    case text
    case image
    case video
    case file
}

/// Persisted clipboard history entry supporting text, raw pasteboard media, and path-referenced
/// files/folders/images/videos (without duplicating user files on disk).
public struct ClipboardEntry: Sendable, Equatable {
    public let id: Int64
    public let kind: ClipboardItemKind
    public let contentHash: String
    public let textContent: String?
    /// Original copied filesystem paths (stored by reference, never copied).
    public let filePaths: [String]
    /// Filename inside the app-managed `clipboard-media` folder for raw pasteboard image/video blobs.
    public let mediaFileName: String?
    public let sourceAppName: String?
    public let byteSize: Int64?
    public let pixelSize: String?
    public let isPinned: Bool
    public let pinnedAt: Date?
    public let createdAt: Date

    public init(
        id: Int64,
        kind: ClipboardItemKind,
        contentHash: String,
        textContent: String? = nil,
        filePaths: [String] = [],
        mediaFileName: String? = nil,
        sourceAppName: String? = nil,
        byteSize: Int64? = nil,
        pixelSize: String? = nil,
        isPinned: Bool = false,
        pinnedAt: Date? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.contentHash = contentHash
        self.textContent = textContent
        self.filePaths = filePaths
        self.mediaFileName = mediaFileName
        self.sourceAppName = sourceAppName
        self.byteSize = byteSize
        self.pixelSize = pixelSize
        self.isPinned = isPinned
        self.pinnedAt = pinnedAt
        self.createdAt = createdAt
    }

    /// Default directory used for storing raw pasteboard images/videos that have no source file path.
    public static func defaultMediaDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport
            .appendingPathComponent("SysUtilities", isDirectory: true)
            .appendingPathComponent("clipboard-media", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Whether this entry references user files/folders on disk rather than a raw pasteboard blob.
    public var isFileBacked: Bool {
        !filePaths.isEmpty
    }

    /// Primary URL for previewing/sharing: either the first referenced file URL or the managed media file.
    public func primaryMediaURL(mediaDirectory: URL) -> URL? {
        if let firstPath = filePaths.first {
            return URL(fileURLWithPath: firstPath)
        }
        if let mediaFileName {
            return mediaDirectory.appendingPathComponent(mediaFileName)
        }
        return nil
    }

    /// Returns all referenced URLs (or the single managed media URL) for pasting or sharing.
    public func allURLs(mediaDirectory: URL) -> [URL] {
        if !filePaths.isEmpty {
            return filePaths.map { URL(fileURLWithPath: $0) }
        }
        if let mediaFileName {
            return [mediaDirectory.appendingPathComponent(mediaFileName)]
        }
        return []
    }

    /// Whether every referenced path currently exists on disk (always `true` for plain text,
    /// or checks managed media file for raw blobs).
    public func backingExists(mediaDirectory: URL) -> Bool {
        let urls = allURLs(mediaDirectory: mediaDirectory)
        guard !urls.isEmpty else { return true }
        return urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Concise single-line title shown in the clipboard list.
    public var displayTitle: String {
        switch kind {
        case .text:
            let raw = textContent ?? ""
            let firstNonEmpty = raw
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
            return firstNonEmpty ?? "(Whitespace)"

        case .image:
            if let firstPath = filePaths.first {
                return URL(fileURLWithPath: firstPath).lastPathComponent
            }
            return pixelSize.map { "Image (\($0))" } ?? "Image"

        case .video:
            if let firstPath = filePaths.first {
                return URL(fileURLWithPath: firstPath).lastPathComponent
            }
            return "Video Clip"

        case .file:
            if filePaths.count == 1, let firstPath = filePaths.first {
                return URL(fileURLWithPath: firstPath).lastPathComponent
            }
            if filePaths.count > 1 {
                let firstName = URL(fileURLWithPath: filePaths[0]).lastPathComponent
                return "\(firstName) + \(filePaths.count - 1) more"
            }
            return "File"
        }
    }

    /// Secondary metadata line shown below `displayTitle`.
    public func displaySubtitle(now: Date = Date(), mediaDirectory: URL? = nil) -> String {
        var parts: [String] = []

        switch kind {
        case .text:
            let count = textContent?.count ?? 0
            let lines = textContent?.components(separatedBy: .newlines).count ?? 1
            parts.append(lines > 1 ? "\(lines) lines · \(count) chars" : "\(count) chars")

        case .image:
            if let firstPath = filePaths.first {
                parts.append(Self.compactPath(firstPath))
            } else {
                parts.append("Screenshot / Image")
            }
            if let pixelSize {
                parts.append(pixelSize)
            }
            if let byteSize {
                parts.append(ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file))
            }

        case .video:
            if let firstPath = filePaths.first {
                parts.append(Self.compactPath(firstPath))
            } else {
                parts.append("Video")
            }
            if let byteSize {
                parts.append(ByteCountFormatter.string(fromByteCount: byteSize, countStyle: .file))
            }

        case .file:
            if let firstPath = filePaths.first {
                parts.append(Self.compactPath(firstPath))
            }
            if let mediaDirectory, !backingExists(mediaDirectory: mediaDirectory) {
                parts.append("Missing on disk")
            }
        }

        if let sourceAppName, !sourceAppName.isEmpty {
            parts.append(sourceAppName)
        }
        parts.append(Self.relativeTimeString(from: createdAt, to: now))
        return parts.joined(separator: " · ")
    }

    /// Text searched when filtering clipboard history.
    public var searchableText: String {
        switch kind {
        case .text:
            return [textContent ?? "", sourceAppName ?? ""].joined(separator: " ")
        case .image, .video, .file:
            let names = filePaths.map { URL(fileURLWithPath: $0).lastPathComponent }
            return ([displayTitle] + names + filePaths + [sourceAppName ?? "", kind.rawValue]).joined(separator: " ")
        }
    }

    /// Determines the index to select when opening Clipboard History with an empty search query:
    /// pinned items sit at the top for quick access, while initial focus skips them to prioritize
    /// the newest unpinned entry (falling back to index `0` if all entries are pinned).
    public static func defaultSelectionIndex(in entries: [ClipboardEntry]) -> Int? {
        guard !entries.isEmpty else { return nil }
        return entries.firstIndex(where: { !$0.isPinned }) ?? 0
    }

    /// Classifies a single file URL into `.image`, `.video`, or `.file` without reading file contents.
    public static func classifyFileURL(_ url: URL) -> ClipboardItemKind {
        let ext = url.pathExtension.lowercased()
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .movie) || type.conforms(to: .video) {
                return .video
            }
            if type.conforms(to: .image) {
                return .image
            }
        }
        let extraVideoExts: Set<String> = ["mkv", "webm", "flv", "wmv", "avi", "m4v", "mov", "mp4"]
        if extraVideoExts.contains(ext) {
            return .video
        }
        return .file
    }

    private static func compactPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private static func relativeTimeString(from date: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 10 { return "just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }
}
