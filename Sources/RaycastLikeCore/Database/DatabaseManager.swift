import Foundation
import SQLite3

/// Errors thrown by ``DatabaseManager`` when opening or querying the local SQLite database.
public enum DatabaseError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let message): return "SQLite open failed: \(message)"
        case .prepareFailed(let message): return "SQLite prepare failed: \(message)"
        case .stepFailed(let message): return "SQLite step failed: \(message)"
        }
    }
}

/// Persisted usage statistics for a single application.
public struct AppUsageRecord: Sendable, Equatable {
    public let appKey: String
    public let bundleID: String?
    public let appPath: String
    public let launchCount: Int
    public let lastLaunchedAt: Date

    public init(
        appKey: String,
        bundleID: String?,
        appPath: String,
        launchCount: Int,
        lastLaunchedAt: Date
    ) {
        self.appKey = appKey
        self.bundleID = bundleID
        self.appPath = appPath
        self.launchCount = launchCount
        self.lastLaunchedAt = lastLaunchedAt
    }
}

/// Persisted association between a search query string and a chosen application.
public struct QueryAffinityRecord: Sendable, Equatable {
    public let query: String
    public let appKey: String
    public let selectionCount: Int
    public let lastSelectedAt: Date
}

/// Cached currency exchange rate relative to USD.
public struct CurrencyRateRecord: Sendable, Equatable {
    public let code: String
    public let ratePerUSD: Double
    public let updatedAt: Date
}

/// Persisted global keyboard shortcut assigned to a specific application.
public struct AppShortcutRecord: Sendable, Equatable {
    public let appKey: String
    public let spec: HotkeySpec
    public let updatedAt: Date

