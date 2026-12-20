import Foundation

/// High-performance pure Swift lookup engine over ``YomitanDatabase``:
/// - Deinflects Japanese verbs/adjectives (`YomitanDeinflector`)
/// - Expands kana/romaji/full-width query variants (`YomitanJapanese`)
/// - Segments multi-word OCR sentences into clickable tokens
/// - Merges definitions, pitch accents, frequency ranks, tags, and kanji breakdowns
public final class YomitanLookupEngine: @unchecked Sendable {
    public let database: YomitanDatabase

    private let cacheLock = NSLock()
    private var cachedTagCatalog: [String: YomitanTagInfo]?

    public init(database: YomitanDatabase) {
        self.database = database
    }

    /// Invalidates cached tag metadata (call after importing, deleting, or toggling dictionaries).
    public func invalidateCaches() {
        cacheLock.lock()
        cachedTagCatalog = nil
        cacheLock.unlock()
    }

    /// Performs a full lookup for `rawQuery` across all enabled Yomitan dictionaries.
    public func lookup(_ rawQuery: String, maxResults: Int = 30) -> YomitanLookupOutcome {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let dicts = ((try? database.getDictionaries()) ?? []).filter(\.enabled)

        guard !dicts.isEmpty else {
            return YomitanLookupOutcome(
                query: query,
                terms: [],
                tokens: [],
                kanji: [],
                tagCatalog: [:],
                hasEnabledDictionaries: false
            )
        }

        guard !query.isEmpty else {
            return YomitanLookupOutcome(
                query: "",
                terms: [],
                tokens: [],
                kanji: [],
                tagCatalog: [:],
                hasEnabledDictionaries: true
            )
        }

        let enabledSet = Set(dicts.map(\.title))
        var dictPriority: [String: Int] = [:]
        for (idx, dict) in dicts.enumerated() {
            // Preserve priority order from getDictionaries()
            dictPriority[dict.title] = dicts.count - idx
        }

        let tagCatalog = loadTagCatalog(enabledDictionaries: enabledSet)

        // 1. Direct / deinflected lookup on the full query
        var terms = findTermsForPhrase(
            query,
            enabledSet: enabledSet,
            dictPriority: dictPriority,
            maxResults: maxResults
        )

        // 2. Sentence segmentation when OCR/query is longer than 1 character and either didn't match
        //    as a single word or is a multi-word phrase/sentence. Skip segmentation for short matched words.
        var tokens: [YomitanSentenceToken] = []
        let looksMultiWord = query.count >= 6 || query.contains(where: { $0.isWhitespace || isSentencePunctuation($0) })
        if query.count > 1 && (terms.isEmpty || looksMultiWord) {
            let segmented = segmentSentence(
                query,
                enabledSet: enabledSet,
                dictPriority: dictPriority
            )
            if segmented.count >= 2 || (terms.isEmpty && !segmented.isEmpty) {
                tokens = segmented
                if terms.isEmpty, let firstResults = segmented.first?.results {
                    terms = firstResults
                }
            }
        }

        // 3. Prefix fallback if exact/deinflected/segmentation found nothing (useful while typing)
        if terms.isEmpty && tokens.isEmpty {
            let variants = YomitanJapanese.generateLookupVariants(for: query)
            for variant in variants where !variant.isEmpty {
                if let prefixRows = try? database.findTermsPrefix(prefix: variant, enabledDictionaries: enabledSet, limit: 35),
                   !prefixRows.isEmpty {
                    let grouped = groupAndEnrich(
                        matchedRows: prefixRows.map {
                            (row: $0, matchedSurface: variant, reasons: [String](), exact: false)
                        },
                        enabledSet: enabledSet,
                        dictPriority: dictPriority,
                        maxResults: maxResults
                    )
                    if !grouped.isEmpty {
                        terms = grouped
                        break
                    }
                }
            }
        }

        // 4. Kanji breakdown for characters in top matched term + query
        let kanjiSource = (terms.first?.expression ?? "") + query
        let kanjiChars = Array(YomitanJapanese.extractUniqueKanji(from: kanjiSource).prefix(8))
        let kanji = fetchKanjiDetails(
            for: kanjiChars,
            enabledSet: enabledSet,
            dictPriority: dictPriority
        )

        return YomitanLookupOutcome(
            query: query,
            terms: terms,
            tokens: tokens,
            kanji: kanji,
            tagCatalog: tagCatalog,
            hasEnabledDictionaries: true
        )
    }

