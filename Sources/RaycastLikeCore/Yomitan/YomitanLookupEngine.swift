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
        //    as a single word or appears to be a multi-word phrase/sentence.
        var tokens: [YomitanSentenceToken] = []
        if query.count > 1 && (terms.isEmpty || YomitanJapanese.containsJapanese(query)) {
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
        if terms.isEmpty {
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

            let maxLen = min(14, maxScan - offset)
            var matchedToken: YomitanSentenceToken?

            // Collect candidate slices of length maxLen...1 and their deinflections into one batched query.
            var sliceInfos: [(length: Int, surface: String, candidateSet: [String: [DeinflectionCandidate]])] = []
            var batchedTerms = Set<String>()

            for len in stride(from: maxLen, through: 1, by: -1) {
                let slice = String(chars[offset..<(offset + len)])
                let variants = YomitanJapanese.generateLookupVariants(for: slice)
                var candMap: [String: [DeinflectionCandidate]] = [:]
                for variant in variants {
                    for cand in YomitanDeinflector.deinflect(variant, maxCandidates: 32) {
                        candMap[cand.term, default: []].append(cand)
                        batchedTerms.insert(cand.term)
                    }
                }
                sliceInfos.append((len, slice, candMap))
            }

            if let rows = try? database.findTermsExact(
                candidates: Array(batchedTerms),
                enabledDictionaries: enabledSet
            ), !rows.isEmpty {
                for sliceInfo in sliceInfos {
                    var sliceMatches: [(row: YomitanDatabase.RawTermRow, matchedSurface: String, reasons: [String], exact: Bool)] = []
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
                        }
                    }

                    if !sliceMatches.isEmpty {
                        let grouped = groupAndEnrich(
                            matchedRows: sliceMatches,
                            enabledSet: enabledSet,
                            dictPriority: dictPriority,
                            maxResults: 12
                        )
                        if let primary = grouped.first {
                            matchedToken = YomitanSentenceToken(
                                surface: sliceInfo.surface,
                                reading: primary.reading,
                                baseExpression: primary.expression,
                                results: grouped
                            )
                            offset += sliceInfo.length
                            break
                        }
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
            var definitions: [YomitanDefinitionBlock] = []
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
                let defTags = row.definitionTags.split(separator: " ").map(String.init)
                let termTags = row.termTags.split(separator: " ").map(String.init)
                let lines = YomitanGlossaryParser.parseGlossaryLines(fromJSON: row.glossaryJSON)
                bucket.definitions.append(
                    YomitanDefinitionBlock(
                        id: row.id,
                        dictionary: row.dictionary,
                        expression: row.expression,
                        reading: row.reading,
                        definitionTags: defTags,
                        termTags: termTags,
                        rules: row.rules,
                        score: row.score,
                        glossaryLines: lines
                    )
                )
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

        var results: [YomitanTermResult] = []
        results.reserveCapacity(bucketsByKey.count)

        for bucket in bucketsByKey.values {
            let sortedDefs = bucket.definitions.sorted { lhs, rhs in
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

            var allTags: [String] = []
            var seenTags = Set<String>()
            for def in sortedDefs {
                for t in def.termTags + def.definitionTags where !t.isEmpty {
                    if seenTags.insert(t).inserted {
                        allTags.append(t)
                    }
                }
            }

            let bestFreq = frequencies.compactMap(\.numericValue).min()
            results.append(
                YomitanTermResult(
                    expression: bucket.expression,
                    reading: bucket.reading,
                    matchedSurface: bucket.matchedSurface,
                    deinflectionReasons: bucket.reasons,
                    definitions: sortedDefs,
                    frequencies: frequencies,
                    pitches: pitches,
                    allTags: allTags,
                    bestFrequencyRank: bestFreq,
                    isExactSurfaceMatch: bucket.exact
                )
            )
        }

        results.sort { lhs, rhs in
            if lhs.isExactSurfaceMatch != rhs.isExactSurfaceMatch {
                return lhs.isExactSurfaceMatch
            }
            if lhs.deinflectionReasons.count != rhs.deinflectionReasons.count {
                return lhs.deinflectionReasons.count < rhs.deinflectionReasons.count
            }
            switch (lhs.bestFrequencyRank, rhs.bestFrequencyRank) {
            case let (l?, r?) where l != r:
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                break
            }
            let lTopPrio = dictPriority[lhs.definitions.first?.dictionary ?? ""] ?? 0
            let rTopPrio = dictPriority[rhs.definitions.first?.dictionary ?? ""] ?? 0
            if lTopPrio != rTopPrio {
                return lTopPrio > rTopPrio
            }
            let lScore = lhs.definitions.first?.score ?? 0
            let rScore = rhs.definitions.first?.score ?? 0
            return lScore > rScore
        }

        return Array(results.prefix(maxResults))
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