    public init(appKey: String, spec: HotkeySpec, updatedAt: Date) {
        self.appKey = appKey
        self.spec = spec
        self.updatedAt = updatedAt
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thread-safe local SQLite store for app launch history, query affinity, and currency rates.
///
/// All SQLite C API calls are serialized on an internal queue so callers from any thread
/// (UI, background indexers, or network updaters) can safely share one instance.
public final class DatabaseManager: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.suhas.RaycastLike.database", qos: .userInitiated)
    private var db: OpaquePointer?

    /// Default on-disk database location inside Application Support.
    public static func defaultDatabaseURL() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("RaycastLike", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.sqlite")
    }

    /// Opens (or creates) the SQLite database at `url` (or `:memory:` when `inMemory` is true)
    /// and ensures the schema is up to date.
    public init(url: URL? = nil, inMemory: Bool = false) throws {
        let path: String
        if inMemory {
            path = ":memory:"
        } else {
            let resolvedURL = try url ?? Self.defaultDatabaseURL()
            let parent = resolvedURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            path = resolvedURL.path
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw DatabaseError.openFailed(message)
        }
        self.db = handle

        try queue.sync {
            try executeLocked("PRAGMA journal_mode = WAL;")
            try executeLocked("PRAGMA synchronous = NORMAL;")
            try migrateLocked()
        }
    }

    deinit {
        if let handle = db {
            sqlite3_close(handle)
            db = nil
        }
    }

    // MARK: - App Usage & Query Affinity

    /// Records a launch for the given app and, when `query` is non-empty, reinforces
    /// the query-to-app affinity so future searches rank this app higher.
    public func recordAppLaunch(
        appKey: String,
        bundleID: String?,
        appPath: String,
        query: String,
        at date: Date = Date()
    ) throws {
        let timestamp = date.timeIntervalSince1970
        let normalizedQuery = Self.normalizeQuery(query)

        try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let upsertUsageSQL = """
                INSERT INTO app_usage (app_key, bundle_id, app_path, launch_count, last_launched_at)
                VALUES (?, ?, ?, 1, ?)
                ON CONFLICT(app_key) DO UPDATE SET
                    bundle_id = COALESCE(excluded.bundle_id, app_usage.bundle_id),
                    app_path = excluded.app_path,
                    launch_count = app_usage.launch_count + 1,
                    last_launched_at = MAX(app_usage.last_launched_at, excluded.last_launched_at);
                """
                try withStatementLocked(upsertUsageSQL) { stmt in
                    bindText(stmt, index: 1, value: appKey)
                    bindOptionalText(stmt, index: 2, value: bundleID)
                    bindText(stmt, index: 3, value: appPath)
                    sqlite3_bind_double(stmt, 4, timestamp)
                    try stepDoneLocked(stmt)
                }

                if !normalizedQuery.isEmpty {
                    let upsertAffinitySQL = """
                    INSERT INTO query_app_affinity (query, app_key, selection_count, last_selected_at)
                    VALUES (?, ?, 1, ?)
                    ON CONFLICT(query, app_key) DO UPDATE SET
                        selection_count = query_app_affinity.selection_count + 1,
                        last_selected_at = MAX(query_app_affinity.last_selected_at, excluded.last_selected_at);
                    """
                    try withStatementLocked(upsertAffinitySQL) { stmt in
                        bindText(stmt, index: 1, value: normalizedQuery)
                        bindText(stmt, index: 2, value: appKey)
                        sqlite3_bind_double(stmt, 3, timestamp)
                        try stepDoneLocked(stmt)
                    }
                }

                try executeLocked("COMMIT;")
            } catch {
                try? executeLocked("ROLLBACK;")
                throw error
            }
        }
    }

    /// Fetches all app usage records keyed by `appKey` for fast in-memory ranking.
    public func fetchAllAppUsage() throws -> [String: AppUsageRecord] {
        try queue.sync {
            let sql = """
            SELECT app_key, bundle_id, app_path, launch_count, last_launched_at
            FROM app_usage;
            """
            var result: [String: AppUsageRecord] = [:]
            try withStatementLocked(sql) { stmt in
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        let appKey = columnText(stmt, index: 0) ?? ""
                        let bundleID = columnText(stmt, index: 1)
                        let appPath = columnText(stmt, index: 2) ?? ""
                        let launchCount = Int(sqlite3_column_int64(stmt, 3))
                        let lastLaunched = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                        result[appKey] = AppUsageRecord(
                            appKey: appKey,
                            bundleID: bundleID,
                            appPath: appPath,
                            launchCount: launchCount,
                            lastLaunchedAt: lastLaunched
                        )
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw DatabaseError.stepFailed(lastErrorMessageLocked())
                    }
                }
            }
            return result
        }
    }

    /// Fetches all query-affinity records whose stored query matches or starts with `query`.
    public func fetchQueryAffinities(matchingPrefix query: String) throws -> [QueryAffinityRecord] {
        let normalized = Self.normalizeQuery(query)
        guard !normalized.isEmpty else { return [] }

        return try queue.sync {
            let sql = """
            SELECT query, app_key, selection_count, last_selected_at
            FROM query_app_affinity
            WHERE query = ? OR query LIKE ? ESCAPE '\\';
            """
            let escaped = Self.escapeLikePattern(normalized) + "%"
            var records: [QueryAffinityRecord] = []
            try withStatementLocked(sql) { stmt in
                bindText(stmt, index: 1, value: normalized)
                bindText(stmt, index: 2, value: escaped)
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        records.append(
                            QueryAffinityRecord(
                                query: columnText(stmt, index: 0) ?? "",
                                appKey: columnText(stmt, index: 1) ?? "",
                                selectionCount: Int(sqlite3_column_int64(stmt, 2)),
                                lastSelectedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                            )
                        )
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw DatabaseError.stepFailed(lastErrorMessageLocked())
                    }
                }
            }
            return records
        }
    }

    // MARK: - Currency Cache

    /// Persists a batch of currency rates relative to USD.
    public func saveCurrencyRates(_ ratesPerUSD: [String: Double], updatedAt: Date = Date()) throws {
        let timestamp = updatedAt.timeIntervalSince1970
        try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = """
                INSERT INTO currency_rates (code, rate_per_usd, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(code) DO UPDATE SET
                    rate_per_usd = excluded.rate_per_usd,
                    updated_at = excluded.updated_at;
                """
                try withStatementLocked(sql) { stmt in
                    for (code, rate) in ratesPerUSD where rate > 0 {
                        sqlite3_reset(stmt)
                        sqlite3_clear_bindings(stmt)
                        bindText(stmt, index: 1, value: code.uppercased())
                        sqlite3_bind_double(stmt, 2, rate)
                        sqlite3_bind_double(stmt, 3, timestamp)
                        try stepDoneLocked(stmt)
                    }
                }
                try executeLocked("COMMIT;")
            } catch {
                try? executeLocked("ROLLBACK;")
                throw error
            }
        }
    }

    /// Loads cached currency rates keyed by uppercase ISO currency code.
    public func fetchCurrencyRates() throws -> [String: CurrencyRateRecord] {
        try queue.sync {
            let sql = "SELECT code, rate_per_usd, updated_at FROM currency_rates;"
            var result: [String: CurrencyRateRecord] = [:]
            try withStatementLocked(sql) { stmt in
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        let code = columnText(stmt, index: 0) ?? ""
                        let rate = sqlite3_column_double(stmt, 1)
                        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
                        result[code] = CurrencyRateRecord(
                            code: code,
                            ratePerUSD: rate,
                            updatedAt: updatedAt
                        )
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw DatabaseError.stepFailed(lastErrorMessageLocked())
                    }
                }
            }
            return result
        }
    }

    // MARK: - App Shortcuts

    /// Assigns `spec` to `appKey`, removing any prior owner of the same key combination so
    /// every global shortcut maps deterministically to at most one app.
    ///
    /// - Returns: The `appKey` of any previous app whose shortcut was displaced, or `nil`.
    @discardableResult
    public func saveAppShortcut(
        appKey: String,
        spec: HotkeySpec,
        updatedAt: Date = Date()
    ) throws -> String? {
        let timestamp = updatedAt.timeIntervalSince1970
        let keyCodeInt = Int64(spec.keyCode)
        let modifiersInt = Int64(spec.modifiers.rawValue)

        return try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                var displacedAppKey: String?
                let findConflictSQL = """
                SELECT app_key FROM app_shortcuts
                WHERE key_code = ? AND modifiers = ? AND app_key != ?
                LIMIT 1;
                """
                try withStatementLocked(findConflictSQL) { stmt in
                    sqlite3_bind_int64(stmt, 1, keyCodeInt)
                    sqlite3_bind_int64(stmt, 2, modifiersInt)
                    bindText(stmt, index: 3, value: appKey)
                    if sqlite3_step(stmt) == SQLITE_ROW {
                        displacedAppKey = columnText(stmt, index: 0)
                    }
                }

                let deleteConflictSQL = """
                DELETE FROM app_shortcuts
                WHERE key_code = ? AND modifiers = ? AND app_key != ?;
                """
                try withStatementLocked(deleteConflictSQL) { stmt in
                    sqlite3_bind_int64(stmt, 1, keyCodeInt)
                    sqlite3_bind_int64(stmt, 2, modifiersInt)
                    bindText(stmt, index: 3, value: appKey)
                    try stepDoneLocked(stmt)
                }

                let upsertSQL = """
                INSERT INTO app_shortcuts (app_key, key_code, modifiers, display_string, updated_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(app_key) DO UPDATE SET
                    key_code = excluded.key_code,
                    modifiers = excluded.modifiers,
                    display_string = excluded.display_string,
                    updated_at = excluded.updated_at;
                """
                try withStatementLocked(upsertSQL) { stmt in
                    bindText(stmt, index: 1, value: appKey)
                    sqlite3_bind_int64(stmt, 2, keyCodeInt)
                    sqlite3_bind_int64(stmt, 3, modifiersInt)
                    bindText(stmt, index: 4, value: spec.displayString)
                    sqlite3_bind_double(stmt, 5, timestamp)
                    try stepDoneLocked(stmt)
                }

                try executeLocked("COMMIT;")
                return displacedAppKey
            } catch {
                try? executeLocked("ROLLBACK;")
                throw error
            }
        }
    }

    /// Removes any global shortcut assigned to `appKey`.
    public func removeAppShortcut(forAppKey appKey: String) throws {
        try queue.sync {
            let sql = "DELETE FROM app_shortcuts WHERE app_key = ?;"
            try withStatementLocked(sql) { stmt in
                bindText(stmt, index: 1, value: appKey)
                try stepDoneLocked(stmt)
            }
        }
    }

    /// Fetches all persisted per-app shortcuts keyed by `appKey`.
    public func fetchAllAppShortcuts() throws -> [String: AppShortcutRecord] {
        try queue.sync {
            let sql = "SELECT app_key, key_code, modifiers, updated_at FROM app_shortcuts;"
            var result: [String: AppShortcutRecord] = [:]
            try withStatementLocked(sql) { stmt in
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        let appKey = columnText(stmt, index: 0) ?? ""
                        let keyCode = UInt16(clamping: sqlite3_column_int64(stmt, 1))
                        let modifiers = HotkeyModifiers(rawValue: UInt32(clamping: sqlite3_column_int64(stmt, 2)))
                        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                        result[appKey] = AppShortcutRecord(
                            appKey: appKey,
                            spec: HotkeySpec(keyCode: keyCode, modifiers: modifiers),
                            updatedAt: updatedAt
                        )
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw DatabaseError.stepFailed(lastErrorMessageLocked())
                    }
                }
            }
            return result
        }
    }

    // MARK: - Internal Helpers

    private static func normalizeQuery(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func escapeLikePattern(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private func migrateLocked() throws {
        let schemaSQL = """
        CREATE TABLE IF NOT EXISTS schema_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS app_usage (
            app_key TEXT PRIMARY KEY,
            bundle_id TEXT,
            app_path TEXT NOT NULL,
            launch_count INTEGER NOT NULL DEFAULT 0,
            last_launched_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS query_app_affinity (
            query TEXT NOT NULL,
            app_key TEXT NOT NULL,
            selection_count INTEGER NOT NULL DEFAULT 0,
            last_selected_at REAL NOT NULL,
            PRIMARY KEY (query, app_key)
        );

        CREATE INDEX IF NOT EXISTS idx_query_affinity_query
            ON query_app_affinity (query);

        CREATE TABLE IF NOT EXISTS currency_rates (
            code TEXT PRIMARY KEY,
            rate_per_usd REAL NOT NULL,
            updated_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS app_shortcuts (
            app_key TEXT PRIMARY KEY,
            key_code INTEGER NOT NULL,
            modifiers INTEGER NOT NULL,
            display_string TEXT NOT NULL,
            updated_at REAL NOT NULL
        );

        CREATE UNIQUE INDEX IF NOT EXISTS idx_app_shortcuts_combo
            ON app_shortcuts (key_code, modifiers);
        """
        try executeLocked(schemaSQL)
    }

    private func executeLocked(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errorMessage) != SQLITE_OK {
            let msg = errorMessage.map { String(cString: $0) } ?? lastErrorMessageLocked()
            sqlite3_free(errorMessage)
            throw DatabaseError.stepFailed(msg)
        }
    }

    private func withStatementLocked<T>(_ sql: String, body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            throw DatabaseError.prepareFailed(lastErrorMessageLocked())
        }
        guard let unwrapped = stmt else {
            throw DatabaseError.prepareFailed("Statement pointer was nil")
        }
        defer { sqlite3_finalize(unwrapped) }
        return try body(unwrapped)
    }

    private func stepDoneLocked(_ stmt: OpaquePointer) throws {
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE {
            throw DatabaseError.stepFailed(lastErrorMessageLocked())
        }
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard let cString = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cString)
    }

    private func lastErrorMessageLocked() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }
}
