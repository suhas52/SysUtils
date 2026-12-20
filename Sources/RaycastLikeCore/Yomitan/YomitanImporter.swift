import Foundation

/// Progress update emitted during Yomitan `.zip` import.
public struct YomitanImportProgress: Sendable {
    public let phase: String
    public let current: Int
    public let total: Int
}

/// Errors thrown while importing a Yomitan `.zip` dictionary archive.
public enum YomitanImportError: Error, LocalizedError, Sendable {
    case unzipFailed(String)
    case missingIndexJSON
    case invalidIndexJSON(String)
    case dictionaryAlreadyExists(String)

    public var errorDescription: String? {
        switch self {
        case .unzipFailed(let detail): return "Failed to unzip archive: \(detail)"
        case .missingIndexJSON: return "Archive does not contain a root index.json"
        case .invalidIndexJSON(let detail): return "Invalid index.json: \(detail)"
        case .dictionaryAlreadyExists(let title): return "Dictionary \"\(title)\" is already imported"
        }
    }
}

/// Pure Swift Yomitan v1/v3 `.zip` dictionary importer.
///
/// Uses macOS `/usr/bin/unzip` to unpack the archive into a temporary directory, parses
/// `index.json`, `term_bank_*.json`, `term_meta_bank_*.json`, `kanji_bank_*.json`,
/// `kanji_meta_bank_*.json`, and `tag_bank_*.json`, and streams batched inserts into SQLite.
public enum YomitanImporter {
    private static let batchSize = 2000