    // MARK: - Single Phrase Deinflecting Lookup

    private func findTermsForPhrase(
        _ phrase: String,
        enabledSet: Set<String>,
        dictPriority: [String: Int],
        maxResults: Int
    ) -> [YomitanTermResult] {
        let variants = YomitanJapanese.generateLookupVariants(for: phrase)
        guard !variants.isEmpty else { return [] }

        var candidateMap: [String: [DeinflectionCandidate]] = [:]
        var allTerms = Set<String>()

        for variant in variants {
            let deinflections = YomitanDeinflector.deinflect(variant)
            for cand in deinflections {
                candidateMap[cand.term, default: []].append(cand)
                allTerms.insert(cand.term)
            }
        }

        guard let rows = try? database.findTermsExact(
            candidates: Array(allTerms),
            enabledDictionaries: enabledSet
        ), !rows.isEmpty else {
            return []
        }

        var matched: [(row: YomitanDatabase.RawTermRow, matchedSurface: String, reasons: [String], exact: Bool)] = []
        for row in rows {
            let rowRules = YomitanRuleFlags.parse(row.rules)
            let exprCandidates = candidateMap[row.expression] ?? []
            let readCandidates = candidateMap[row.reading] ?? []

            var bestCandidate: DeinflectionCandidate?
            for cand in exprCandidates + readCandidates {
                // Validate conjugation rule compatibility if both candidate and dictionary row have rules.
                if !cand.requiredRules.isEmpty && !rowRules.isEmpty && rowRules.isDisjoint(with: cand.requiredRules) {
                    continue
                }
                if bestCandidate == nil || cand.reasons.count < bestCandidate!.reasons.count {
                    bestCandidate = cand
                }
            }

            if let bestCandidate {
                let isExact = bestCandidate.reasons.isEmpty
                matched.append((row, phrase, bestCandidate.reasons, isExact))
            }
        }

        return groupAndEnrich(
            matchedRows: matched,
            enabledSet: enabledSet,
            dictPriority: dictPriority,
            maxResults: maxResults
        )
    }

    // MARK: - Greedy Longest-Prefix Sentence Segmentation

