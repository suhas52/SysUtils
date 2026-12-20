import Foundation
import SQLite3

private let yomitanSqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Pure Swift SQLite store for imported Yomitan dictionaries, compatible with the
/// `yomitan-raycast` SQLite schema (`dictionaries`, `terms`, `term_meta`, `kanji`,
/// `kanji_meta`, `tag_meta`, `media`).
public final class YomitanDatabase: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.suhas.SysUtilities.yomitanDB", qos: .userInitiated)
    private var db: OpaquePointer?
    public let databaseURL: URL?
    public let mediaRootURL: URL

    public static func defaultDatabaseURL() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("SysUtilities", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("yomitan.sqlite")
    }

    public static func defaultMediaRootURL() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport
            .appendingPathComponent("SysUtilities", isDirectory: true)
            .appendingPathComponent("yomitan-media", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Location of an existing `yomitan-raycast` database if previously imported in Raycast.
    public static func raycastLegacyDatabaseURL() -> URL? {
        guard let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            return nil
        }
        let candidate = appSupport
            .appendingPathComponent("com.raycast.macos/extensions/yomitan-raycast/yomitan.sqlite")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    public init(url: URL? = nil, mediaRootURL: URL? = nil, inMemory: Bool = false) throws {
        self.mediaRootURL = try mediaRootURL ?? Self.defaultMediaRootURL()
        let path: String
        if inMemory {
            self.databaseURL = nil
            path = ":memory:"
        } else {
            let resolved = try url ?? Self.defaultDatabaseURL()
            try FileManager.default.createDirectory(
                at: resolved.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            self.databaseURL = resolved
            path = resolved.path
        }

        try openHandle(path: path)
    }

    deinit {
        if let handle = db {
            sqlite3_close(handle)
            db = nil
        }
    }

    /// Replaces the local `yomitan.sqlite` with a fast APFS clone of `sourceURL` (e.g. from Raycast).
    public func cloneDatabase(from sourceURL: URL) throws {
        guard let targetURL = databaseURL else {
            throw DatabaseError.openFailed("Cannot clone into an in-memory database")
        }
        try queue.sync {
            if let handle = db {
                sqlite3_close(handle)
                db = nil
            }
            let fm = FileManager.default
            for suffix in ["", "-wal", "-shm"] {
                let targetFile = URL(fileURLWithPath: targetURL.path + suffix)
                if fm.fileExists(atPath: targetFile.path) {
                    try fm.removeItem(at: targetFile)
                }
            }
            try fm.copyItem(at: sourceURL, to: targetURL)
            try openHandleLocked(path: targetURL.path)
        }
    }

    private func openHandle(path: String) throws {
        try queue.sync {
            try openHandleLocked(path: path)
        }
    }

    private func openHandleLocked(path: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw DatabaseError.openFailed(msg)
        }
        self.db = handle
        try executeLocked("PRAGMA journal_mode = WAL;")
        try executeLocked("PRAGMA synchronous = NORMAL;")
        try executeLocked("PRAGMA temp_store = MEMORY;")
        try executeLocked("PRAGMA cache_size = -32000;")
        try executeLocked("PRAGMA mmap_size = 268435456;")
        try migrateLocked()
    }

    // MARK: - Dictionary Management

    public func dictionaryExists(title: String) throws -> Bool {
        try queue.sync {
            let sql = "SELECT 1 FROM dictionaries WHERE title = ? LIMIT 1;"
            var found = false
            try withStatementLocked(sql) { stmt in
                bindText(stmt, index: 1, value: title)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    found = true
                }
            }
            return found
        }
    }

    public func getDictionaries() throws -> [YomitanDictionarySummary] {
        try queue.sync {
            let sql = """
            SELECT id, title, revision, sequenced, version, import_date, author, description,
                   counts_json, enabled, priority
            FROM dictionaries
            ORDER BY priority DESC, id ASC;
            """
            var list: [YomitanDictionarySummary] = []
            try withStatementLocked(sql) { stmt in
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        let id = sqlite3_column_int64(stmt, 0)
                        let title = columnText(stmt, index: 1) ?? ""
                        let revision = columnText(stmt, index: 2) ?? ""
                        let sequenced = sqlite3_column_int64(stmt, 3) != 0
                        let version = Int(sqlite3_column_int64(stmt, 4))
                        let importMs = sqlite3_column_double(stmt, 5)
                        let author = columnText(stmt, index: 6)
                        let desc = columnText(stmt, index: 7)
                        let countsJSON = columnText(stmt, index: 8) ?? "{}"
                        let enabled = sqlite3_column_int64(stmt, 9) != 0
                        let priority = Int(sqlite3_column_int64(stmt, 10))

                        let (termCount, metaCount, kanjiCount) = Self.parseSummaryCounts(countsJSON)
                        list.append(
                            YomitanDictionarySummary(
                                id: id,
                                title: title,
                                revision: revision,
                                sequenced: sequenced,
                                version: version,
                                importDate: Date(timeIntervalSince1970: importMs / 1000.0),
                                author: author,
                                description: desc,
                                termCount: termCount,
                                termMetaCount: metaCount,
                                kanjiCount: kanjiCount,
                                enabled: enabled,
                                priority: priority
                            )
                        )
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw DatabaseError.stepFailed(lastErrorMessageLocked())
                    }
                }
            }
            return list
        }
    }

    public func setDictionaryEnabled(title: String, enabled: Bool) throws {
        try queue.sync {
            let sql = "UPDATE dictionaries SET enabled = ? WHERE title = ?;"
            try withStatementLocked(sql) { stmt in
                sqlite3_bind_int64(stmt, 1, enabled ? 1 : 0)
                bindText(stmt, index: 2, value: title)
                try stepDoneLocked(stmt)
            }
        }
    }

    public func moveDictionaryPriority(title: String, up: Bool) throws {
        var dicts = try getDictionaries()
        guard let index = dicts.firstIndex(where: { $0.title == title }) else { return }
        let targetIndex = up ? index - 1 : index + 1
        guard targetIndex >= 0 && targetIndex < dicts.count else { return }
        dicts.swapAt(index, targetIndex)

        try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = "UPDATE dictionaries SET priority = ? WHERE title = ?;"
                try withStatementLocked(sql) { stmt in
                    let total = dicts.count
                    for (idx, dict) in dicts.enumerated() {
                        sqlite3_reset(stmt)
                        sqlite3_clear_bindings(stmt)
                        sqlite3_bind_int64(stmt, 1, Int64(total - idx))
                        bindText(stmt, index: 2, value: dict.title)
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

    public func deleteDictionary(title: String) throws {
        try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                for table in ["terms", "term_meta", "kanji", "kanji_meta", "tag_meta", "media"] {
                    try withStatementLocked("DELETE FROM \(table) WHERE dictionary = ?;") { stmt in
                        bindText(stmt, index: 1, value: title)
                        try stepDoneLocked(stmt)
                    }
                }
                try withStatementLocked("DELETE FROM dictionaries WHERE title = ?;") { stmt in
                    bindText(stmt, index: 1, value: title)
                    try stepDoneLocked(stmt)
                }
                try executeLocked("COMMIT;")
            } catch {
                try? executeLocked("ROLLBACK;")
                throw error
            }
        }

        let safeName = Self.sanitizeDirectoryName(title)
        let dictMediaDir = mediaRootURL.appendingPathComponent(safeName, isDirectory: true)
        try? FileManager.default.removeItem(at: dictMediaDir)
    }

    // MARK: - Importer Bulk Write API

    public struct TermInsertRow: Sendable {
        public let dictionary: String
        public let expression: String
        public let reading: String
        public let definitionTags: String
        public let termTags: String
        public let rules: String
        public let score: Int
        public let sequence: Int
        public let glossaryJSON: String
    }

    public struct TermMetaInsertRow: Sendable {
        public let dictionary: String
        public let expression: String
        public let mode: String
        public let dataJSON: String
    }

    public struct KanjiInsertRow: Sendable {
        public let dictionary: String
        public let character: String
        public let onyomi: String
        public let kunyomi: String
        public let tags: String
        public let meaningsJSON: String
        public let statsJSON: String
    }

    public struct KanjiMetaInsertRow: Sendable {
        public let dictionary: String
        public let character: String
        public let mode: String
        public let dataJSON: String
    }

    public struct TagInsertRow: Sendable {
        public let dictionary: String
        public let name: String
        public let category: String
        public let sortOrder: Int
        public let notes: String
        public let score: Int
    }

    public func upsertDictionaryMetadata(
        title: String,
        revision: String,
        sequenced: Bool,
        version: Int,
        author: String?,
        url: String?,
        description: String?,
        countsJSON: String,
        importSuccess: Bool,
        priority: Int
    ) throws {
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        try queue.sync {
            let sql = """
            INSERT INTO dictionaries (
                title, revision, sequenced, version, import_date, prefix_wildcards_supported,
                author, url, description, counts_json, import_success, enabled, priority
            )
            VALUES (?, ?, ?, ?, ?, 1, ?, ?, ?, ?, ?, 1, ?)
            ON CONFLICT(title) DO UPDATE SET
                revision = excluded.revision,
                sequenced = excluded.sequenced,
                version = excluded.version,
                import_date = excluded.import_date,
                author = excluded.author,
                url = excluded.url,
                description = excluded.description,
                counts_json = excluded.counts_json,
                import_success = excluded.import_success;
            """
            try withStatementLocked(sql) { stmt in
                bindText(stmt, index: 1, value: title)
                bindText(stmt, index: 2, value: revision)
                sqlite3_bind_int64(stmt, 3, sequenced ? 1 : 0)
                sqlite3_bind_int64(stmt, 4, Int64(version))
                sqlite3_bind_double(stmt, 5, nowMs)
                bindOptionalText(stmt, index: 6, value: author)
                bindOptionalText(stmt, index: 7, value: url)
                bindOptionalText(stmt, index: 8, value: description)
                bindText(stmt, index: 9, value: countsJSON)
                sqlite3_bind_int64(stmt, 10, importSuccess ? 1 : 0)
                sqlite3_bind_int64(stmt, 11, Int64(priority))
                try stepDoneLocked(stmt)
            }
        }
    }

    public func bulkInsertTerms(_ rows: [TermInsertRow]) throws {
        guard !rows.isEmpty else { return }
        try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = """
                INSERT INTO terms (
                    dictionary, expression, reading, expression_reverse, reading_reverse,
                    definition_tags, term_tags, rules, score, sequence, glossary_json
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """
                try withStatementLocked(sql) { stmt in
                    for row in rows {
                        sqlite3_reset(stmt)
                        sqlite3_clear_bindings(stmt)
                        bindText(stmt, index: 1, value: row.dictionary)
                        bindText(stmt, index: 2, value: row.expression)
                        bindText(stmt, index: 3, value: row.reading)
                        bindText(stmt, index: 4, value: String(row.expression.reversed()))
                        bindText(stmt, index: 5, value: String(row.reading.reversed()))
                        bindText(stmt, index: 6, value: row.definitionTags)
                        bindText(stmt, index: 7, value: row.termTags)
                        bindText(stmt, index: 8, value: row.rules)
                        sqlite3_bind_int64(stmt, 9, Int64(row.score))
                        sqlite3_bind_int64(stmt, 10, Int64(row.sequence))
                        bindText(stmt, index: 11, value: row.glossaryJSON)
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

    public func bulkInsertTermMeta(_ rows: [TermMetaInsertRow]) throws {
        guard !rows.isEmpty else { return }
        try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = """
                INSERT INTO term_meta (dictionary, expression, mode, data_json)
                VALUES (?, ?, ?, ?);
                """
                try withStatementLocked(sql) { stmt in
                    for row in rows {
                        sqlite3_reset(stmt)
                        sqlite3_clear_bindings(stmt)
                        bindText(stmt, index: 1, value: row.dictionary)
                        bindText(stmt, index: 2, value: row.expression)
                        bindText(stmt, index: 3, value: row.mode)
                        bindText(stmt, index: 4, value: row.dataJSON)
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

    public func bulkInsertKanji(_ rows: [KanjiInsertRow]) throws {
        guard !rows.isEmpty else { return }
        try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = """
                INSERT INTO kanji (dictionary, character, onyomi, kunyomi, tags, meanings_json, stats_json)
                VALUES (?, ?, ?, ?, ?, ?, ?);
                """
                try withStatementLocked(sql) { stmt in
                    for row in rows {
                        sqlite3_reset(stmt)
                        sqlite3_clear_bindings(stmt)
                        bindText(stmt, index: 1, value: row.dictionary)
                        bindText(stmt, index: 2, value: row.character)
                        bindText(stmt, index: 3, value: row.onyomi)
                        bindText(stmt, index: 4, value: row.kunyomi)
                        bindText(stmt, index: 5, value: row.tags)
                        bindText(stmt, index: 6, value: row.meaningsJSON)
                        bindText(stmt, index: 7, value: row.statsJSON)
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

    public func bulkInsertKanjiMeta(_ rows: [KanjiMetaInsertRow]) throws {
        guard !rows.isEmpty else { return }
        try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = """
                INSERT INTO kanji_meta (dictionary, character, mode, data_json)
                VALUES (?, ?, ?, ?);
                """
                try withStatementLocked(sql) { stmt in
                    for row in rows {
                        sqlite3_reset(stmt)
                        sqlite3_clear_bindings(stmt)
                        bindText(stmt, index: 1, value: row.dictionary)
                        bindText(stmt, index: 2, value: row.character)
                        bindText(stmt, index: 3, value: row.mode)
                        bindText(stmt, index: 4, value: row.dataJSON)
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

    public func bulkInsertTags(_ rows: [TagInsertRow]) throws {
        guard !rows.isEmpty else { return }
        try queue.sync {
            try executeLocked("BEGIN IMMEDIATE TRANSACTION;")
            do {
                let sql = """
                INSERT INTO tag_meta (dictionary, name, category, sort_order, notes, score)
                VALUES (?, ?, ?, ?, ?, ?);
                """
                try withStatementLocked(sql) { stmt in
                    for row in rows {
                        sqlite3_reset(stmt)
                        sqlite3_clear_bindings(stmt)
                        bindText(stmt, index: 1, value: row.dictionary)
                        bindText(stmt, index: 2, value: row.name)
                        bindText(stmt, index: 3, value: row.category)
                        sqlite3_bind_int64(stmt, 4, Int64(row.sortOrder))
                        bindText(stmt, index: 5, value: row.notes)
                        sqlite3_bind_int64(stmt, 6, Int64(row.score))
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

    // MARK: - Indexed Query Methods

    public struct RawTermRow: Sendable {
        public let id: Int64
        public let dictionary: String
        public let expression: String
        public let reading: String
        public let definitionTags: String
        public let termTags: String
        public let rules: String
        public let score: Int
        public let glossaryJSON: String
    }

    public struct RawTermMetaRow: Sendable {
        public let dictionary: String
        public let expression: String
        public let mode: String
        public let dataJSON: String
    }

    public struct RawKanjiRow: Sendable {
        public let dictionary: String
        public let character: String
        public let onyomi: String
        public let kunyomi: String
        public let tags: String
        public let meaningsJSON: String
        public let statsJSON: String
    }

    public func findTermsExact(
        candidates: [String],
        enabledDictionaries: Set<String>
    ) throws -> [RawTermRow] {
        guard !candidates.isEmpty, !enabledDictionaries.isEmpty else { return [] }
        let uniqueCandidates = Array(Set(candidates))

        return try queue.sync {
            let placeholders = Array(repeating: "?", count: uniqueCandidates.count).joined(separator: ",")
            let dictPlaceholders = Array(repeating: "?", count: enabledDictionaries.count).joined(separator: ",")
            let dictList = Array(enabledDictionaries)

            // Run expression and reading lookups separately so SQLite uses idx_terms_expression
            // and idx_terms_reading directly instead of falling back to a scan on OR.
            var byID: [Int64: RawTermRow] = [:]

            for column in ["expression", "reading"] {
                let sql = """
                SELECT id, dictionary, expression, reading, definition_tags, term_tags, rules, score, glossary_json
                FROM terms
                WHERE \(column) IN (\(placeholders))
                  AND +dictionary IN (\(dictPlaceholders));
                """
                try withStatementLocked(sql) { stmt in
                    var idx: Int32 = 1
                    for cand in uniqueCandidates {
                        bindText(stmt, index: idx, value: cand)
                        idx += 1
                    }
                    for dict in dictList {
                        bindText(stmt, index: idx, value: dict)
                        idx += 1
                    }
                    while true {
                        let rc = sqlite3_step(stmt)
                        if rc == SQLITE_ROW {
                            let row = decodeTermRow(stmt)
                            byID[row.id] = row
                        } else if rc == SQLITE_DONE {
                            break
                        } else {
                            throw DatabaseError.stepFailed(lastErrorMessageLocked())
                        }
                    }
                }
            }

            return Array(byID.values)
        }
    }

    public func findTermsPrefix(
        prefix: String,
        enabledDictionaries: Set<String>,
        limit: Int = 60
    ) throws -> [RawTermRow] {
        guard !prefix.isEmpty, !enabledDictionaries.isEmpty else { return [] }
        let dictList = Array(enabledDictionaries)
        let dictPlaceholders = Array(repeating: "?", count: dictList.count).joined(separator: ",")
        let lowerBound = prefix
        let upperBound = prefix + "\u{10FFFF}"

        return try queue.sync {
            var byID: [Int64: RawTermRow] = [:]
            for column in ["expression", "reading"] {
                let sql = """
                SELECT id, dictionary, expression, reading, definition_tags, term_tags, rules, score, glossary_json
                FROM terms
                WHERE \(column) >= ? AND \(column) < ?
                  AND +dictionary IN (\(dictPlaceholders))
                LIMIT ?;
                """
                try withStatementLocked(sql) { stmt in
                    bindText(stmt, index: 1, value: lowerBound)
                    bindText(stmt, index: 2, value: upperBound)
                    var idx: Int32 = 3
                    for dict in dictList {
                        bindText(stmt, index: idx, value: dict)
                        idx += 1
                    }
                    sqlite3_bind_int64(stmt, idx, Int64(limit))
                    while true {
                        let rc = sqlite3_step(stmt)
                        if rc == SQLITE_ROW {
                            let row = decodeTermRow(stmt)
                            byID[row.id] = row
                        } else if rc == SQLITE_DONE {
                            break
                        } else {
                            throw DatabaseError.stepFailed(lastErrorMessageLocked())
                        }
                    }
                }
            }
            return Array(byID.values)
        }
    }

    public func findTermMeta(
        expressions: [String],
        enabledDictionaries: Set<String>
    ) throws -> [RawTermMetaRow] {
        guard !expressions.isEmpty, !enabledDictionaries.isEmpty else { return [] }
        let uniqueExprs = Array(Set(expressions))
        let dictList = Array(enabledDictionaries)

        return try queue.sync {
            let exprPlaceholders = Array(repeating: "?", count: uniqueExprs.count).joined(separator: ",")
            let dictPlaceholders = Array(repeating: "?", count: dictList.count).joined(separator: ",")
            let sql = """
            SELECT dictionary, expression, mode, data_json
            FROM term_meta
            WHERE expression IN (\(exprPlaceholders))
              AND +dictionary IN (\(dictPlaceholders));
            """
            var rows: [RawTermMetaRow] = []
            try withStatementLocked(sql) { stmt in
                var idx: Int32 = 1
                for expr in uniqueExprs {
                    bindText(stmt, index: idx, value: expr)
                    idx += 1
                }
                for dict in dictList {
                    bindText(stmt, index: idx, value: dict)
                    idx += 1
                }
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        rows.append(
                            RawTermMetaRow(
                                dictionary: columnText(stmt, index: 0) ?? "",
                                expression: columnText(stmt, index: 1) ?? "",
                                mode: columnText(stmt, index: 2) ?? "",
                                dataJSON: columnText(stmt, index: 3) ?? "{}"
                            )
                        )
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw DatabaseError.stepFailed(lastErrorMessageLocked())
                    }
                }
            }
            return rows
        }
    }

    public func findKanji(
        characters: [String],
        enabledDictionaries: Set<String>
    ) throws -> (kanji: [RawKanjiRow], meta: [RawTermMetaRow]) {
        guard !characters.isEmpty, !enabledDictionaries.isEmpty else { return ([], []) }
        let uniqueChars = Array(Set(characters))
        let dictList = Array(enabledDictionaries)

        return try queue.sync {
            let charPlaceholders = Array(repeating: "?", count: uniqueChars.count).joined(separator: ",")
            let dictPlaceholders = Array(repeating: "?", count: dictList.count).joined(separator: ",")

            let kanjiSQL = """
            SELECT dictionary, character, onyomi, kunyomi, tags, meanings_json, stats_json
            FROM kanji
            WHERE character IN (\(charPlaceholders))
              AND +dictionary IN (\(dictPlaceholders));
            """
            var kanjiRows: [RawKanjiRow] = []
            try withStatementLocked(kanjiSQL) { stmt in
                var idx: Int32 = 1
                for ch in uniqueChars {
                    bindText(stmt, index: idx, value: ch)
                    idx += 1
                }
                for dict in dictList {
                    bindText(stmt, index: idx, value: dict)
                    idx += 1
                }
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        kanjiRows.append(
                            RawKanjiRow(
                                dictionary: columnText(stmt, index: 0) ?? "",
                                character: columnText(stmt, index: 1) ?? "",
                                onyomi: columnText(stmt, index: 2) ?? "",
                                kunyomi: columnText(stmt, index: 3) ?? "",
                                tags: columnText(stmt, index: 4) ?? "",
                                meaningsJSON: columnText(stmt, index: 5) ?? "[]",
                                statsJSON: columnText(stmt, index: 6) ?? "{}"
                            )
                        )
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw DatabaseError.stepFailed(lastErrorMessageLocked())
                    }
                }
            }

            let metaSQL = """
            SELECT dictionary, character, mode, data_json
            FROM kanji_meta
            WHERE character IN (\(charPlaceholders))
              AND +dictionary IN (\(dictPlaceholders));
            """
            var metaRows: [RawTermMetaRow] = []
            try withStatementLocked(metaSQL) { stmt in
                var idx: Int32 = 1
                for ch in uniqueChars {
                    bindText(stmt, index: idx, value: ch)
                    idx += 1
                }
                for dict in dictList {
                    bindText(stmt, index: idx, value: dict)
                    idx += 1
                }
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        metaRows.append(
                            RawTermMetaRow(
                                dictionary: columnText(stmt, index: 0) ?? "",
                                expression: columnText(stmt, index: 1) ?? "",
                                mode: columnText(stmt, index: 2) ?? "",
                                dataJSON: columnText(stmt, index: 3) ?? "{}"
                            )
                        )
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw DatabaseError.stepFailed(lastErrorMessageLocked())
                    }
                }
            }

            return (kanjiRows, metaRows)
        }
    }

    public func fetchTagCatalog(forDictionaries dicts: Set<String>) throws -> [String: YomitanTagInfo] {
        guard !dicts.isEmpty else { return [:] }
        let dictList = Array(dicts)
        return try queue.sync {
            let placeholders = Array(repeating: "?", count: dictList.count).joined(separator: ",")
            let sql = """
            SELECT dictionary, name, category, sort_order, notes, score
            FROM tag_meta
            WHERE dictionary IN (\(placeholders));
            """
            var map: [String: YomitanTagInfo] = [:]
            try withStatementLocked(sql) { stmt in
                for (i, dict) in dictList.enumerated() {
                    bindText(stmt, index: Int32(i + 1), value: dict)
                }
                while true {
                    let rc = sqlite3_step(stmt)
                    if rc == SQLITE_ROW {
                        let dict = columnText(stmt, index: 0) ?? ""
                        let name = columnText(stmt, index: 1) ?? ""
                        let category = columnText(stmt, index: 2) ?? ""
                        let sortOrder = Int(sqlite3_column_int64(stmt, 3))
                        let notes = columnText(stmt, index: 4) ?? ""
                        let score = Int(sqlite3_column_int64(stmt, 5))
                        map["\(dict)#\(name)"] = YomitanTagInfo(
                            dictionary: dict,
                            name: name,
                            category: category,
                            sortOrder: sortOrder,
                            notes: notes,
                            score: score
                        )
                    } else if rc == SQLITE_DONE {
                        break
                    } else {
                        throw DatabaseError.stepFailed(lastErrorMessageLocked())
                    }
                }
            }
            return map
        }
    }

    // MARK: - Internal Helpers

    public static func sanitizeDirectoryName(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        return title.components(separatedBy: invalid).joined(separator: "_")
    }

    private static func parseSummaryCounts(_ json: String) -> (terms: Int, meta: Int, kanji: Int) {
        guard let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (0, 0, 0)
        }
        let terms = ((dict["terms"] as? [String: Any])?["total"] as? NSNumber)?.intValue ?? 0
        let meta = ((dict["termMeta"] as? [String: Any])?["total"] as? NSNumber)?.intValue ?? 0
        let kanji = ((dict["kanji"] as? [String: Any])?["total"] as? NSNumber)?.intValue ?? 0
        return (terms, meta, kanji)
    }

    private func decodeTermRow(_ stmt: OpaquePointer) -> RawTermRow {
        RawTermRow(
            id: sqlite3_column_int64(stmt, 0),
            dictionary: columnText(stmt, index: 1) ?? "",
            expression: columnText(stmt, index: 2) ?? "",
            reading: columnText(stmt, index: 3) ?? "",
            definitionTags: columnText(stmt, index: 4) ?? "",
            termTags: columnText(stmt, index: 5) ?? "",
            rules: columnText(stmt, index: 6) ?? "",
            score: Int(sqlite3_column_int64(stmt, 7)),
            glossaryJSON: columnText(stmt, index: 8) ?? "[]"
        )
    }

    private func migrateLocked() throws {
        let schemaSQL = """
        CREATE TABLE IF NOT EXISTS dictionaries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL UNIQUE,
            revision TEXT NOT NULL,
            sequenced INTEGER NOT NULL DEFAULT 0,
            version INTEGER NOT NULL DEFAULT 3,
            import_date REAL NOT NULL,
            prefix_wildcards_supported INTEGER NOT NULL DEFAULT 1,
            author TEXT,
            url TEXT,
            description TEXT,
            attribution TEXT,
            frequency_mode TEXT,
            source_language TEXT,
            target_language TEXT,
            is_updatable INTEGER NOT NULL DEFAULT 0,
            index_url TEXT,
            download_url TEXT,
            counts_json TEXT NOT NULL,
            styles TEXT NOT NULL DEFAULT '',
            import_success INTEGER NOT NULL DEFAULT 0,
            enabled INTEGER NOT NULL DEFAULT 1,
            priority INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS terms (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            dictionary TEXT NOT NULL,
            expression TEXT NOT NULL,
            reading TEXT NOT NULL,
            expression_reverse TEXT NOT NULL DEFAULT '',
            reading_reverse TEXT NOT NULL DEFAULT '',
            definition_tags TEXT NOT NULL DEFAULT '',
            term_tags TEXT NOT NULL DEFAULT '',
            rules TEXT NOT NULL DEFAULT '',
            score INTEGER NOT NULL DEFAULT 0,
            sequence INTEGER NOT NULL DEFAULT -1,
            glossary_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS term_meta (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            dictionary TEXT NOT NULL,
            expression TEXT NOT NULL,
            mode TEXT NOT NULL,
            data_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS kanji (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            dictionary TEXT NOT NULL,
            character TEXT NOT NULL,
            onyomi TEXT NOT NULL DEFAULT '',
            kunyomi TEXT NOT NULL DEFAULT '',
            tags TEXT NOT NULL DEFAULT '',
            meanings_json TEXT NOT NULL,
            stats_json TEXT NOT NULL DEFAULT '{}'
        );

        CREATE TABLE IF NOT EXISTS kanji_meta (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            dictionary TEXT NOT NULL,
            character TEXT NOT NULL,
            mode TEXT NOT NULL,
            data_json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS tag_meta (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            dictionary TEXT NOT NULL,
            name TEXT NOT NULL,
            category TEXT NOT NULL DEFAULT '',
            sort_order INTEGER NOT NULL DEFAULT 0,
            notes TEXT NOT NULL DEFAULT '',
            score INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS media (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            dictionary TEXT NOT NULL,
            path TEXT NOT NULL,
            media_type TEXT NOT NULL,
            width INTEGER NOT NULL DEFAULT 0,
            height INTEGER NOT NULL DEFAULT 0,
            file_path TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_terms_expression ON terms(expression);
        CREATE INDEX IF NOT EXISTS idx_terms_reading ON terms(reading);
        CREATE INDEX IF NOT EXISTS idx_terms_expression_reverse ON terms(expression_reverse);
        CREATE INDEX IF NOT EXISTS idx_terms_reading_reverse ON terms(reading_reverse);
        CREATE INDEX IF NOT EXISTS idx_terms_sequence ON terms(dictionary, sequence);
        CREATE INDEX IF NOT EXISTS idx_terms_dictionary ON terms(dictionary);
        CREATE INDEX IF NOT EXISTS idx_term_meta_expression ON term_meta(expression);
        CREATE INDEX IF NOT EXISTS idx_term_meta_dictionary ON term_meta(dictionary);
        CREATE INDEX IF NOT EXISTS idx_kanji_character ON kanji(character);
        CREATE INDEX IF NOT EXISTS idx_kanji_dictionary ON kanji(dictionary);
        CREATE INDEX IF NOT EXISTS idx_kanji_meta_character ON kanji_meta(character);
        CREATE INDEX IF NOT EXISTS idx_kanji_meta_dictionary ON kanji_meta(dictionary);
        CREATE INDEX IF NOT EXISTS idx_tag_meta_dict_name ON tag_meta(dictionary, name);
        CREATE INDEX IF NOT EXISTS idx_media_dict_path ON media(dictionary, path);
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
        sqlite3_bind_text(stmt, index, value, -1, yomitanSqliteTransient)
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