    /// Imports a `.zip` Yomitan dictionary file into `database`.
    public static func importZip(
        at zipURL: URL,
        into database: YomitanDatabase,
        replaceExisting: Bool = true,
        onProgress: (@Sendable (YomitanImportProgress) -> Void)? = nil
    ) async throws -> YomitanDictionarySummary {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("yomitan-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        onProgress?(YomitanImportProgress(phase: "Extracting archive…", current: 0, total: 1))
        try await unzip(zipURL: zipURL, to: tempDir)

        return try await importExtractedDirectory(
            at: tempDir,
            into: database,
            replaceExisting: replaceExisting,
            onProgress: onProgress
        )
    }

    /// Imports an already-extracted Yomitan dictionary directory (useful for both zip import and unit tests).
    public static func importExtractedDirectory(
        at rootDir: URL,
        into database: YomitanDatabase,
        replaceExisting: Bool = true,
        onProgress: (@Sendable (YomitanImportProgress) -> Void)? = nil
    ) async throws -> YomitanDictionarySummary {
        let fm = FileManager.default
        let indexURL = rootDir.appendingPathComponent("index.json")
        guard fm.fileExists(atPath: indexURL.path) else {
            throw YomitanImportError.missingIndexJSON
        }

        let indexData = try Data(contentsOf: indexURL)
        guard let indexObj = try JSONSerialization.jsonObject(with: indexData) as? [String: Any],
              let title = indexObj["title"] as? String, !title.isEmpty,
              let revision = indexObj["revision"] as? String else {
            throw YomitanImportError.invalidIndexJSON("Missing title or revision")
        }

        let version = (indexObj["format"] as? NSNumber)?.intValue
            ?? (indexObj["version"] as? NSNumber)?.intValue
            ?? 3
        let sequenced = (indexObj["sequenced"] as? NSNumber)?.boolValue ?? false
        let author = indexObj["author"] as? String
        let url = indexObj["url"] as? String
        let description = indexObj["description"] as? String

        if try database.dictionaryExists(title: title) {
            if replaceExisting {
                try database.deleteDictionary(title: title)
            } else {
                throw YomitanImportError.dictionaryAlreadyExists(title)
            }
        }

        let allFiles = (try? fm.contentsOfDirectory(at: rootDir, includingPropertiesForKeys: nil)) ?? []
        let termFiles = sortedBankFiles(in: allFiles, prefix: "term_bank_")
        let termMetaFiles = sortedBankFiles(in: allFiles, prefix: "term_meta_bank_")
        let kanjiFiles = sortedBankFiles(in: allFiles, prefix: "kanji_bank_")
        let kanjiMetaFiles = sortedBankFiles(in: allFiles, prefix: "kanji_meta_bank_")
        let tagFiles = sortedBankFiles(in: allFiles, prefix: "tag_bank_")

        let totalSteps = max(1, termFiles.count + termMetaFiles.count + kanjiFiles.count + kanjiMetaFiles.count + tagFiles.count)
        var currentStep = 0

        let existingDicts = (try? database.getDictionaries()) ?? []
        let initialPriority = (existingDicts.map(\.priority).max() ?? 0) + 1

        try database.upsertDictionaryMetadata(
            title: title,
            revision: revision,
            sequenced: sequenced,
            version: version,
            author: author,
            url: url,
            description: description,
            countsJSON: "{}",
            importSuccess: false,
            priority: initialPriority
        )

        var termCount = 0
        var termMetaCount = 0
        var kanjiCount = 0
        var kanjiMetaCount = 0
        var tagCount = 0

        do {
            // 1. Tag metadata (including legacy index.json tagMeta)
            if let oldTags = indexObj["tagMeta"] as? [String: Any] {
                var legacyRows: [YomitanDatabase.TagInsertRow] = []
                for (name, val) in oldTags {
                    guard let dict = val as? [String: Any] else { continue }
                    legacyRows.append(
                        YomitanDatabase.TagInsertRow(
                            dictionary: title,
                            name: name,
                            category: dict["category"] as? String ?? "",
                            sortOrder: (dict["order"] as? NSNumber)?.intValue ?? 0,
                            notes: dict["notes"] as? String ?? "",
                            score: (dict["score"] as? NSNumber)?.intValue ?? 0
                        )
                    )
                }
                if !legacyRows.isEmpty {
                    try database.bulkInsertTags(legacyRows)
                    tagCount += legacyRows.count
                }
            }

            for fileURL in tagFiles {
                onProgress?(YomitanImportProgress(phase: "Importing tags (\(fileURL.lastPathComponent))", current: currentStep, total: totalSteps))
                if let array = try readJSONArray(at: fileURL) {
                    var batch: [YomitanDatabase.TagInsertRow] = []
                    batch.reserveCapacity(batchSize)
                    for item in array {
                        guard let row = item as? [Any], row.count >= 5,
                              let name = row[0] as? String else { continue }
                        batch.append(
                            YomitanDatabase.TagInsertRow(
                                dictionary: title,
                                name: name,
                                category: row[1] as? String ?? "",
                                sortOrder: (row[2] as? NSNumber)?.intValue ?? 0,
                                notes: row[3] as? String ?? "",
                                score: (row[4] as? NSNumber)?.intValue ?? 0
                            )
                        )
                        if batch.count >= batchSize {
                            try database.bulkInsertTags(batch)
                            tagCount += batch.count
                            batch.removeAll(keepingCapacity: true)
                        }
                    }
                    if !batch.isEmpty {
                        try database.bulkInsertTags(batch)
                        tagCount += batch.count
                    }
                }
                currentStep += 1
            }

            // 2. Term banks (v1 & v3)
            for fileURL in termFiles {
                onProgress?(YomitanImportProgress(phase: "Importing terms (\(fileURL.lastPathComponent))", current: currentStep, total: totalSteps))
                if let array = try readJSONArray(at: fileURL) {
                    var batch: [YomitanDatabase.TermInsertRow] = []
                    batch.reserveCapacity(batchSize)
                    for item in array {
                        guard let raw = item as? [Any], let parsed = parseTermRow(raw, version: version, dictionary: title) else {
                            continue
                        }
                        batch.append(parsed)
                        if batch.count >= batchSize {
                            try database.bulkInsertTerms(batch)
                            termCount += batch.count
                            batch.removeAll(keepingCapacity: true)
                        }
                    }
                    if !batch.isEmpty {
                        try database.bulkInsertTerms(batch)
                        termCount += batch.count
                    }
                }
                currentStep += 1
            }

            // 3. Term meta banks (freq, pitch, ipa)
            for fileURL in termMetaFiles {
                onProgress?(YomitanImportProgress(phase: "Importing metadata (\(fileURL.lastPathComponent))", current: currentStep, total: totalSteps))
                if let array = try readJSONArray(at: fileURL) {
                    var batch: [YomitanDatabase.TermMetaInsertRow] = []
                    batch.reserveCapacity(batchSize)
                    for item in array {
                        guard let raw = item as? [Any], raw.count >= 3,
                              let expr = raw[0] as? String,
                              let mode = raw[1] as? String else { continue }
                        let dataJSON = jsonString(from: raw[2]) ?? "{}"
                        batch.append(
                            YomitanDatabase.TermMetaInsertRow(
                                dictionary: title,
                                expression: expr,
                                mode: mode,
                                dataJSON: dataJSON
                            )
                        )
                        if batch.count >= batchSize {
                            try database.bulkInsertTermMeta(batch)
                            termMetaCount += batch.count
                            batch.removeAll(keepingCapacity: true)
                        }
                    }
                    if !batch.isEmpty {
                        try database.bulkInsertTermMeta(batch)
                        termMetaCount += batch.count
                    }
                }
                currentStep += 1
            }

            // 4. Kanji banks (v1 & v3)
            for fileURL in kanjiFiles {
                onProgress?(YomitanImportProgress(phase: "Importing kanji (\(fileURL.lastPathComponent))", current: currentStep, total: totalSteps))
                if let array = try readJSONArray(at: fileURL) {
                    var batch: [YomitanDatabase.KanjiInsertRow] = []
                    batch.reserveCapacity(batchSize)
                    for item in array {
                        guard let raw = item as? [Any], let parsed = parseKanjiRow(raw, version: version, dictionary: title) else {
                            continue
                        }
                        batch.append(parsed)
                        if batch.count >= batchSize {
                            try database.bulkInsertKanji(batch)
                            kanjiCount += batch.count
                            batch.removeAll(keepingCapacity: true)
                        }
                    }
                    if !batch.isEmpty {
                        try database.bulkInsertKanji(batch)
                        kanjiCount += batch.count
                    }
                }
                currentStep += 1
            }

            // 5. Kanji meta banks
            for fileURL in kanjiMetaFiles {
                onProgress?(YomitanImportProgress(phase: "Importing kanji metadata (\(fileURL.lastPathComponent))", current: currentStep, total: totalSteps))
                if let array = try readJSONArray(at: fileURL) {
                    var batch: [YomitanDatabase.KanjiMetaInsertRow] = []
                    batch.reserveCapacity(batchSize)
                    for item in array {
                        guard let raw = item as? [Any], raw.count >= 3,
                              let ch = raw[0] as? String,
                              let mode = raw[1] as? String else { continue }
                        let dataJSON = jsonString(from: raw[2]) ?? "{}"
                        batch.append(
                            YomitanDatabase.KanjiMetaInsertRow(
                                dictionary: title,
                                character: ch,
                                mode: mode,
                                dataJSON: dataJSON
                            )
                        )
                        if batch.count >= batchSize {
                            try database.bulkInsertKanjiMeta(batch)
                            kanjiMetaCount += batch.count
                            batch.removeAll(keepingCapacity: true)
                        }
                    }
                    if !batch.isEmpty {
                        try database.bulkInsertKanjiMeta(batch)
                        kanjiMetaCount += batch.count
                    }
                }
                currentStep += 1
            }

            let countsObj: [String: Any] = [
                "terms": ["total": termCount],
                "termMeta": ["total": termMetaCount],
                "kanji": ["total": kanjiCount],
                "kanjiMeta": ["total": kanjiMetaCount],
                "tagMeta": ["total": tagCount],
                "media": ["total": 0]
            ]
            let countsJSON = jsonString(from: countsObj) ?? "{}"

            try database.upsertDictionaryMetadata(
                title: title,
                revision: revision,
                sequenced: sequenced,
                version: version,
                author: author,
                url: url,
                description: description,
                countsJSON: countsJSON,
                importSuccess: true,
                priority: initialPriority
            )

            onProgress?(YomitanImportProgress(phase: "Import complete", current: totalSteps, total: totalSteps))
            let dicts = try database.getDictionaries()
            if let summary = dicts.first(where: { $0.title == title }) {
                return summary
            }
            return YomitanDictionarySummary(
                id: 0,
                title: title,
                revision: revision,
                sequenced: sequenced,
                version: version,
                importDate: Date(),
                author: author,
                description: description,
                termCount: termCount,
                termMetaCount: termMetaCount,
                kanjiCount: kanjiCount,
                enabled: true,
                priority: initialPriority
            )
        } catch {
            try? database.deleteDictionary(title: title)
            throw error
        }
    }

    // MARK: - Bank Parsing Helpers

    private static func sortedBankFiles(in files: [URL], prefix: String) -> [URL] {
        files.compactMap { url -> (Int, URL)? in
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), name.hasSuffix(".json") else { return nil }
            let numStr = String(name.dropFirst(prefix.count).dropLast(5))
            guard let num = Int(numStr) else { return nil }
            return (num, url)
        }
        .sorted { $0.0 < $1.0 }
        .map(\.1)
    }

