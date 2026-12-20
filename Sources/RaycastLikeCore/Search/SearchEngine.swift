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
            return apps
                .map { app -> (AppEntry, Double, Int) in
                    let usage = usageByKey[app.appKey]
                    let score = scorer.usageScore(for: usage, now: now)
                    return (app, score, usage?.launchCount ?? 0)
                }
                .sorted { lhs, rhs in
                    if lhs.1 != rhs.1 {
                        return lhs.1 > rhs.1
                    }
                    return lhs.0.name.localizedCaseInsensitiveCompare(rhs.0.name) == .orderedAscending
                }
                .map { SearchResult.application(app: $0.0, score: $0.1, launchCount: $0.2, matchedIndices: []) }
        }

        var results: [SearchResult] = []

        if let evaluation = evaluator.evaluate(trimmed) {
            results.append(.evaluation(evaluation))
        }

        let normalizedQuery = trimmed.lowercased()
        let affinities = (try? database.fetchQueryAffinities(matchingPrefix: normalizedQuery)) ?? []

        var appMatches: [(app: AppEntry, score: Double, launchCount: Int, indices: [Int])] = []
        for app in apps {
            guard let bestMatch = bestFuzzyMatch(query: trimmed, for: app) else { continue }
            let usage = usageByKey[app.appKey]
            let finalScore = scorer.combinedSearchScore(
                fuzzyScore: bestMatch.score,
                usage: usage,
                appKey: app.appKey,
                normalizedQuery: normalizedQuery,
                affinities: affinities,
                now: now
            )
            appMatches.append((app, finalScore, usage?.launchCount ?? 0, bestMatch.indices))
        }

        appMatches.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.app.name.localizedCaseInsensitiveCompare(rhs.app.name) == .orderedAscending
        }

        for match in appMatches {
            results.append(
                .application(
                    app: match.app,
                    score: match.score,
                    launchCount: match.launchCount,
                    matchedIndices: match.indices
                )
            )
        }

        return results
    }

    /// Evaluates `query` against the app's primary name and any secondary bundle aliases.
    private func bestFuzzyMatch(query: String, for app: AppEntry) -> (score: Double, indices: [Int])? {
        var best: (score: Double, indices: [Int])?

        if let primary = FuzzyMatcher.match(query: query, in: app.name) {
            best = (primary.score, primary.matchedIndices)
        }

        for alias in app.aliases {
            if let aliasMatch = FuzzyMatcher.match(query: query, in: alias) {
                // Slightly discount alias-only matches compared to primary filename matches,
                // and keep matchedIndices empty since they don't index into `app.name`.
                let discounted = aliasMatch.score - 8.0
                if best == nil || discounted > best!.score {
                    best = (discounted, [])
                }
            }
        }

        return best
    }
}
