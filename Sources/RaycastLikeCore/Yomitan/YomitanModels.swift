import Foundation

/// Summary metadata for an imported Yomitan dictionary stored in the `dictionaries` table.
public struct YomitanDictionarySummary: Sendable, Equatable {
    public let id: Int64
    public let title: String
    public let revision: String
    public let sequenced: Bool
    public let version: Int
    public let importDate: Date
    public let author: String?
    public let description: String?
    public let termCount: Int
    public let termMetaCount: Int
    public let kanjiCount: Int
    public let enabled: Bool
    public let priority: Int

    public init(
        id: Int64,
        title: String,
        revision: String,
        sequenced: Bool,
        version: Int,
        importDate: Date,
        author: String?,
        description: String?,
        termCount: Int,
        termMetaCount: Int,
        kanjiCount: Int,
        enabled: Bool,
        priority: Int
    ) {
        self.id = id
        self.title = title
        self.revision = revision
        self.sequenced = sequenced
        self.version = version
        self.importDate = importDate
        self.author = author
        self.description = description
        self.termCount = termCount
        self.termMetaCount = termMetaCount
        self.kanjiCount = kanjiCount
        self.enabled = enabled
        self.priority = priority
    }
}

/// Tag metadata loaded from `tag_meta` for coloring and expanding part-of-speech / term badges.
public struct YomitanTagInfo: Sendable, Equatable {
    public let dictionary: String
    public let name: String
    public let category: String
    public let sortOrder: Int
    public let notes: String
    public let score: Int
}

/// A single pitch accent pattern for a reading (`position` = downstep mora index; `0` = Heiban).
public struct YomitanPitchPattern: Sendable, Equatable {
    public let dictionary: String
    public let reading: String
    public let position: Int
    public let tags: [String]
    public let nasalPositions: [Int]
    public let devoicePositions: [Int]

    public var patternName: String {
        if position == 0 { return "平板" }
        if position == 1 { return "頭高" }
        return "中高/尾高"
    }
}

/// Frequency ranking badge for a term or kanji.
public struct YomitanFrequencyInfo: Sendable, Equatable {
    public let dictionary: String
    public let displayValue: String
    public let numericValue: Double?
}

/// A single dictionary definition block belonging to a headword + reading entry.
public struct YomitanDefinitionBlock: Sendable, Equatable {
    public let id: Int64
    public let dictionary: String
    public let expression: String
    public let reading: String
    public let definitionTags: [String]
    public let termTags: [String]
    public let rules: String
    public let score: Int
    public let glossaryLines: [String]
    public let attributions: [String]

    public init(
        id: Int64,
        dictionary: String,
        expression: String,
        reading: String,
        definitionTags: [String],
        termTags: [String],
        rules: String,
        score: Int,
        glossaryLines: [String],
        attributions: [String] = []
    ) {
        self.id = id
        self.dictionary = dictionary
        self.expression = expression
        self.reading = reading
        self.definitionTags = definitionTags
        self.termTags = termTags
        self.rules = rules
        self.score = score
        self.glossaryLines = glossaryLines
        self.attributions = attributions
    }
}

/// Grouped, information-rich term entry displayed in the Yomitan viewer.
public struct YomitanTermResult: Sendable, Equatable {
    public let expression: String
    public let reading: String
    public let matchedSurface: String
    public let deinflectionReasons: [String]
    public let definitions: [YomitanDefinitionBlock]
    public let frequencies: [YomitanFrequencyInfo]
    public let pitches: [YomitanPitchPattern]
    public let allTags: [String]
    public let bestFrequencyRank: Double?
    public let isExactSurfaceMatch: Bool

    public var id: String { "\(expression)#\(reading)" }
}

/// Kanji character breakdown extracted from the `kanji` and `kanji_meta` tables.
public struct YomitanKanjiResult: Sendable, Equatable {
    public let character: String
    public let dictionary: String
    public let onyomi: [String]
    public let kunyomi: [String]
    public let meanings: [String]
    public let stats: [String: String]
    public let frequencies: [YomitanFrequencyInfo]
}

