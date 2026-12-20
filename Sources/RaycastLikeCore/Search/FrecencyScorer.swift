import Foundation

/// Single source of truth for usage-based ranking across empty-query suggestions and fuzzy search.
///
/// Combines launch frequency (with logarithmic dampening to avoid runaway counts),
/// exponential recency decay, and optional query-specific affinity from past selections.
public struct FrecencyScorer: Sendable {
    /// Half-life for launch recency decay (7 days in seconds).
    public static let defaultHalfLifeSeconds: TimeInterval = 7 * 24 * 60 * 60

    private let halfLifeSeconds: TimeInterval

    public init(halfLifeSeconds: TimeInterval = FrecencyScorer.defaultHalfLifeSeconds) {
        self.halfLifeSeconds = max(60, halfLifeSeconds)
    }

    /// Computes a non-negative frecency score for an app usage record at `now`.
    ///
    /// - Returns: `0` if `usage` is `nil` or `launchCount <= 0`.
    public func usageScore(for usage: AppUsageRecord?, now: Date = Date()) -> Double {
        guard let usage, usage.launchCount > 0 else { return 0 }

        let age = max(0, now.timeIntervalSince(usage.lastLaunchedAt))
        let decay = pow(0.5, age / halfLifeSeconds)

        // Short-term recency boost makes recently opened apps float to the top immediately,
        // while log1p(launchCount) preserves long-term habits without drowning out new favorites.
        let recencyTierMultiplier: Double
        switch age {
        case ..<3_600: recencyTierMultiplier = 2.0      // last hour
        case ..<86_400: recencyTierMultiplier = 1.5     // last 24 hours
        case ..<604_800: recencyTierMultiplier = 1.2    // last 7 days
        default: recencyTierMultiplier = 1.0
        }

        let frequencyFactor = 1.0 + log1p(Double(usage.launchCount)) * 12.0
        return frequencyFactor * decay * recencyTierMultiplier
    }

    /// Computes an additive boost from previous query-to-app selections matching `normalizedQuery`.
    public func queryAffinityScore(
        forAppKey appKey: String,
        normalizedQuery: String,
        affinities: [QueryAffinityRecord],
        now: Date = Date()
    ) -> Double {
        guard !normalizedQuery.isEmpty else { return 0 }

        var total = 0.0
        for record in affinities where record.appKey == appKey {
            let age = max(0, now.timeIntervalSince(record.lastSelectedAt))
            let decay = pow(0.5, age / halfLifeSeconds)
            let countWeight = log1p(Double(record.selectionCount))

            if record.query == normalizedQuery {
                // Exact query match gets a strong deterministic boost.
                total += 45.0 * countWeight * decay
            } else if record.query.hasPrefix(normalizedQuery) {
                // Prefix match (e.g. user previously picked Chrome for "chr", now typing "ch").
                total += 18.0 * countWeight * decay
            }
        }
        return total
    }

    /// Combines a fuzzy match score with usage frecency and query affinity so
    /// likely applications rank highest without overwhelming poor text matches.
    public func combinedSearchScore(
        fuzzyScore: Double,
        usage: AppUsageRecord?,
        appKey: String,
        normalizedQuery: String,
        affinities: [QueryAffinityRecord],
        now: Date = Date()
    ) -> Double {
        let baseUsage = usageScore(for: usage, now: now)
        let affinity = queryAffinityScore(
            forAppKey: appKey,
            normalizedQuery: normalizedQuery,
            affinities: affinities,
            now: now
        )
        // Scale usage gently during active text search so strong character matches still win,
        // while close matches break ties decisively by personal usage history.
        return fuzzyScore + (baseUsage * 0.85) + affinity
    }
}