    private func segmentSentence(
        _ text: String,
        enabledSet: Set<String>,
        dictPriority: [String: Int]
    ) -> [YomitanSentenceToken] {
        let chars = Array(YomitanJapanese.normalizeText(text))
        let maxScan = min(chars.count, 100)
        var tokens: [YomitanSentenceToken] = []
        var offset = 0

        while offset < maxScan && tokens.count < 24 {
            let ch = chars[offset]
            if ch.isWhitespace || isSentencePunctuation(ch) {
                offset += 1
                continue
            }

            let maxLen = min(12, maxScan - offset)
            var matchedToken: YomitanSentenceToken?

            // Collect candidate slices of length maxLen...1 and their deinflections into one batched query.
            var sliceInfos: [(length: Int, surface: String, hasKanji: Bool, candidateSet: [String: [DeinflectionCandidate]])] = []
            var batchedTerms = Set<String>()

            for len in stride(from: maxLen, through: 1, by: -1) {
                let slice = String(chars[offset..<(offset + len)])
                let variants = YomitanJapanese.generateLookupVariants(for: slice)
                let hasKanji = slice.unicodeScalars.contains { YomitanJapanese.isKanji($0) }
                var candMap: [String: [DeinflectionCandidate]] = [:]
                for variant in variants {
                    for cand in YomitanDeinflector.deinflect(variant, maxCandidates: 24) {
                        candMap[cand.term, default: []].append(cand)
                        batchedTerms.insert(cand.term)
                    }
                }
                sliceInfos.append((len, slice, hasKanji, candMap))
            }

            if let rows = try? database.findTermsExact(
                candidates: Array(batchedTerms),
                enabledDictionaries: enabledSet
            ), !rows.isEmpty {
                struct ScoredSliceMatch {
                    let length: Int
                    let surface: String
                    let isGeneralOrKanji: Bool
                    let maxDictPrio: Int
                    let maxScore: Int
                    let matches: [(row: YomitanDatabase.RawTermRow, matchedSurface: String, reasons: [String], exact: Bool)]
                }

                var candidates: [ScoredSliceMatch] = []
                for sliceInfo in sliceInfos {
                    var sliceMatches: [(row: YomitanDatabase.RawTermRow, matchedSurface: String, reasons: [String], exact: Bool)] = []
                    var hasNonNameMatch = false
                    var maxDictPrio = Int.min
                    var maxScore = Int.min

                    for row in rows {
                        let rowRules = YomitanRuleFlags.parse(row.rules)
                        let cands = (sliceInfo.candidateSet[row.expression] ?? []) + (sliceInfo.candidateSet[row.reading] ?? [])
                        var best: DeinflectionCandidate?
                        for cand in cands {
                            if !cand.requiredRules.isEmpty && !rowRules.isEmpty && rowRules.isDisjoint(with: cand.requiredRules) {
                                continue
                            }
                            if best == nil || cand.reasons.count < best!.reasons.count {
                                best = cand
                            }
                        }
                        if let best {
                            sliceMatches.append((row, sliceInfo.surface, best.reasons, best.reasons.isEmpty))
                            if !row.dictionary.localizedCaseInsensitiveContains("JMnedict") {
                                hasNonNameMatch = true
                            }
                            maxDictPrio = max(maxDictPrio, dictPriority[row.dictionary] ?? 0)
                            maxScore = max(maxScore, row.score)
                        }
                    }

                    if !sliceMatches.isEmpty {
                        // Prefer general-dictionary matches over kana-only proper-name (JMnedict) matches
                        // so names like `ことな` don't swallow `こと` + `ない` in normal sentences.
                        let isGeneralOrKanji = hasNonNameMatch || (sliceInfo.hasKanji && sliceInfo.length >= 2)
                        candidates.append(
                            ScoredSliceMatch(
                                length: sliceInfo.length,
                                surface: sliceInfo.surface,
                                isGeneralOrKanji: isGeneralOrKanji,
                                maxDictPrio: maxDictPrio,
                                maxScore: maxScore,
                                matches: sliceMatches
                            )
                        )
                    }
                }

                candidates.sort { lhs, rhs in
                    if lhs.isGeneralOrKanji != rhs.isGeneralOrKanji {
                        return lhs.isGeneralOrKanji
                    }
                    if lhs.length != rhs.length {
                        return lhs.length > rhs.length
                    }
                    if lhs.maxDictPrio != rhs.maxDictPrio {
                        return lhs.maxDictPrio > rhs.maxDictPrio
                    }
                    return lhs.maxScore > rhs.maxScore
                }

                for candidate in candidates {
                    let grouped = groupAndEnrich(
                        matchedRows: candidate.matches,
                        enabledSet: enabledSet,
                        dictPriority: dictPriority,
                        maxResults: 12
                    )
                    if let primary = grouped.first {
                        matchedToken = YomitanSentenceToken(
                            surface: candidate.surface,
                            reading: primary.reading,
                            baseExpression: primary.expression,
                            results: grouped
                        )
                        offset += candidate.length
                        break
                    }
                }
            }

            if let matchedToken {
                tokens.append(matchedToken)
            } else {
                offset += 1
            }
        }

        return tokens
    }

    private func isSentencePunctuation(_ ch: Character) -> Bool {
        let punct: Set<Character> = ["。", "、", "！", "？", "「", "」", "『", "』", "（", "）", "・", "…", ",", ".", "!", "?", "(", ")", "[", "]", "\"", "'", "：", ":"]
        return punct.contains(ch)
    }

    // MARK: - Grouping, Meta Enrichment & Ranking