/// A token produced when segmenting a multi-word Japanese OCR string or sentence.
public struct YomitanSentenceToken: Sendable, Equatable {
    public let surface: String
    public let reading: String
    public let baseExpression: String
    public let results: [YomitanTermResult]
}

/// Full outcome of a Yomitan query, including matched terms, sentence tokens (if segmented),
/// and kanji breakdown for characters in the top match or query.
public struct YomitanLookupOutcome: Sendable, Equatable {
    public let query: String
    public let terms: [YomitanTermResult]
    public let tokens: [YomitanSentenceToken]
    public let kanji: [YomitanKanjiResult]
    public let tagCatalog: [String: YomitanTagInfo]
    public let hasEnabledDictionaries: Bool
}

// MARK: - JSON Parsing Helpers (Glossary & Meta)

/// Converts Yomitan `glossary_json`, `term_meta.data_json`, and `kanji` JSON payloads
/// into clean human-readable lines and structured metadata without requiring a WebView.
public enum YomitanGlossaryParser {
    public struct ParsedGlossary: Sendable, Equatable {
        public let lines: [String]
        public let attributions: [String]
    }

    public static func parseGlossary(fromJSON jsonString: String) -> ParsedGlossary {
        guard let data = jsonString.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            return ParsedGlossary(lines: [], attributions: [])
        }

