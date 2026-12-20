import Foundation

/// High-performance pure Swift Japanese text utilities:
/// - Full-width ASCII & half-width Katakana normalization
/// - Katakana <-> Hiragana conversion
/// - Wanakana-compatible Romaji -> Hiragana conversion
/// - Kanji/Kana character classification & lookup variant expansion
public enum YomitanJapanese {
    /// Normalizes full-width ASCII (`Ａ`..`Ｚ`, `０`..`９`) and half-width Katakana (`ｶﾞ` -> `ガ`)
    /// into standard Unicode forms.
    public static func normalizeText(_ input: String) -> String {
        let halfToFull = convertHalfWidthKatakana(input)
        var out = String()
        out.reserveCapacity(halfToFull.count)
        for scalar in halfToFull.unicodeScalars {
            let v = scalar.value
            if v >= 0xFF01 && v <= 0xFF5E, let ascii = Unicode.Scalar(v - 0xFEE0) {
                out.unicodeScalars.append(ascii)
            } else if v == 0x3000 {
                out.append(" ")
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Converts Katakana (`ァ`..`ヶ`, `ヽ`/`ヾ`) to Hiragana while preserving prolonged sound marks (`ー`).
    public static func katakanaToHiragana(_ input: String) -> String {
        var out = String()
        out.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            let v = scalar.value
            if v >= 0x30A1 && v <= 0x30F6, let hira = Unicode.Scalar(v - 0x0060) {
                out.unicodeScalars.append(hira)
            } else if v >= 0x30FD && v <= 0x30FE, let hira = Unicode.Scalar(v - 0x0060) {
                out.unicodeScalars.append(hira)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Converts Hiragana (`ぁ`..`ゖ`) to Katakana.
    public static func hiraganaToKatakana(_ input: String) -> String {
        var out = String()
        out.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            let v = scalar.value
            if v >= 0x3041 && v <= 0x3096, let kata = Unicode.Scalar(v + 0x0060) {
                out.unicodeScalars.append(kata)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Expands `ー` in Hiragana into the corresponding vowel (`すーぱー` -> `すうぱあ`) for fuzzy matching.
    public static func expandProlongedSoundMarksToHiragana(_ hiragana: String) -> String {
        var out = String()
        out.reserveCapacity(hiragana.count)
        var prevVowel: Character?

        for ch in hiragana {
            if ch == "ー", let vowel = prevVowel {
                out.append(vowel)
                prevVowel = vowel
            } else {
                out.append(ch)
                prevVowel = prolongedHiraganaVowel(for: ch)
            }
        }
        return out
    }

    /// Converts ASCII Romaji (`taberu`, `shinjuku`, `kitte`, `n'`) to Hiragana.
    /// Returns `nil` if the input contains non-ASCII or non-romaji characters (other than whitespace/apostrophe/hyphen).
    public static func romajiToHiragana(_ raw: String) -> String? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        guard lower.unicodeScalars.allSatisfy({ $0.isASCII }) else { return nil }
        guard lower.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return nil }

        let chars = Array(lower)
        var out = String()
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "'" {
                i += 1
                continue
            }
            if ch == "-" {
                out.append("ー")
                i += 1
                continue
            }
            if ch.isWhitespace {
                i += 1
                continue
            }

            // Double consonant -> small tsu (`っ`), except `nn` -> `ん`.
            if i + 1 < chars.count,
               chars[i] == chars[i + 1],
               isConsonant(ch),
               ch != "n" {
                out.append("っ")
                i += 1
                continue
            }

            // Traditional Hepburn syllabic `m` before `b` or `p` (e.g. `shimbun` -> `しんぶん`, `tempura` -> `てんぷら`).
            if ch == "m", i + 1 < chars.count, chars[i + 1] == "b" || chars[i + 1] == "p" {
                out.append("ん")
                i += 1
                continue
            }

            // Special `n` handling (`nn` -> `ん`, `n` before consonant other than `y`/vowel -> `ん`, trailing `n` -> `ん`).
            if ch == "n" {
                if i + 1 == chars.count {
                    out.append("ん")
                    i += 1
                    continue
                }
                let next = chars[i + 1]
                if next == "n" || next == "'" {
                    out.append("ん")
                    i += 2
                    continue
                }
                if !isVowel(next) && next != "y" {
                    out.append("ん")
                    i += 1
                    continue
                }
            }

            // Try 3-char, 2-char, then 1-char romaji sequences.
            var matched = false
            for length in [3, 2, 1] where i + length <= chars.count {
                let slice = String(chars[i..<(i + length)])
                if let kana = romajiTable[slice] {
                    out.append(kana)
                    i += length
                    matched = true
                    break
                }
            }
            if !matched {
                return nil
            }
        }

        return out.isEmpty ? nil : out
    }

    /// Generates deduplicated query variants (`exact`, `normalized`, `hiragana`, `katakana`, `romaji -> hiragana`).
    public static func generateLookupVariants(for rawQuery: String) -> [String] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var variants: [String] = []
        var seen = Set<String>()
        func appendIfNew(_ value: String) {
            if !value.isEmpty && seen.insert(value).inserted {
                variants.append(value)
            }
        }

        let normalized = normalizeText(trimmed)
        appendIfNew(trimmed)
        appendIfNew(normalized)

        let hira = katakanaToHiragana(normalized)
        appendIfNew(hira)

        let kata = hiraganaToKatakana(normalized)
        appendIfNew(kata)

        let expanded = expandProlongedSoundMarksToHiragana(hira)
        appendIfNew(expanded)

        if !containsJapanese(normalized), let fromRomaji = romajiToHiragana(normalized) {
            appendIfNew(fromRomaji)
            appendIfNew(hiraganaToKatakana(fromRomaji))
        }

        return variants
    }

    /// Extracts unique CJK Kanji characters in appearance order.
    public static func extractUniqueKanji(from text: String) -> [String] {
        var result: [String] = []
        var seen = Set<Unicode.Scalar>()
        for scalar in text.unicodeScalars where isKanji(scalar) {
            if seen.insert(scalar).inserted {
                result.append(String(scalar))
            }
        }
        return result
    }

    public static func containsJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            isHiragana(scalar) || isKatakana(scalar) || isKanji(scalar)
        }
    }

    public static func isHiragana(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x3040 && scalar.value <= 0x309F
    }

    public static func isKatakana(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x30A0 && scalar.value <= 0x30FF) || (scalar.value >= 0xFF66 && scalar.value <= 0xFF9F)
    }

