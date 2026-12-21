import Foundation

/// High-level Unicode emoji group used for display ordering and metadata.
public enum EmojiCategory: String, Sendable, CaseIterable, Hashable {
    case smileysAndEmotion = "Smileys & Emotion"
    case peopleAndBody = "People & Body"
    case animalsAndNature = "Animals & Nature"
    case foodAndDrink = "Food & Drink"
    case travelAndPlaces = "Travel & Places"
    case activities = "Activities"
    case objects = "Objects"
    case symbols = "Symbols"
    case flags = "Flags"
}

/// Immutable descriptor for a searchable Unicode emoji.
public struct EmojiItem: Sendable, Equatable, Hashable {
    public let character: String
    public let name: String
    public let category: EmojiCategory
    public let keywords: [String]

    public init(
        character: String,
        name: String,
        category: EmojiCategory,
        keywords: [String] = []
    ) {
        self.character = character
        self.name = name
        self.category = category
        self.keywords = keywords
    }

    /// Capitalized name formatted for display in the Emoji Picker bar.
    public var displayName: String {
        guard let first = name.first else { return name }
        return String(first).uppercased() + name.dropFirst()
    }

    /// Comma-separated keywords summary for display.
    public var keywordsSummary: String {
        keywords.joined(separator: ", ")
    }
}

/// Searches and frecency-ranks emojis by name, colloquial keywords, category, or exact glyph.
public enum EmojiSearchEngine {
    public static func search(
        query rawQuery: String,
        usageByEmoji: [String: AppUsageRecord],
        scorer: FrecencyScorer = FrecencyScorer(),
        now: Date = Date(),
        catalog: [EmojiItem] = EmojiCatalog.all
    ) -> [EmojiItem] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            return catalog.enumerated().sorted { lhs, rhs in
                let lUsage = usageByEmoji[lhs.element.character]
                let rUsage = usageByEmoji[rhs.element.character]
                let lScore = scorer.usageScore(for: lUsage, now: now)
                let rScore = scorer.usageScore(for: rUsage, now: now)
                if lScore != rScore {
                    return lScore > rScore
                }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        let lowerQuery = trimmed.lowercased()
        let queryTokens = lowerQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        var scored: [(item: EmojiItem, score: Double, order: Int)] = []

        for (index, item) in catalog.enumerated() {
            guard let baseScore = matchScore(
                trimmed: trimmed,
                lowerQuery: lowerQuery,
                queryTokens: queryTokens,
                item: item
            ) else {
                continue
            }

            let usage = usageByEmoji[item.character]
            let usageBoost = scorer.usageScore(for: usage, now: now) * 0.65
            scored.append((item, baseScore + usageBoost, index))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.order < rhs.order
        }
        return scored.map(\.item)
    }

    private static func matchScore(
        trimmed: String,
        lowerQuery: String,
        queryTokens: [String],
        item: EmojiItem
    ) -> Double? {
        if trimmed == item.character {
            return 10_000
        }

        let lowerName = item.name.lowercased()
        if lowerName == lowerQuery {
            return 500
        }
        if lowerName.hasPrefix(lowerQuery) {
            return 380 - Double(lowerName.count - lowerQuery.count) * 0.5
        }

        // Exact or prefix keyword match (e.g. "lol", "fire", "thumbs up", "+1").
        var bestKeywordScore: Double?
        for kw in item.keywords {
            let lowerKW = kw.lowercased()
            if lowerKW == lowerQuery {
                bestKeywordScore = max(bestKeywordScore ?? 0, 360)
            } else if lowerKW.hasPrefix(lowerQuery) {
                bestKeywordScore = max(bestKeywordScore ?? 0, 290 - Double(lowerKW.count - lowerQuery.count) * 0.5)
            } else if lowerKW.contains(lowerQuery) {
                bestKeywordScore = max(bestKeywordScore ?? 0, 220)
            }
        }

        // Word-start or substring match inside the emoji name.
        var nameMatchScore: Double?
        let nameWords = lowerName.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if nameWords.contains(where: { $0 == lowerQuery }) {
            nameMatchScore = 340
        } else if nameWords.contains(where: { $0.hasPrefix(lowerQuery) }) {
            nameMatchScore = 270
        } else if lowerName.contains(lowerQuery) {
            nameMatchScore = 210
        }

        // Multi-word query where every word matches either name, keywords, or category.
        var tokenScore: Double?
        if queryTokens.count > 1 {
            let haystack = ([lowerName, item.category.rawValue.lowercased()] + item.keywords.map { $0.lowercased() }).joined(separator: " ")
            if queryTokens.allSatisfy({ haystack.contains($0) }) {
                tokenScore = 250
            }
        }

        if let top = [bestKeywordScore, nameMatchScore, tokenScore].compactMap({ $0 }).max() {
            return top
        }

        // Fallback fuzzy match on name, then keywords (require decent tightness for longer queries).
        if let fuzzyName = FuzzyMatcher.match(query: trimmed, in: item.name) {
            return fuzzyName.score
        }
        for kw in item.keywords {
            if let fuzzyKW = FuzzyMatcher.match(query: trimmed, in: kw) {
                return fuzzyKW.score - 12.0
            }
        }

        if item.category.rawValue.lowercased().contains(lowerQuery) {
            return 90
        }

        return nil
    }
}