        var lines: [String] = []
        var attributions: [String] = []
        var seenAttrs = Set<String>()
        for item in array {
            extractGlossaryItem(item, into: &lines, attributions: &attributions, seenAttrs: &seenAttrs)
        }
        return ParsedGlossary(lines: deduplicateConsecutiveEmpty(lines), attributions: attributions)
    }

    public static func parseGlossaryLines(fromJSON jsonString: String) -> [String] {
        parseGlossary(fromJSON: jsonString).lines
    }

    public static func parseFrequency(dictionary: String, readingFilter: String?, dataJSON: String) -> YomitanFrequencyInfo? {
        guard let data = dataJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }

        if let num = obj as? NSNumber {
            let val = num.doubleValue
            return YomitanFrequencyInfo(
                dictionary: dictionary,
                displayValue: formatFreqNumber(val),
                numericValue: val
            )
        }

        if let str = obj as? String {
            return parseFrequencyValue(dictionary: dictionary, value: str)
        }

        guard let dict = obj as? [String: Any] else { return nil }

        // Reading-scoped frequency entry: { "reading": "...", "frequency": ... }
        if let entryReading = dict["reading"] as? String {
            if let filter = readingFilter, !filter.isEmpty, entryReading != filter {
                return nil
            }
            if let inner = dict["frequency"] {
                return parseFrequencyValue(dictionary: dictionary, value: inner)
            }
        }

        return parseFrequencyValue(dictionary: dictionary, value: dict)
    }

    public static func parsePitches(dictionary: String, readingFilter: String?, dataJSON: String) -> [YomitanPitchPattern] {
        guard let data = dataJSON.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reading = dict["reading"] as? String,
              let rawPitches = dict["pitches"] as? [[String: Any]] else {
            return []
        }

        if let filter = readingFilter, !filter.isEmpty, reading != filter {
            return []
        }

        return rawPitches.compactMap { item -> YomitanPitchPattern? in
            guard let pos = (item["position"] as? NSNumber)?.intValue else { return nil }
            let tags = item["tags"] as? [String] ?? []
            let nasal = intArray(item["nasal"])
            let devoice = intArray(item["devoice"])
            return YomitanPitchPattern(
                dictionary: dictionary,
                reading: reading,
                position: pos,
                tags: tags,
                nasalPositions: nasal,
                devoicePositions: devoice
            )
        }
    }

    // MARK: - Private Helpers

    private static func parseFrequencyValue(dictionary: String, value: Any) -> YomitanFrequencyInfo? {
        if let num = value as? NSNumber {
            let val = num.doubleValue
            return YomitanFrequencyInfo(dictionary: dictionary, displayValue: formatFreqNumber(val), numericValue: val)
        }
        if let str = value as? String {
            return YomitanFrequencyInfo(dictionary: dictionary, displayValue: str, numericValue: Double(str))
        }
        if let dict = value as? [String: Any] {
            let numeric = (dict["value"] as? NSNumber)?.doubleValue
            let display = (dict["displayValue"] as? String) ?? numeric.map(formatFreqNumber)
            if let display {
                return YomitanFrequencyInfo(dictionary: dictionary, displayValue: display, numericValue: numeric)
            }
        }
        return nil
    }

    private static func formatFreqNumber(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }

    private static func intArray(_ raw: Any?) -> [Int] {
        if let arr = raw as? [NSNumber] {
            return arr.map(\.intValue)
        }
        if let num = raw as? NSNumber {
            return [num.intValue]
        }
        return []
    }

    private static func extractGlossaryItem(
        _ item: Any,
        into lines: inout [String],
        attributions: inout [String],
        seenAttrs: inout Set<String>
    ) {
        if let text = item as? String {
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { lines.append(trimmed) }
            }
            return
        }

        if let tuple = item as? [Any], let baseForm = tuple.first as? String {
            if tuple.count > 1, let rules = tuple[1] as? [String], !rules.isEmpty {
                lines.append("→ Form of \(baseForm) (\(rules.joined(separator: ", ")))")
            } else {
                lines.append("→ Form of \(baseForm)")
            }
            return
        }

        guard let dict = item as? [String: Any], let type = dict["type"] as? String else {
            return
        }

        switch type {
        case "text":
            if let text = dict["text"] as? String {
                extractGlossaryItem(text, into: &lines, attributions: &attributions, seenAttrs: &seenAttrs)
            }
        case "structured-content":
            if let content = dict["content"] {
                var buffer = ""
                renderStructured(
                    content,
                    into: &buffer,
                    lines: &lines,
                    attributions: &attributions,
                    seenAttrs: &seenAttrs,
                    inList: false
                )
                flushBuffer(&buffer, into: &lines)
            }
        case "image":
            let label = (dict["alt"] as? String) ?? (dict["title"] as? String) ?? (dict["path"] as? String) ?? "Image"
            lines.append("[\(label)]")
        default:
            break
        }
    }

    private static let tagDataContents: Set<String> = [
        "part-of-speech-info", "misc-info", "field-info", "dialect-info"
    ]
    private static let attributionDataContents: Set<String> = [
        "attribution", "attribution-footnote", "graphic-attribution"
    ]
    private static let labelDataContents: Set<String> = [
        "forms-label", "sense-note-label", "info-gloss-label", "reference-label"
    ]

    private static func isInlineTagNode(_ node: Any) -> Bool {
        guard let dict = node as? [String: Any],
              let data = dict["data"] as? [String: Any] else {
            return false
        }
        if let contentType = data["content"] as? String, tagDataContents.contains(contentType) {
            return true
        }
        if (data["class"] as? String) == "tag" {
            return true
        }
        return false
    }

    private static func extractPlainText(_ node: Any) -> String {
        if let str = node as? String { return str }
        if let arr = node as? [Any] {
            return arr.map(extractPlainText).joined()
        }
        guard let dict = node as? [String: Any] else { return "" }
        let tag = (dict["tag"] as? String) ?? ""
        if tag == "rp" || tag == "rt" { return "" }
        return dict["content"].map(extractPlainText) ?? ""
    }

    private static func renderStructured(
        _ node: Any,
        into buffer: inout String,
        lines: inout [String],
        attributions: inout [String],
        seenAttrs: inout Set<String>,
        inList: Bool
    ) {
        if let str = node as? String {
            buffer.append(str)
            return
        }
        if let arr = node as? [Any] {
            var pendingTags: [String] = []
            func flushPendingTags() {
                guard !pendingTags.isEmpty else { return }
                let joined = pendingTags.joined(separator: " · ")
                pendingTags.removeAll(keepingCapacity: true)
                flushBuffer(&buffer, into: &lines)
                lines.append("[\(joined)]")
            }

            for child in arr {
                if isInlineTagNode(child) {
                    let text = extractPlainText(child).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        pendingTags.append(text)
                    }
                } else {
                    flushPendingTags()
                    renderStructured(
                        child,
                        into: &buffer,
                        lines: &lines,
                        attributions: &attributions,
                        seenAttrs: &seenAttrs,
                        inList: inList
                    )
                }
            }
            flushPendingTags()
            return
        }
        guard let dict = node as? [String: Any] else { return }

        let dataContent = (dict["data"] as? [String: Any])?["content"] as? String
        if let dataContent, attributionDataContents.contains(dataContent) {
            let attrText = extractPlainText(dict).trimmingCharacters(in: .whitespacesAndNewlines)
            if !attrText.isEmpty && seenAttrs.insert(attrText).inserted {
                attributions.append(attrText)
            }
            return
        }

        if let dataContent, tagDataContents.contains(dataContent) || ((dict["data"] as? [String: Any])?["class"] as? String) == "tag" {
            let text = extractPlainText(dict).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                flushBuffer(&buffer, into: &lines)
                lines.append("[\(text)]")
            }
            return
        }

        if let dataContent, labelDataContents.contains(dataContent) {
            let text = extractPlainText(dict).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                if !buffer.isEmpty && !buffer.hasSuffix(" ") {
                    buffer.append(" ")
                }
                buffer.append("\(text): ")
            }
            return
        }

        if dataContent == "example-sentence-a" {
            flushBuffer(&buffer, into: &lines)
            var exBuf = ""
            if let content = dict["content"] {
                renderStructured(content, into: &exBuf, lines: &lines, attributions: &attributions, seenAttrs: &seenAttrs, inList: false)
            }
            let cleaned = exBuf.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                lines.append("例: \(cleaned)")
            }
            return
        }

        if dataContent == "example-sentence-b" {
            flushBuffer(&buffer, into: &lines)
            var exBuf = ""
            if let content = dict["content"] {
                renderStructured(content, into: &exBuf, lines: &lines, attributions: &attributions, seenAttrs: &seenAttrs, inList: false)
            }
            let cleaned = exBuf.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                lines.append("   \(cleaned)")
            }
            return
        }

        let tag = (dict["tag"] as? String) ?? ""
        switch tag {
        case "br":
            flushBuffer(&buffer, into: &lines)
            return
        case "rp", "rt":
            // Omit furigana annotations inline to keep Jitendex/monolingual definitions crisp and readable.
            return
        case "img":
            if let alt = (dict["alt"] as? String) ?? (dict["title"] as? String), !alt.isEmpty {
                buffer.append("[\(alt)]")
            }
            return
        case "li":
            flushBuffer(&buffer, into: &lines)
            var liBuf = ""
            if let content = dict["content"] {
                renderStructured(content, into: &liBuf, lines: &lines, attributions: &attributions, seenAttrs: &seenAttrs, inList: true)
            }
            let trimmed = liBuf.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lines.append("• \(trimmed)")
            }
            return
        case "div", "p", "ul", "ol", "details", "summary", "tr":
            flushBuffer(&buffer, into: &lines)
            if let content = dict["content"] {
                renderStructured(content, into: &buffer, lines: &lines, attributions: &attributions, seenAttrs: &seenAttrs, inList: tag == "ul" || tag == "ol")
            }
            flushBuffer(&buffer, into: &lines)
            return
        case "td", "th":
            if !buffer.isEmpty && !buffer.hasSuffix(" ") {
                buffer.append(" · ")
            }
            if let content = dict["content"] {
                renderStructured(content, into: &buffer, lines: &lines, attributions: &attributions, seenAttrs: &seenAttrs, inList: inList)
            }
            return
        default:
            if let content = dict["content"] {
                renderStructured(content, into: &buffer, lines: &lines, attributions: &attributions, seenAttrs: &seenAttrs, inList: inList)
            }
        }
    }

    private static func flushBuffer(_ buffer: inout String, into lines: inout [String]) {
        let cleaned = buffer
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            lines.append(cleaned)
        }
        buffer = ""
    }

    private static func deduplicateConsecutiveEmpty(_ lines: [String]) -> [String] {
        lines.filter { !$0.isEmpty }
    }
}
