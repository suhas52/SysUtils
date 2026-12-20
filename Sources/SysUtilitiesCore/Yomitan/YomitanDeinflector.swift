import Foundation

/// Yomitan part-of-speech rule bitmask used to validate deinflected candidates
/// against each dictionary entry's `rules` column (`v1`, `v5`, `vs`, `vk`, `adj-i`, etc.).
public struct YomitanRuleFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let v1   = YomitanRuleFlags(rawValue: 1 << 0) // Ichidan verb
    public static let v5   = YomitanRuleFlags(rawValue: 1 << 1) // Godan verb
    public static let vs   = YomitanRuleFlags(rawValue: 1 << 2) // Suru verb
    public static let vk   = YomitanRuleFlags(rawValue: 1 << 3) // Kuru verb
    public static let adjI = YomitanRuleFlags(rawValue: 1 << 4) // い-adjective

    /// Parses space-delimited Yomitan `rules` string from SQLite (`"v1 vt"` -> `.v1`).
    public static func parse(_ rawRules: String) -> YomitanRuleFlags {
        var flags: YomitanRuleFlags = []
        for token in rawRules.split(separator: " ") {
            switch token {
            case "v1": flags.insert(.v1)
            case "v5", "v5k", "v5k-s", "v5g", "v5s", "v5t", "v5n", "v5b", "v5m", "v5r", "v5r-i", "v5u", "v5u-s", "v5aru":
                flags.insert(.v5)
            case "vs", "vs-i", "vs-s":
                flags.insert(.vs)
            case "vk":
                flags.insert(.vk)
            case "adj-i", "adj-ix":
                flags.insert(.adjI)
            default:
                break
            }
        }
        return flags
    }
}

/// A single deinflected surface candidate produced by ``YomitanDeinflector``.
public struct DeinflectionCandidate: Sendable, Hashable {
    public let term: String
    public let reasons: [String]
    /// Required dictionary rule flags (`[]` means any entry matches, e.g., uninflected input).
    public let requiredRules: YomitanRuleFlags

    public init(term: String, reasons: [String], requiredRules: YomitanRuleFlags) {
        self.term = term
        self.reasons = reasons
        self.requiredRules = requiredRules
    }
}

/// Fast, pure-Swift Japanese deinflector covering Ichidan (`v1`), Godan (`v5`),
/// `する` (`vs`), `来る` (`vk`), `い`-adjectives (`adj-i`), and common colloquial contractions.
public enum YomitanDeinflector {
    private struct Rule {
        let inflected: String
        let dictionary: String
        let reason: String
        let conditionsIn: YomitanRuleFlags
        let conditionsOut: YomitanRuleFlags
    }

    private struct QueueNode: Hashable {
        let term: String
        let conditions: YomitanRuleFlags
        let reasons: [String]
    }

    private static let anyVerbOrAdj: YomitanRuleFlags = [.v1, .v5, .vs, .vk, .adjI]

    /// Expands `sourceText` into ordered candidate dictionary forms, starting with the uninflected input.
    public static func deinflect(_ sourceText: String, maxCandidates: Int = 128) -> [DeinflectionCandidate] {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var results: [DeinflectionCandidate] = [
            DeinflectionCandidate(term: trimmed, reasons: [], requiredRules: [])
        ]
        var visited = Set<String>()
        visited.insert("\(trimmed)#0")

        var queue: [QueueNode] = [
            QueueNode(term: trimmed, conditions: [], reasons: [])
        ]
        var head = 0

        while head < queue.count && results.count < maxCandidates {
            let current = queue[head]
            head += 1
            guard current.reasons.count < 5 else { continue }

            for rule in allRules {
                guard current.term.hasSuffix(rule.inflected) else { continue }
                if !current.conditions.isEmpty && current.conditions.isDisjoint(with: rule.conditionsIn) {
                    continue
                }

                let stemCount = current.term.count - rule.inflected.count
                guard stemCount > 0 || rule.conditionsOut.contains(.vk) || rule.conditionsOut.contains(.vs) || rule.conditionsOut.contains(.adjI) else {
                    continue
                }

                let nextTerm = String(current.term.prefix(stemCount)) + rule.dictionary
                guard !nextTerm.isEmpty else { continue }

                let visitKey = "\(nextTerm)#\(rule.conditionsOut.rawValue)"
                guard visited.insert(visitKey).inserted else { continue }

                let nextReasons = current.reasons + [rule.reason]
                results.append(
                    DeinflectionCandidate(
                        term: nextTerm,
                        reasons: nextReasons,
                        requiredRules: rule.conditionsOut
                    )
                )
                queue.append(
                    QueueNode(
                        term: nextTerm,
                        conditions: rule.conditionsOut,
                        reasons: nextReasons
                    )
                )

                if results.count >= maxCandidates {
                    break
                }
            }
        }

        // Deduplicate by (term, requiredRules) keeping shortest/cleanest reason chain.
        var bestByKey: [String: DeinflectionCandidate] = [:]
        var ordered: [DeinflectionCandidate] = []
        for candidate in results {
            let key = "\(candidate.term)#\(candidate.requiredRules.rawValue)"
            if bestByKey[key] == nil {
                bestByKey[key] = candidate
                ordered.append(candidate)
            }
        }
        return ordered
    }