    private static func readJSONArray(at url: URL) throws -> [Any]? {
        let data = try Data(contentsOf: url)
        return try JSONSerialization.jsonObject(with: data) as? [Any]
    }

    private static func parseTermRow(_ raw: [Any], version: Int, dictionary: String) -> YomitanDatabase.TermInsertRow? {
        if version == 1 {
            guard raw.count >= 6,
                  let expr = raw[0] as? String,
                  let readingRaw = raw[1] as? String else { return nil }
            let reading = readingRaw.isEmpty ? expr : readingRaw
            let defTags = raw[2] as? String ?? ""
            let rules = raw[3] as? String ?? ""
            let score = (raw[4] as? NSNumber)?.intValue ?? 0
            let glossary = Array(raw.dropFirst(5))
            let glossaryJSON = jsonString(from: glossary) ?? "[]"
            return YomitanDatabase.TermInsertRow(
                dictionary: dictionary,
                expression: expr,
                reading: reading,
                definitionTags: defTags,
                termTags: "",
                rules: rules,
                score: score,
                sequence: -1,
                glossaryJSON: glossaryJSON
            )
        } else {
            guard raw.count >= 8,
                  let expr = raw[0] as? String,
                  let readingRaw = raw[1] as? String else { return nil }
            let reading = readingRaw.isEmpty ? expr : readingRaw
            let defTags = raw[2] as? String ?? ""
            let rules = raw[3] as? String ?? ""
            let score = (raw[4] as? NSNumber)?.intValue ?? 0
            let glossaryJSON = jsonString(from: raw[5]) ?? "[]"
            let sequence = (raw[6] as? NSNumber)?.intValue ?? -1
            let termTags = raw[7] as? String ?? ""
            return YomitanDatabase.TermInsertRow(
                dictionary: dictionary,
                expression: expr,
                reading: reading,
                definitionTags: defTags,
                termTags: termTags,
                rules: rules,
                score: score,
                sequence: sequence,
                glossaryJSON: glossaryJSON
            )
        }
    }

