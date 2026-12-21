import Foundation

/// Coordinates expression evaluation, application fuzzy matching, and SQLite-backed frecency ranking.
public final class SearchEngine: Sendable {
    public let appIndexer: AppIndexer
    public let database: DatabaseManager
    public let evaluator: ExpressionEvaluator
    public let scorer: FrecencyScorer

    public init(
        appIndexer: AppIndexer,
        database: DatabaseManager,
        evaluator: ExpressionEvaluator,
        scorer: FrecencyScorer = FrecencyScorer()
    ) {
        self.appIndexer = appIndexer
        self.database = database
        self.evaluator = evaluator
        self.scorer = scorer
    }

    /// Produces ranked search results for `rawQuery`.
    ///
    /// - When `rawQuery` is empty: returns **all** indexed applications sorted by SQLite frecency
    ///   (frequently/recently launched apps at the top, followed alphabetically by unused apps).
    /// - When `rawQuery` is non-empty: pins any calculator/conversion result at index 0, followed
    ///   by fuzzy-matched apps ranked by match quality + frecency + query-specific affinity.
    public func search(query rawQuery: String, now: Date = Date()) -> [SearchResult] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let apps = appIndexer.currentApps()
        let usageByKey = (try? database.fetchAllAppUsage()) ?? [:]

        if trimmed.isEmpty {
            let commandItems = LauncherCommand.all.map { cmd -> (result: SearchResult, score: Double, name: String) in
                let usage = usageByKey[cmd.commandKey]
                let score = scorer.usageScore(for: usage, now: now)
                return (
                    .command(command: cmd, score: score, launchCount: usage?.launchCount ?? 0, matchedIndices: []),
                    score,
                    cmd.title
                )
            }

            let appItems = apps.map { app -> (result: SearchResult, score: Double, name: String) in
                let usage = usageByKey[app.appKey]
                let score = scorer.usageScore(for: usage, now: now)
                return (
                    .application(app: app, score: score, launchCount: usage?.launchCount ?? 0, matchedIndices: []),
                    score,
                    app.name
                )
            }

            return (commandItems + appItems)
                .sorted { lhs, rhs in
                    if lhs.score != rhs.score {
                        return lhs.score > rhs.score
                    }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }
                .map(\.result)
        }

        var results: [SearchResult] = []

        if let evaluation = evaluator.evaluate(trimmed, now: now) {
            results.append(.evaluation(evaluation))
        }

        let normalizedQuery = trimmed.lowercased()
        let affinities = (try? database.fetchQueryAffinities(matchingPrefix: normalizedQuery)) ?? []

        var rankedMatches: [(result: SearchResult, score: Double, name: String)] = []

        for cmd in LauncherCommand.all {
            guard let bestMatch = bestFuzzyMatch(query: trimmed, primaryName: cmd.title, aliases: cmd.aliases) else {
                continue
            }
            let usage = usageByKey[cmd.commandKey]
            let finalScore = scorer.combinedSearchScore(
                fuzzyScore: bestMatch.score,
                usage: usage,
                appKey: cmd.commandKey,
                normalizedQuery: normalizedQuery,
                affinities: affinities,
                now: now
            )
            rankedMatches.append((
                .command(command: cmd, score: finalScore, launchCount: usage?.launchCount ?? 0, matchedIndices: bestMatch.indices),
                finalScore,
                cmd.title
            ))
        }

        for app in apps {
            guard let bestMatch = bestFuzzyMatch(query: trimmed, primaryName: app.name, aliases: app.aliases) else {
                continue
            }
            let usage = usageByKey[app.appKey]
            let finalScore = scorer.combinedSearchScore(
                fuzzyScore: bestMatch.score,
                usage: usage,
                appKey: app.appKey,
                normalizedQuery: normalizedQuery,
                affinities: affinities,
                now: now
            )
            rankedMatches.append((
                .application(app: app, score: finalScore, launchCount: usage?.launchCount ?? 0, matchedIndices: bestMatch.indices),
                finalScore,
                app.name
            ))
        }

        for pane in SystemSettingsPane.all {
            guard let bestMatch = bestFuzzyMatch(query: trimmed, primaryName: pane.title, aliases: pane.aliases) else {
                continue
            }
            let usage = usageByKey[pane.paneKey]
            let finalScore = scorer.combinedSearchScore(
                fuzzyScore: bestMatch.score,
                usage: usage,
                appKey: pane.paneKey,
                normalizedQuery: normalizedQuery,
                affinities: affinities,
                now: now
            )
            rankedMatches.append((
                .systemSetting(pane: pane, score: finalScore, launchCount: usage?.launchCount ?? 0, matchedIndices: bestMatch.indices),
                finalScore,
                pane.title
            ))
        }

        rankedMatches.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        results.append(contentsOf: rankedMatches.map(\.result))
        return results
    }

    /// Searches persisted clipboard history ordered with pinned entries first, followed by newest entries.
    public func searchClipboard(query rawQuery: String) -> [SearchResult] {
        let entries = (try? database.fetchClipboardEntries()) ?? []
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            return entries.map { .clipboard(entry: $0, matchedIndices: []) }
        }

        let lowerQuery = trimmed.lowercased()
        var matches: [(entry: ClipboardEntry, score: Double, indices: [Int])] = []

        for entry in entries {
            let titleMatch = FuzzyMatcher.match(query: trimmed, in: entry.displayTitle)
            let fullMatch = FuzzyMatcher.match(query: trimmed, in: entry.searchableText)
            let containsSubstring = entry.searchableText.lowercased().contains(lowerQuery)

            guard titleMatch != nil || fullMatch != nil || containsSubstring else {
                continue
            }

            let score = max(titleMatch?.score ?? 0, fullMatch?.score ?? 0)
                + (containsSubstring ? 25.0 : 0.0)
                + (entry.isPinned ? 500.0 : 0.0)
            matches.append((entry, score, titleMatch?.matchedIndices ?? []))
        }

        matches.sort { lhs, rhs in
            if lhs.entry.isPinned != rhs.entry.isPinned {
                return lhs.entry.isPinned
            }
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.entry.createdAt > rhs.entry.createdAt
        }

        return matches.map { .clipboard(entry: $0.entry, matchedIndices: $0.indices) }
    }

    /// Searches and frecency-ranks emojis for the Emoji Picker mode.
    public func searchEmojis(query rawQuery: String, now: Date = Date()) -> [EmojiItem] {
        let usage = (try? database.fetchAllEmojiUsage()) ?? [:]
        return EmojiSearchEngine.search(
            query: rawQuery,
            usageByEmoji: usage,
            scorer: scorer,
            now: now
        )
    }

    /// Evaluates `query` against a primary title and any secondary search aliases.
    private func bestFuzzyMatch(query: String, primaryName: String, aliases: [String]) -> (score: Double, indices: [Int])? {
        var best: (score: Double, indices: [Int])?

        if let primary = FuzzyMatcher.match(query: query, in: primaryName) {
            best = (primary.score, primary.matchedIndices)
        }

        for alias in aliases {
            if let aliasMatch = FuzzyMatcher.match(query: query, in: alias) {
                // Slightly discount alias-only matches compared to primary filename matches,
                // and keep matchedIndices empty since they don't index into `primaryName`.
                let discounted = aliasMatch.score - 8.0
                if best == nil || discounted > best!.score {
                    best = (discounted, [])
                }
            }
        }

        return best
    }
}