    // MARK: - Conjugation Rule Table

    private static let allRules: [Rule] = {
        var rules: [Rule] = []

        func add(_ inflected: String, _ dict: String, _ reason: String, _ inFlags: YomitanRuleFlags, _ outFlags: YomitanRuleFlags) {
            rules.append(Rule(inflected: inflected, dictionary: dict, reason: reason, conditionsIn: inFlags, conditionsOut: outFlags))
        }

        // Trailing copula / sentence particles that commonly attach to verbs/adjectives
        add("です", "", "polite", [.adjI], [.adjI])
        add("でした", "だ", "polite past", [.v1, .v5, .vs, .vk], [.v1, .v5, .vs, .vk])

        // ---- Ichidan (v1) ----
        add("ます", "る", "polite", [.v1], [.v1])
        add("ました", "る", "polite past", [.v1], [.v1])
        add("ません", "る", "polite negative", [.v1], [.v1])
        add("ませんでした", "る", "polite past negative", [.v1], [.v1])
        add("ましょう", "る", "polite volitional", [.v1], [.v1])
        add("ない", "る", "negative", [.v1, .adjI], [.v1])
        add("なかった", "る", "past negative", [.v1, .adjI], [.v1])
        add("ぬ", "る", "negative", [.v1], [.v1])
        add("ず", "る", "without doing", [.v1], [.v1])
        add("ずに", "る", "without doing", [.v1], [.v1])
        add("た", "る", "past", [.v1], [.v1])
        add("て", "る", "te-form", [.v1], [.v1])
        add("てる", "る", "progressive (~ている)", [.v1], [.v1])
        add("てた", "る", "past progressive", [.v1], [.v1])
        add("てない", "る", "negative progressive", [.v1], [.v1])
        add("ている", "る", "progressive", [.v1], [.v1])
        add("ていた", "る", "past progressive", [.v1], [.v1])
        add("ていない", "る", "negative progressive", [.v1], [.v1])
        add("てみる", "る", "try doing", [.v1], [.v1])
        add("てみた", "る", "tried doing", [.v1], [.v1])
        add("ておく", "る", "do in advance", [.v1], [.v1])
        add("とく", "る", "do in advance", [.v1], [.v1])
        add("てしまう", "る", "completely / regret", [.v1], [.v1])
        add("てしまった", "る", "completely / regret", [.v1], [.v1])
        add("ちゃう", "る", "completely (~てしまう)", [.v1], [.v1])
        add("ちゃった", "る", "completely (~てしまった)", [.v1], [.v1])
        add("てくる", "る", "come to / start", [.v1], [.v1])
        add("てきた", "る", "came to / started", [.v1], [.v1])
        add("ていく", "る", "go on doing", [.v1], [.v1])
        add("てある", "る", "resultant state", [.v1], [.v1])
        add("られる", "る", "potential / passive", [.v1], [.v1])
        add("れる", "る", "potential (ら抜き)", [.v1], [.v1])
        add("させる", "る", "causative", [.v1], [.v1])
        add("させられる", "る", "causative-passive", [.v1], [.v1])
        add("よう", "る", "volitional", [.v1], [.v1])
        add("れば", "る", "conditional", [.v1], [.v1])
        add("たら", "る", "conditional (~たら)", [.v1], [.v1])
        add("たい", "る", "want to", [.v1, .adjI], [.v1])
        add("たかった", "る", "wanted to", [.v1, .adjI], [.v1])
        add("たくない", "る", "don't want to", [.v1, .adjI], [.v1])
        add("たがる", "る", "seems to want to", [.v1, .v5], [.v1])
        add("そう", "る", "looks like", [.v1], [.v1])
        add("すぎる", "る", "too much", [.v1], [.v1])
        add("すぎた", "る", "too much (past)", [.v1], [.v1])
        add("にくい", "る", "hard to", [.v1, .adjI], [.v1])
        add("やすい", "る", "easy to", [.v1, .adjI], [.v1])
        add("なさい", "る", "polite imperative", [.v1], [.v1])
        add("ろ", "る", "imperative", [.v1], [.v1])
        add("よ", "る", "imperative", [.v1], [.v1])
        add("なきゃ", "る", "must (~なければ)", [.v1], [.v1])
        add("なくちゃ", "る", "must (~なくては)", [.v1], [.v1])
        add("なければ", "る", "if not", [.v1], [.v1])
        add("ながら", "る", "while doing", [.v1], [.v1])
        add("ないで", "る", "without doing", [.v1], [.v1])

        // ---- Godan (v5) by row ----
        let godanRows: [(dictEnd: String, iStem: String, aStem: String, eStem: String, oStem: String, taEnd: String, teEnd: String)] = [
            ("う", "い", "わ", "え", "お", "った", "って"),
            ("く", "き", "か", "け", "こ", "いた", "いて"),
            ("ぐ", "ぎ", "が", "げ", "ご", "いだ", "いで"),
            ("す", "し", "さ", "せ", "そ", "した", "して"),
            ("つ", "ち", "た", "て", "と", "った", "って"),
            ("ぬ", "に", "な", "ね", "の", "んだ", "んで"),
            ("ぶ", "び", "ば", "べ", "ぼ", "んだ", "んで"),
            ("む", "み", "ま", "め", "も", "んだ", "んで"),
            ("る", "り", "ら", "れ", "ろ", "った", "って")
        ]

        for row in godanRows {
            let d = row.dictEnd
            let i = row.iStem
            let a = row.aStem
            let e = row.eStem
            let o = row.oStem

            // Polite forms
            add("\(i)ます", d, "polite", [.v5], [.v5])
            add("\(i)ました", d, "polite past", [.v5], [.v5])
            add("\(i)ません", d, "polite negative", [.v5], [.v5])
            add("\(i)ませんでした", d, "polite past negative", [.v5], [.v5])
            add("\(i)ましょう", d, "polite volitional", [.v5], [.v5])
            add("\(i)なさい", d, "polite imperative", [.v5], [.v5])
            add("\(i)ながら", d, "while doing", [.v5], [.v5])
            add("\(i)たい", d, "want to", [.v5, .adjI], [.v5])
            add("\(i)たかった", d, "wanted to", [.v5, .adjI], [.v5])
            add("\(i)たくない", d, "don't want to", [.v5, .adjI], [.v5])
            add("\(i)たがる", d, "seems to want to", [.v5], [.v5])
            add("\(i)そう", d, "looks like", [.v5], [.v5])
            add("\(i)すぎる", d, "too much", [.v5, .v1], [.v5])
            add("\(i)すぎた", d, "too much (past)", [.v5, .v1], [.v5])
            add("\(i)にくい", d, "hard to", [.v5, .adjI], [.v5])
            add("\(i)やすい", d, "easy to", [.v5, .adjI], [.v5])

            // Negatives
            add("\(a)ない", d, "negative", [.v5, .adjI], [.v5])
            add("\(a)なかった", d, "past negative", [.v5, .adjI], [.v5])
            add("\(a)なくて", d, "negative te-form", [.v5], [.v5])
            add("\(a)ないで", d, "without doing", [.v5], [.v5])
            add("\(a)なければ", d, "if not", [.v5], [.v5])
            add("\(a)なきゃ", d, "must (~なければ)", [.v5], [.v5])
            add("\(a)なくちゃ", d, "must (~なくては)", [.v5], [.v5])
            add("\(a)ず", d, "without doing", [.v5], [.v5])
            add("\(a)ずに", d, "without doing", [.v5], [.v5])
            add("\(a)ぬ", d, "negative", [.v5], [.v5])
            add("\(a)ん", d, "negative", [.v5], [.v5])

            // Passive / Causative / Causative-Passive
            add("\(a)れる", d, "passive", [.v5, .v1], [.v5])
            add("\(a)れた", d, "passive past", [.v5], [.v5])
            add("\(a)れて", d, "passive te-form", [.v5], [.v5])
            add("\(a)れない", d, "passive negative", [.v5], [.v5])
            add("\(a)せる", d, "causative", [.v5, .v1], [.v5])
            add("\(a)せた", d, "causative past", [.v5], [.v5])
            add("\(a)せて", d, "causative te-form", [.v5], [.v5])
            add("\(a)せない", d, "causative negative", [.v5], [.v5])
            add("\(a)せられる", d, "causative-passive", [.v5, .v1], [.v5])
            add("\(a)される", d, "causative-passive", [.v5, .v1], [.v5])

            // Potential / Conditional / Imperative / Volitional
            add("\(e)る", d, "potential", [.v5, .v1], [.v5])
            add("\(e)た", d, "potential past", [.v5], [.v5])
            add("\(e)ない", d, "potential negative", [.v5], [.v5])
            add("\(e)ば", d, "conditional", [.v5], [.v5])
            add("\(e)", d, "imperative", [.v5], [.v5])
            add("\(o)う", d, "volitional", [.v5], [.v5])

            // Past & Te-form & progressive/helper compounds
            add(row.taEnd, d, "past", [.v5], [.v5])
            add("\(row.taEnd)ら", d, "conditional (~たら)", [.v5], [.v5])
            add("\(row.taEnd)り", d, "representative (~たり)", [.v5], [.v5])
            add(row.teEnd, d, "te-form", [.v5], [.v5])
            add("\(row.teEnd)いる", d, "progressive", [.v5, .v1], [.v5])
            add("\(row.teEnd)いた", d, "past progressive", [.v5], [.v5])
            add("\(row.teEnd)いない", d, "negative progressive", [.v5], [.v5])
            add("\(row.teEnd)る", d, "progressive (~ている)", [.v5, .v1], [.v5])
            add("\(row.teEnd)た", d, "past progressive", [.v5], [.v5])
            add("\(row.teEnd)ない", d, "negative progressive", [.v5], [.v5])
            add("\(row.teEnd)みる", d, "try doing", [.v5], [.v5])
            add("\(row.teEnd)みた", d, "tried doing", [.v5], [.v5])
            add("\(row.teEnd)おく", d, "do in advance", [.v5], [.v5])
            add("\(row.teEnd)おいた", d, "did in advance", [.v5], [.v5])
            add("\(row.teEnd)しまう", d, "completely", [.v5], [.v5])
            add("\(row.teEnd)しまった", d, "completely (past)", [.v5], [.v5])
            add("\(row.teEnd)くる", d, "come to", [.v5], [.v5])
            add("\(row.teEnd)きた", d, "came to", [.v5], [.v5])
            add("\(row.teEnd)いく", d, "go on doing", [.v5], [.v5])
            add("\(row.teEnd)ある", d, "resultant state", [.v5], [.v5])

            // Contractions (`ちゃう` / `じゃう` / `とく` / `どく`)
            if row.teEnd.hasSuffix("て") {
                let base = String(row.teEnd.dropLast())
                add("\(base)ちゃう", d, "completely (~てしまう)", [.v5], [.v5])
                add("\(base)ちゃった", d, "completely (~てしまった)", [.v5], [.v5])
                add("\(base)とく", d, "do in advance (~ておく)", [.v5], [.v5])
                add("\(base)といた", d, "did in advance (~ておいた)", [.v5], [.v5])
            } else if row.teEnd.hasSuffix("で") {
                let base = String(row.teEnd.dropLast())
                add("\(base)じゃう", d, "completely (~でしまう)", [.v5], [.v5])
                add("\(base)じゃった", d, "completely (~でしまった)", [.v5], [.v5])
                add("\(base)どく", d, "do in advance (~でおく)", [.v5], [.v5])
                add("\(base)どいた", d, "did in advance (~でおいた)", [.v5], [.v5])
            }
        }

        // Irregular Godan `行く` (`行った`, `行って`)
        for iku in ["いく", "行く"] {
            let prefix = String(iku.prefix(1))
            add("\(prefix)った", iku, "past", [.v5], [.v5])
            add("\(prefix)って", iku, "te-form", [.v5], [.v5])
            add("\(prefix)ってる", iku, "progressive", [.v5], [.v5])
            add("\(prefix)っていた", iku, "past progressive", [.v5], [.v5])
            add("\(prefix)っちゃう", iku, "completely", [.v5], [.v5])
            add("\(prefix)っちゃった", iku, "completely (past)", [.v5], [.v5])
        }

        // ---- Suru verbs (vs) ----
        add("します", "する", "polite", [.vs], [.vs])
        add("しました", "する", "polite past", [.vs], [.vs])
        add("しません", "する", "polite negative", [.vs], [.vs])
        add("しませんでした", "する", "polite past negative", [.vs], [.vs])
        add("しましょう", "する", "polite volitional", [.vs], [.vs])
        add("した", "する", "past", [.vs], [.vs])
        add("して", "する", "te-form", [.vs], [.vs])
        add("してる", "する", "progressive", [.vs], [.vs])
        add("していた", "する", "past progressive", [.vs], [.vs])
        add("しない", "する", "negative", [.vs], [.vs])
        add("しなかった", "する", "past negative", [.vs], [.vs])
        add("しない", "", "noun + しない", [.vs], [.vs])
        add("した", "", "noun + した", [.vs], [.vs])
        add("する", "", "noun + する", [.vs], [.vs])
        add("される", "する", "passive", [.vs], [.vs])
        add("された", "する", "passive past", [.vs], [.vs])
        add("させる", "する", "causative", [.vs], [.vs])
        add("させられる", "する", "causative-passive", [.vs], [.vs])
        add("しよう", "する", "volitional", [.vs], [.vs])
        add("すれば", "する", "conditional", [.vs], [.vs])
        add("したら", "する", "conditional (~たら)", [.vs], [.vs])
        add("しろ", "する", "imperative", [.vs], [.vs])
        add("せよ", "する", "imperative", [.vs], [.vs])
        add("せず", "する", "without doing", [.vs], [.vs])
        add("せざる", "する", "negative", [.vs], [.vs])
        add("したい", "する", "want to", [.vs], [.vs])

        // ---- Kuru verbs (vk) ----
        for (stem, dict) in [("き", "くる"), ("来", "来る")] {
            add("\(stem)ます", dict, "polite", [.vk], [.vk])
            add("\(stem)ました", dict, "polite past", [.vk], [.vk])
            add("\(stem)ません", dict, "polite negative", [.vk], [.vk])
            add("\(stem)ましょう", dict, "polite volitional", [.vk], [.vk])
            add("\(stem)た", dict, "past", [.vk], [.vk])
            add("\(stem)て", dict, "te-form", [.vk], [.vk])
            add("\(stem)てる", dict, "progressive", [.vk], [.vk])
            add("\(stem)ていた", dict, "past progressive", [.vk], [.vk])
        }
        for (stem, dict) in [("こ", "くる"), ("来", "来る")] {
            add("\(stem)ない", dict, "negative", [.vk], [.vk])
            add("\(stem)なかった", dict, "past negative", [.vk], [.vk])
            add("\(stem)られる", dict, "potential / passive", [.vk], [.vk])
            add("\(stem)させる", dict, "causative", [.vk], [.vk])
            add("\(stem)よう", dict, "volitional", [.vk], [.vk])
            add("\(stem)い", dict, "imperative", [.vk], [.vk])
        }
        add("くれば", "くる", "conditional", [.vk], [.vk])
        add("来れば", "来る", "conditional", [.vk], [.vk])

        // ---- い-adjectives (adj-i) ----
        add("く", "い", "adverbial", [.adjI], [.adjI])
        add("くない", "い", "negative", [.adjI], [.adjI])
        add("くなかった", "い", "past negative", [.adjI], [.adjI])
        add("くありません", "い", "polite negative", [.adjI], [.adjI])
        add("かった", "い", "past", [.adjI], [.adjI])
        add("かったら", "い", "conditional (~たら)", [.adjI], [.adjI])
        add("くて", "い", "te-form", [.adjI], [.adjI])
        add("くても", "い", "even if", [.adjI], [.adjI])
        add("ければ", "い", "conditional", [.adjI], [.adjI])
        add("さ", "い", "noun (~さ)", [.adjI], [.adjI])
        add("そう", "い", "looks like", [.adjI], [.adjI])
        add("すぎる", "い", "too much", [.adjI], [.adjI])
        add("すぎた", "い", "too much (past)", [.adjI], [.adjI])
        add("がる", "い", "shows signs of", [.adjI], [.adjI])

        // Irregular `いい` / `よい`
        add("よく", "いい", "adverbial", [.adjI], [.adjI])
        add("よくない", "いい", "negative", [.adjI], [.adjI])
        add("よくなかった", "いい", "past negative", [.adjI], [.adjI])
        add("よかった", "いい", "past", [.adjI], [.adjI])
        add("よかったら", "いい", "conditional", [.adjI], [.adjI])
        add("よくて", "いい", "te-form", [.adjI], [.adjI])
        add("よければ", "いい", "conditional", [.adjI], [.adjI])

        return rules
    }()
}
