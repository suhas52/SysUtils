import AppKit
import Foundation

/// Metadata describing an installed macOS `.app` bundle.
public struct AppEntry: Sendable, Equatable, Hashable {
    /// Stable identifier used in the SQLite usage database (`bundleIdentifier ?? standardizedPath`).
    public let appKey: String
    public let name: String
    public let bundleID: String?
    public let path: String
    /// Additional searchable names (e.g., `CFBundleName`, `CFBundleDisplayName`, folder context).
    public let aliases: [String]

    public var url: URL { URL(fileURLWithPath: path) }

    public init(
        appKey: String,
        name: String,
        bundleID: String?,
        path: String,
        aliases: [String] = []
    ) {
        self.appKey = appKey
        self.name = name
        self.bundleID = bundleID
        self.path = path
        self.aliases = aliases
    }
}

/// Discovers macOS applications across standard installation directories,
/// watches top-level application folders for installs/removals, and caches app icons.
public final class AppIndexer: @unchecked Sendable {
    /// Default application directories scanned on macOS.
    public static func defaultSearchDirectories(fileManager: FileManager = .default) -> [URL] {
        var dirs: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true)
        ]
        // Deduplicate while preserving priority order.
        var seen = Set<String>()
        dirs = dirs.filter { seen.insert($0.standardizedFileURL.path).inserted }
        return dirs
    }

    private let directories: [URL]
    private let stateLock = NSLock()
    private var cachedApps: [AppEntry] = []
    private var watchers: [DispatchSourceFileSystemObject] = []
    private var refreshWorkItem: DispatchWorkItem?
    private let watchQueue = DispatchQueue(label: "com.suhas.SysUtilities.appWatcher", qos: .utility)

    /// Thread-safe icon cache keyed by `app.path`.
    private let iconCache = NSCache<NSString, NSImage>()

    /// Optional callback invoked on the main queue whenever the indexed app list changes.
    public var onAppsChanged: (@Sendable () -> Void)?

    public init(directories: [URL] = AppIndexer.defaultSearchDirectories()) {
        self.directories = directories
        self.iconCache.countLimit = 400
    }

    deinit {
        stopWatching()
    }

    /// Returns the currently indexed apps, performing an initial synchronous scan if empty.
    public func currentApps() -> [AppEntry] {
        stateLock.lock()
        let apps = cachedApps
        stateLock.unlock()

        if !apps.isEmpty {
            return apps
        }
        return refresh()
    }

    /// Re-scans configured directories and updates the cached app list.
    @discardableResult
    public func refresh() -> [AppEntry] {
        let discovered = Self.scan(directories: directories)
        stateLock.lock()
        cachedApps = discovered
        stateLock.unlock()
        return discovered
    }

    /// Starts filesystem monitors on existing search directories so newly installed
    /// or removed `.app` bundles appear automatically without polling.
    public func startWatching() {
        stopWatching()

        for dir in directories {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir),
                  isDir.boolValue else {
                continue
            }

            let fd = open(dir.path, O_EVTONLY)
            guard fd >= 0 else { continue }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .extend],
                queue: watchQueue
            )

            source.setEventHandler { [weak self] in
                self?.scheduleDebouncedRefresh()
            }
            source.setCancelHandler {
                close(fd)
            }

            stateLock.lock()
            watchers.append(source)
            stateLock.unlock()
            source.resume()
        }
    }

    /// Stops all active directory monitors.
    public func stopWatching() {
        stateLock.lock()
        let current = watchers
        watchers.removeAll()
        refreshWorkItem?.cancel()
        refreshWorkItem = nil
        stateLock.unlock()

        for watcher in current {
            watcher.cancel()
        }
    }

    /// Returns a cached `NSImage` icon for `app`, loading via `NSWorkspace` on first request.
    public func icon(for app: AppEntry) -> NSImage {
        let key = app.path as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: app.path)
        img.size = NSSize(width: 32, height: 32)
        iconCache.setObject(img, forKey: key)
        return img
    }

    /// Launches `app` using `NSWorkspace.shared.openApplication`.
    @MainActor
    public func launch(_ app: AppEntry, completion: (@Sendable (Result<Void, Error>) -> Void)? = nil) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: app.url, configuration: config) { _, error in
            if let error {
                completion?(.failure(error))
            } else {
                completion?(.success(()))
            }
        }
    }

    // MARK: - Directory Scanning

    /// Recursively scans `directories` for `.app` bundles up to `maxDepth`, resolving symlinks
    /// and deduplicating by `appKey` / canonical path.
    public static func scan(directories: [URL], maxDepth: Int = 3) -> [AppEntry] {
        let fm = FileManager.default
        var results: [AppEntry] = []
        var seenKeys = Set<String>()
        var seenPaths = Set<String>()

        func walk(_ directory: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                return
            }

            for item in items {
                let resolvedURL = item.resolvingSymlinksInPath().standardizedFileURL
                let canonicalPath = resolvedURL.path

                if item.pathExtension.lowercased() == "app" {
                    guard seenPaths.insert(canonicalPath).inserted else { continue }
                    guard let entry = makeAppEntry(at: resolvedURL, displayURL: item) else { continue }
                    if seenKeys.insert(entry.appKey).inserted {
                        results.append(entry)
                    }
                    // Never descend inside an `.app` bundle.
                    continue
                }

                let values = try? resolvedURL.resourceValues(forKeys: [.isDirectoryKey])
                if values?.isDirectory == true {
                    walk(resolvedURL, depth: depth + 1)
                }
            }
        }

        for dir in directories {
            walk(dir, depth: 0)
        }

        return results.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func makeAppEntry(at bundleURL: URL, displayURL: URL) -> AppEntry? {
        let bundle = Bundle(url: bundleURL)
        let info = bundle?.infoDictionary

        // Skip helper/background-only agent bundles embedded in top-level folders if marked invisible,
        // unless they live directly in an Applications root.
        let fileName = displayURL.deletingPathExtension().lastPathComponent
        let displayName = (info?["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleName = (info?["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let primaryName = fileName.isEmpty ? (displayName ?? bundleName ?? bundleURL.lastPathComponent) : fileName
        let bundleID = bundle?.bundleIdentifier
        let canonicalPath = bundleURL.path
        let appKey = bundleID ?? canonicalPath

        var aliases: [String] = []
        for candidate in [displayName, bundleName] {
            if let candidate, !candidate.isEmpty,
               candidate.caseInsensitiveCompare(primaryName) != .orderedSame,
               !aliases.contains(candidate) {
                aliases.append(candidate)
            }
        }

        return AppEntry(
            appKey: appKey,
            name: primaryName,
            bundleID: bundleID,
            path: canonicalPath,
            aliases: aliases
        )
    }

    private func scheduleDebouncedRefresh() {
        stateLock.lock()
        refreshWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refresh()
            if let callback = self.onAppsChanged {
                DispatchQueue.main.async {
                    callback()
                }
            }
        }
        refreshWorkItem = item
        stateLock.unlock()

        watchQueue.asyncAfter(deadline: .now() + 0.4, execute: item)
    }
}