    private static func parseKanjiRow(_ raw: [Any], version: Int, dictionary: String) -> YomitanDatabase.KanjiInsertRow? {
        if version == 1 {
            guard raw.count >= 5, let ch = raw[0] as? String else { return nil }
            let meanings = Array(raw.dropFirst(4))
            return YomitanDatabase.KanjiInsertRow(
                dictionary: dictionary,
                character: ch,
                onyomi: raw[1] as? String ?? "",
                kunyomi: raw[2] as? String ?? "",
                tags: raw[3] as? String ?? "",
                meaningsJSON: jsonString(from: meanings) ?? "[]",
                statsJSON: "{}"
            )
        } else {
            guard raw.count >= 6, let ch = raw[0] as? String else { return nil }
            return YomitanDatabase.KanjiInsertRow(
                dictionary: dictionary,
                character: ch,
                onyomi: raw[1] as? String ?? "",
                kunyomi: raw[2] as? String ?? "",
                tags: raw[3] as? String ?? "",
                meaningsJSON: jsonString(from: raw[4]) ?? "[]",
                statsJSON: jsonString(from: raw[5]) ?? "{}"
            )
        }
    }

    private static func jsonString(from object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let str = String(data: data, encoding: .utf8) else {
            // Handle primitive top-level values (e.g., plain number in term_meta)
            if let num = object as? NSNumber {
                return num.stringValue
            }
            if let str = object as? String,
               let data = try? JSONSerialization.data(withJSONObject: [str]),
               let arrStr = String(data: data, encoding: .utf8),
               arrStr.count >= 2 {
                return String(arrStr.dropFirst().dropLast())
            }
            return nil
        }
        return str
    }

    private static func unzip(zipURL: URL, to destination: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
                process.arguments = ["-qq", "-o", zipURL.path, "-d", destination.path]
                let errPipe = Pipe()
                process.standardOutput = FileHandle.nullDevice
                process.standardError = errPipe

                do {
                    try process.run()
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        let errMsg = String(data: errData, encoding: .utf8) ?? "Exit code \(process.terminationStatus)"
                        continuation.resume(throwing: YomitanImportError.unzipFailed(errMsg.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