    private func groupAndEnrich(
        matchedRows: [(row: YomitanDatabase.RawTermRow, matchedSurface: String, reasons: [String], exact: Bool)],
        enabledSet: Set<String>,
        dictPriority: [String: Int],
        maxResults: Int
    ) -> [YomitanTermResult] {
        guard !matchedRows.isEmpty else { return [] }

        struct GroupBucket {
            let expression: String
            let reading: String
            var matchedSurface: String
            var reasons: [String]
            var exact: Bool
            var rawRows: [YomitanDatabase.RawTermRow] = []
            var seenDefIDs = Set<Int64>()
        }

        var bucketsByKey: [String: GroupBucket] = [:]
        var expressionsToEnrich = Set<String>()

        for item in matchedRows {
            let row = item.row
            let key = "\(row.expression)#\(row.reading)"
            expressionsToEnrich.insert(row.expression)

            var bucket = bucketsByKey[key] ?? GroupBucket(
                expression: row.expression,
                reading: row.reading,
                matchedSurface: item.matchedSurface,
                reasons: item.reasons,
                exact: item.exact
            )

            if item.exact && !bucket.exact {
                bucket.exact = true
                bucket.reasons = []
            } else if item.reasons.count < bucket.reasons.count {
                bucket.reasons = item.reasons
            }

            if bucket.seenDefIDs.insert(row.id).inserted {
                bucket.rawRows.append(row)
            }
            bucketsByKey[key] = bucket
        }

        let metaRows = (try? database.findTermMeta(
            expressions: Array(expressionsToEnrich),
            enabledDictionaries: enabledSet
        )) ?? []

        var freqByExpr: [String: [YomitanDatabase.RawTermMetaRow]] = [:]
        var pitchByExpr: [String: [YomitanDatabase.RawTermMetaRow]] = [:]
        for meta in metaRows {
            if meta.mode == "freq" {
                freqByExpr[meta.expression, default: []].append(meta)
            } else if meta.mode == "pitch" {
                pitchByExpr[meta.expression, default: []].append(meta)
            }
        }

        struct RankedBucket {
            var bucket: GroupBucket
            let sortedRows: [YomitanDatabase.RawTermRow]
            let frequencies: [YomitanFrequencyInfo]
            let pitches: [YomitanPitchPattern]
            let bestFreq: Double?
            let topDictPrio: Int
            let topScore: Int
        }

        var ranked: [RankedBucket] = []
        ranked.reserveCapacity(bucketsByKey.count)

        for bucket in bucketsByKey.values {
            let sortedRows = bucket.rawRows.sorted { lhs, rhs in
                let pL = dictPriority[lhs.dictionary] ?? 0
                let pR = dictPriority[rhs.dictionary] ?? 0
                if pL != pR { return pL > pR }
                return lhs.score > rhs.score
            }

            var frequencies: [YomitanFrequencyInfo] = []
            for meta in freqByExpr[bucket.expression] ?? [] {
                if let freq = YomitanGlossaryParser.parseFrequency(
                    dictionary: meta.dictionary,
                    readingFilter: bucket.reading,
                    dataJSON: meta.dataJSON
                ) {
                    frequencies.append(freq)
                }
            }
            frequencies.sort { (dictPriority[$0.dictionary] ?? 0) > (dictPriority[$1.dictionary] ?? 0) }

            var pitches: [YomitanPitchPattern] = []
            var seenPitchKeys = Set<String>()
            for meta in pitchByExpr[bucket.expression] ?? [] {
                let parsed = YomitanGlossaryParser.parsePitches(
                    dictionary: meta.dictionary,
                    readingFilter: bucket.reading,
                    dataJSON: meta.dataJSON
                )
                for p in parsed {
                    let pKey = "\(p.reading)#\(p.position)"
                    if seenPitchKeys.insert(pKey).inserted {
                        pitches.append(p)
                    }
                }
            }

            let bestFreq = frequencies.compactMap(\.numericValue).min()
            let topDictPrio = dictPriority[sortedRows.first?.dictionary ?? ""] ?? 0
            let topScore = sortedRows.first?.score ?? 0
            ranked.append(
                RankedBucket(
                    bucket: bucket,
                    sortedRows: sortedRows,
                    frequencies: frequencies,
                    pitches: pitches,
                    bestFreq: bestFreq,
                    topDictPrio: topDictPrio,
                    topScore: topScore
                )
            )
        }

        ranked.sort { lhs, rhs in
            if lhs.bucket.exact != rhs.bucket.exact {
                return lhs.bucket.exact
            }
            if lhs.bucket.reasons.count != rhs.bucket.reasons.count {
                return lhs.bucket.reasons.count < rhs.bucket.reasons.count
            }
            switch (lhs.bestFreq, rhs.bestFreq) {
            case let (l?, r?) where l != r:
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                break
            }
            if lhs.topDictPrio != rhs.topDictPrio {
                return lhs.topDictPrio > rhs.topDictPrio
            }
            return lhs.topScore > rhs.topScore
        }

        // Parse glossary JSON only for the surviving top entries to keep large dictionary lookups fast.
        return ranked.prefix(maxResults).map { entry in
            var definitions: [YomitanDefinitionBlock] = []
            definitions.reserveCapacity(entry.sortedRows.count)

            var allTags: [String] = []
            var seenTags = Set<String>()

            for row in entry.sortedRows {
                let defTags = row.definitionTags.split(separator: " ").map(String.init)
                let termTags = row.termTags.split(separator: " ").map(String.init)
                for t in termTags + defTags where !t.isEmpty && seenTags.insert(t).inserted {
                    allTags.append(t)
                }
                let parsed = YomitanGlossaryParser.parseGlossary(fromJSON: row.glossaryJSON)
                definitions.append(
                    YomitanDefinitionBlock(
                        id: row.id,
                        dictionary: row.dictionary,
                        expression: row.expression,
                        reading: row.reading,
                        definitionTags: defTags,
                        termTags: termTags,
                        rules: row.rules,
                        score: row.score,
                        glossaryLines: parsed.lines,
                        attributions: parsed.attributions
                    )
                )
            }

            return YomitanTermResult(
                expression: entry.bucket.expression,
                reading: entry.bucket.reading,
                matchedSurface: entry.bucket.matchedSurface,
                deinflectionReasons: entry.bucket.reasons,
                definitions: definitions,
                frequencies: entry.frequencies,
                pitches: entry.pitches,
                allTags: allTags,
                bestFrequencyRank: entry.bestFreq,
                isExactSurfaceMatch: entry.bucket.exact
            )
        }
    }