    public static func isKanji(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0xF900 && v <= 0xFAFF)
            || (v >= 0x20000 && v <= 0x2A6DF)
    }

    /// Splits a headword + reading into mora tokens (handling small `ゃ/ゅ/ょ/ぁ/ぃ/ぅ/ぇ/ぉ` combined
    /// with the preceding character) for Pitch Accent rendering.
    public static func splitMorae(_ reading: String) -> [String] {
        let combiners: Set<Character> = ["ゃ", "ゅ", "ょ", "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "ャ", "ュ", "ョ", "ァ", "ィ", "ゥ", "ェ", "ォ", "ゎ", "ヮ"]
        var morae: [String] = []
        for ch in reading {
            if combiners.contains(ch), !morae.isEmpty {
                morae[morae.count - 1].append(ch)
            } else {
                morae.append(String(ch))
            }
        }
        return morae
    }

    // MARK: - Internal Tables

    private static func isVowel(_ ch: Character) -> Bool {
        ch == "a" || ch == "i" || ch == "u" || ch == "e" || ch == "o"
    }

    private static func isConsonant(_ ch: Character) -> Bool {
        ch.isLetter && !isVowel(ch)
    }

    private static func prolongedHiraganaVowel(for ch: Character) -> Character? {
        switch ch {
        case "あ", "か", "が", "さ", "ざ", "た", "だ", "な", "は", "ば", "ぱ", "ま", "や", "ゃ", "ら", "わ", "ぁ":
            return "あ"
        case "い", "き", "ぎ", "し", "じ", "ち", "ぢ", "に", "ひ", "び", "ぴ", "み", "り", "ゐ", "ぃ":
            return "い"
        case "う", "く", "ぐ", "す", "ず", "つ", "づ", "ぬ", "ふ", "ぶ", "ぷ", "む", "ゆ", "ゅ", "る", "ぅ", "っ", "ゔ":
            return "う"
        case "え", "け", "げ", "せ", "ぜ", "て", "で", "ね", "へ", "べ", "ぺ", "め", "れ", "ゑ", "ぇ":
            return "え"
        case "お", "こ", "ご", "そ", "ぞ", "と", "ど", "の", "ほ", "ぼ", "ぽ", "も", "よ", "ょ", "ろ", "を", "ぉ":
            return "う"
        default:
            return nil
        }
    }

    private static func convertHalfWidthKatakana(_ input: String) -> String {
        let scalars = Array(input.unicodeScalars)
        var out = String()
        out.reserveCapacity(scalars.count)
        var i = 0

        while i < scalars.count {
            let s = scalars[i]
            if let entry = halfWidthMap[s] {
                if i + 1 < scalars.count {
                    let next = scalars[i + 1]
                    if next.value == 0xFF9E, let voiced = entry.dakuten {
                        out.append(voiced)
                        i += 2
                        continue
                    }
                    if next.value == 0xFF9F, let semiVoiced = entry.handakuten {
                        out.append(semiVoiced)
                        i += 2
                        continue
                    }
                }
                out.append(entry.base)
                i += 1
            } else {
                out.unicodeScalars.append(s)
                i += 1
            }
        }
        return out
    }

    private static let halfWidthMap: [Unicode.Scalar: (base: Character, dakuten: Character?, handakuten: Character?)] = [
        "･": ("・", nil, nil), "ｦ": ("ヲ", "ヺ", nil),
        "ｧ": ("ァ", nil, nil), "ｨ": ("ィ", nil, nil), "ｩ": ("ゥ", nil, nil), "ｪ": ("ェ", nil, nil), "ｫ": ("ォ", nil, nil),
        "ｬ": ("ャ", nil, nil), "ｭ": ("ュ", nil, nil), "ｮ": ("ョ", nil, nil), "ｯ": ("ッ", nil, nil), "ｰ": ("ー", nil, nil),
        "ｱ": ("ア", nil, nil), "ｲ": ("イ", nil, nil), "ｳ": ("ウ", "ヴ", nil), "ｴ": ("エ", nil, nil), "ｵ": ("オ", nil, nil),
        "ｶ": ("カ", "ガ", nil), "ｷ": ("キ", "ギ", nil), "ｸ": ("ク", "グ", nil), "ｹ": ("ケ", "ゲ", nil), "ｺ": ("コ", "ゴ", nil),
        "ｻ": ("サ", "ザ", nil), "ｼ": ("シ", "ジ", nil), "ｽ": ("ス", "ズ", nil), "ｾ": ("セ", "ゼ", nil), "ｿ": ("ソ", "ゾ", nil),
        "ﾀ": ("タ", "ダ", nil), "ﾁ": ("チ", "ヂ", nil), "ﾂ": ("ツ", "ヅ", nil), "ﾃ": ("テ", "デ", nil), "ﾄ": ("ト", "ド", nil),
        "ﾅ": ("ナ", nil, nil), "ﾆ": ("ニ", nil, nil), "ﾇ": ("ヌ", nil, nil), "ﾈ": ("ネ", nil, nil), "ﾉ": ("ノ", nil, nil),
        "ﾊ": ("ハ", "バ", "パ"), "ﾋ": ("ヒ", "ビ", "ピ"), "ﾌ": ("フ", "ブ", "プ"), "ﾍ": ("ヘ", "ベ", "ペ"), "ﾎ": ("ホ", "ボ", "ポ"),
        "ﾏ": ("マ", nil, nil), "ﾐ": ("ミ", nil, nil), "ﾑ": ("ム", nil, nil), "ﾒ": ("メ", nil, nil), "ﾓ": ("モ", nil, nil),
        "ﾔ": ("ヤ", nil, nil), "ﾕ": ("ユ", nil, nil), "ﾖ": ("ヨ", nil, nil),
        "ﾗ": ("ラ", nil, nil), "ﾘ": ("リ", nil, nil), "ﾙ": ("ル", nil, nil), "ﾚ": ("レ", nil, nil), "ﾛ": ("ロ", nil, nil),
        "ﾜ": ("ワ", nil, nil), "ﾝ": ("ン", nil, nil), "｡": ("。", nil, nil), "｢": ("「", nil, nil), "｣": ("」", nil, nil), "､": ("、", nil, nil)
    ]

    private static let romajiTable: [String: String] = [
        "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お",
        "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
        "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
        "sa": "さ", "si": "し", "shi": "し", "su": "す", "se": "せ", "so": "そ",
        "za": "ざ", "zi": "じ", "ji": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
        "ta": "た", "ti": "ち", "chi": "ち", "tu": "つ", "tsu": "つ", "te": "て", "to": "と",
        "da": "だ", "di": "ぢ", "du": "づ", "de": "で", "do": "ど",
        "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
        "ha": "は", "hi": "ひ", "hu": "ふ", "fu": "ふ", "he": "へ", "ho": "ほ",
        "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
        "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
        "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
        "ya": "や", "yu": "ゆ", "yo": "よ",
        "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
        "wa": "わ", "wi": "うぃ", "we": "うぇ", "wo": "を",
        "la": "ぁ", "li": "ぃ", "lu": "ぅ", "le": "ぇ", "lo": "ぉ",
        "xa": "ぁ", "xi": "ぃ", "xu": "ぅ", "xe": "ぇ", "xo": "ぉ",
        "kya": "きゃ", "kyu": "きゅ", "kyo": "きょ",
        "gya": "ぎゃ", "gyu": "ぎゅ", "gyo": "ぎょ",
        "sha": "しゃ", "shu": "しゅ", "sho": "しょ", "sya": "しゃ", "syu": "しゅ", "syo": "しょ",
        "ja": "じゃ", "ju": "じゅ", "jo": "じょ", "jya": "じゃ", "jyu": "じゅ", "jyo": "じょ",
        "cha": "ちゃ", "chu": "ちゅ", "cho": "ちょ", "tya": "ちゃ", "tyu": "ちゅ", "tyo": "ちょ",
        "nya": "にゃ", "nyu": "にゅ", "nyo": "にょ",
        "hya": "ひゃ", "hyu": "ひゅ", "hyo": "ひょ",
        "bya": "びゃ", "byu": "びゅ", "byo": "びょ",
        "pya": "ぴゃ", "pyu": "ぴゅ", "pyo": "ぴょ",
        "mya": "みゃ", "myu": "みゅ", "myo": "みょ",
        "rya": "りゃ", "ryu": "りゅ", "ryo": "りょ",
        "fa": "ふぁ", "fi": "ふぃ", "fe": "ふぇ", "fo": "ふぉ",
        "va": "ゔぁ", "vi": "ゔぃ", "vu": "ゔ", "ve": "ゔぇ", "vo": "ゔぉ"
    ]
}
