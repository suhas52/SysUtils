import Foundation

/// Outcome of a fuzzy match attempt against a candidate string.
public struct FuzzyMatch: Sendable, Equatable {
    /// Overall match quality score (higher is better).
    public let score: Double
    /// Indices in the candidate string (UTF-16 / Character offsets) that matched the query.
    public let matchedIndices: [Int]

    public init(score: Double, matchedIndices: [Int]) {
        self.score = score
        self.matchedIndices = matchedIndices
    }
}

/// Fast subsequence fuzzy matcher tuned for application names and short launcher queries.
///
/// Rewards consecutive runs, prefix matches, word-boundary starts (`Visual Studio Code` -> `vsc`),
/// and camelCase transitions (`TextEdit` -> `te`), while penalizing large gaps and extra length.
public enum FuzzyMatcher {
    /// Matches `query` against `candidate`, returning `nil` if `query` is not a subsequence.
    ///
    /// Note: An empty `query` returns `nil`; callers handle empty queries via frecency sorting.
    public static func match(query: String, in candidate: String) -> FuzzyMatch? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !candidate.isEmpty else { return nil }

        let queryChars = Array(trimmed.lowercased())
        let rawCandidateChars = Array(candidate)
        let lowerCandidateChars = Array(candidate.lowercased())

        // Fast path: cannot match if candidate is shorter than query.
        guard lowerCandidateChars.count >= queryChars.count else { return nil }

        // Check exact / prefix / substring fast bonuses after finding the best subsequence alignment.
        guard let alignment = bestAlignment(
            query: queryChars,
            rawCandidate: rawCandidateChars,
            lowerCandidate: lowerCandidateChars
        ) else {
            return nil
        }

        var score = alignment.score
        let lowerQuery = String(queryChars)
        let lowerCandidate = String(lowerCandidateChars)

        if lowerCandidate == lowerQuery {
            score += 120.0
        } else if lowerCandidate.hasPrefix(lowerQuery) {
            score += 65.0
        } else if lowerCandidate.contains(lowerQuery) {
            score += 25.0
        }

        // Mild preference for shorter names when scores are otherwise tied.
        score -= Double(lowerCandidateChars.count - queryChars.count) * 0.35

        return FuzzyMatch(score: score, matchedIndices: alignment.indices)
    }

    // MARK: - Alignment Scoring

    private struct Alignment {
        let score: Double
        let indices: [Int]
    }

    /// Greedy boundary-aware alignment with lookahead for start-of-word matches.
    ///
    /// Pure left-to-right greedy matching can miss acronyms when an earlier lowercase
    /// letter matches (e.g. `am` in `Activity Monitor` matching `A` and `m` inside `Monitor`).
    /// This chooses boundary positions when multiple matches exist for the same query char
    /// and a valid suffix still remains.
    private static func bestAlignment(
        query: [Character],
        rawCandidate: [Character],
        lowerCandidate: [Character]
    ) -> Alignment? {
        let n = query.count
        let m = lowerCandidate.count

        // Verify subsequence feasibility from right to left so we know the latest valid
        // index for each query character and can safely prefer boundary matches.
        var latestValidIndex = Array(repeating: -1, count: n)
        var qi = n - 1
        var ci = m - 1
        while qi >= 0 && ci >= 0 {
            if lowerCandidate[ci] == query[qi] {
                latestValidIndex[qi] = ci
                qi -= 1
            }
            ci -= 1
        }
        guard qi < 0 else { return nil }

        var matchedIndices: [Int] = []
        matchedIndices.reserveCapacity(n)

        var totalScore = 0.0
        var searchStart = 0
        var previousMatchIndex = -1

        for qIndex in 0..<n {
            let target = query[qIndex]
            let maxIndex = latestValidIndex[qIndex]

            var bestPos = -1
            var bestPosScore = -Double.infinity

            for pos in searchStart...maxIndex where lowerCandidate[pos] == target {
                var posScore = 10.0

                if pos == 0 {
                    posScore += 32.0
                } else {
                    if previousMatchIndex >= 0 && pos == previousMatchIndex + 1 {
                        // Consecutive character run
                        posScore += 24.0
                    } else if previousMatchIndex >= 0 {
                        let gap = pos - previousMatchIndex - 1
                        posScore -= Double(gap) * 1.5
                    }

                    let prev = rawCandidate[pos - 1]
                    let curr = rawCandidate[pos]
                    if isSeparator(prev) {
                        posScore += 26.0
                    } else if prev.isLowercase && curr.isUppercase {
                        // camelCase word start
                        posScore += 22.0
                    }
                }

                if posScore > bestPosScore {
                    bestPosScore = posScore
                    bestPos = pos
                }
            }

            guard bestPos >= 0 else { return nil }
            matchedIndices.append(bestPos)
            totalScore += bestPosScore
            previousMatchIndex = bestPos
            searchStart = bestPos + 1
        }

        return Alignment(score: totalScore, indices: matchedIndices)
    }

    private static func isSeparator(_ ch: Character) -> Bool {
        ch == " " || ch == "-" || ch == "_" || ch == "." || ch == "/"
    }
}