    private func fetchKanjiDetails(
        for characters: [String],
        enabledSet: Set<String>,
        dictPriority: [String: Int]
    ) -> [YomitanKanjiResult] {
        guard !characters.isEmpty,
              let fetched = try? database.findKanji(characters: characters, enabledDictionaries: enabledSet) else {
            return []
        }

        var metaByChar: [String: [YomitanFrequencyInfo]] = [:]
        for meta in fetched.meta where meta.mode == "freq" {
            if let freq = YomitanGlossaryParser.parseFrequency(
                dictionary: meta.dictionary,
                readingFilter: nil,
                dataJSON: meta.dataJSON
            ) {
                metaByChar[meta.expression, default: []].append(freq)
            }
        }

        var bestRowByChar: [String: YomitanDatabase.RawKanjiRow] = [:]
        for row in fetched.kanji {
            if let existing = bestRowByChar[row.character] {
                if (dictPriority[row.dictionary] ?? 0) > (dictPriority[existing.dictionary] ?? 0) {
                    bestRowByChar[row.character] = row
                }
            } else {
                bestRowByChar[row.character] = row
            }
        }

        return characters.compactMap { ch -> YomitanKanjiResult? in
            guard let row = bestRowByChar[ch] else { return nil }
            let meanings: [String]
            if let data = row.meaningsJSON.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
                meanings = arr
            } else {
                meanings = []
            }

            let stats: [String: String]
            if let data = row.statsJSON.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                var parsed: [String: String] = [:]
                for (k, v) in dict {
                    parsed[k] = String(describing: v)
                }
                stats = parsed
            } else {
                stats = [:]
            }

            let onyomi = row.onyomi.split(separator: " ").map(String.init)
            let kunyomi = row.kunyomi.split(separator: " ").map(String.init)
            return YomitanKanjiResult(
                character: ch,
                dictionary: row.dictionary,
                onyomi: onyomi,
                kunyomi: kunyomi,
                meanings: meanings,
                stats: stats,
                frequencies: metaByChar[ch] ?? []
            )
        }
    }

    private func loadTagCatalog(enabledDictionaries: Set<String>) -> [String: YomitanTagInfo] {
        cacheLock.lock()
        if let cached = cachedTagCatalog {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let loaded = (try? database.fetchTagCatalog(forDictionaries: enabledDictionaries)) ?? [:]
        cacheLock.lock()
        cachedTagCatalog = loaded
        cacheLock.unlock()
        return loaded
    }
}
