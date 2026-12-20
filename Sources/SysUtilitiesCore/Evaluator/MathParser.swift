import Foundation

/// Safe, zero-dependency recursive-descent mathematical expression evaluator.
///
/// Supports:
/// - Binary operators: `+`, `-`, `*` (`×`), `/` (`÷`), `%` (modulo), `^` (`**`)
/// - Unary `+` and `-`
/// - Percentage phrasing: `20% of 150`, `100 + 15%`, `250 - 10%`, `50%`
/// - Grouping parentheses `(...)` and implicit multiplication (`2pi`, `2(3+4)`)
/// - Constants: `pi`, `π`, `e`, `tau`
/// - Functions: `sqrt`, `abs`, `round`, `floor`, `ceil`, `sin`, `cos`, `tan`, `log`, `ln`, `exp`, `pow`, `min`, `max`
public enum MathParser {
    /// Evaluates `expression` and returns the numeric value if valid, or `nil` if incomplete/invalid.
    ///
    /// - Parameter requireOperatorOrFunction: When `true`, bare literals like `"42"` return `nil`
    ///   so plain numbers typed into the launcher don't clutter results as `= 42`.
    public static func evaluate(_ expression: String, requireOperatorOrFunction: Bool = true) -> Double? {
        let preprocessed = preprocess(expression)
        guard !preprocessed.isEmpty else { return nil }

        guard let tokens = tokenize(preprocessed), !tokens.isEmpty else { return nil }

        if requireOperatorOrFunction {
            let hasOperation = tokens.contains { token in
                switch token {
                case .plus, .minus, .multiply, .divide, .modulo, .power, .percent, .identifier, .ofKeyword:
                    return true
                case .number, .leftParen, .rightParen, .comma:
                    return false
                }
            }
            if !hasOperation { return nil }
        }

        var parser = Parser(tokens: tokens)
        guard let value = parser.parseExpression(), parser.isAtEnd, value.isFinite else {
            return nil
        }
        return value
    }

    /// Formats a floating-point result cleanly without IEEE-754 noise (e.g., `0.1 + 0.2 -> 0.3`).
    public static func formatNumber(_ value: Double, maxFractionDigits: Int = 8, grouping: Bool = true) -> String {
        guard value.isFinite else { return "NaN" }
        let rounded = abs(value) < 1e-12 ? 0.0 : value

        let formatter = NumberFormatter()
        formatter.numberStyle = grouping ? .decimal : .none
        formatter.usesGroupingSeparator = grouping
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = maxFractionDigits
        formatter.roundingMode = .halfUp

        // Round very tiny IEEE-754 artifacts like 0.30000000000000004 before formatting.
        let scale = pow(10.0, Double(min(maxFractionDigits + 2, 12)))
        let cleaned = (rounded * scale).rounded() / scale
        return formatter.string(from: NSNumber(value: cleaned)) ?? String(cleaned)
    }

    // MARK: - Preprocessing & Lexer

    private static func preprocess(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("=") {
            text.removeFirst()
        }
        text = text
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "π", with: " pi ")
            .replacingOccurrences(of: "**", with: "^")
            .replacingOccurrences(of: "_", with: "")

        // Remove thousands-separator commas (e.g., "1,000,000") while preserving function argument commas.
        // Pattern: digit, comma, exactly 3 digits not immediately followed by another digit.
        if let regex = try? NSRegularExpression(pattern: #"(?<=\d),(?=\d{3}(?!\d))"#) {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum Token: Equatable {
        case number(Double)
        case identifier(String)
        case ofKeyword
        case plus
        case minus
        case multiply
        case divide
        case modulo
        case power
        case percent
        case leftParen
        case rightParen
        case comma
    }

    private static func tokenize(_ input: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0

        while i < chars.count {
            let ch = chars[i]

            if ch.isWhitespace {
                i += 1
                continue
            }

            if ch.isNumber || (ch == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                let start = i
                var hasDot = (ch == ".")
                i += 1
                while i < chars.count {
                    let c = chars[i]
                    if c.isNumber {
                        i += 1
                    } else if c == "." && !hasDot {
                        hasDot = true
                        i += 1
                    } else if (c == "e" || c == "E") && i + 1 < chars.count {
                        let next = chars[i + 1]
                        if next.isNumber || ((next == "+" || next == "-") && i + 2 < chars.count && chars[i + 2].isNumber) {
                            i += (next == "+" || next == "-") ? 2 : 1
                            while i < chars.count && chars[i].isNumber { i += 1 }
                            break
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                }
                let slice = String(chars[start..<i])
                guard let num = Double(slice) else { return nil }
                tokens.append(.number(num))
                continue
            }

            if ch.isLetter {
                let start = i
                i += 1
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber) {
                    i += 1
                }
                let word = String(chars[start..<i]).lowercased()
                if word == "of" {
                    tokens.append(.ofKeyword)
                } else if word == "mod" {
                    tokens.append(.modulo)
                } else {
                    tokens.append(.identifier(word))
                }
                continue
            }

            switch ch {
            case "+": tokens.append(.plus)
            case "-": tokens.append(.minus)
            case "*": tokens.append(.multiply)
            case "/": tokens.append(.divide)
            case "%": tokens.append(.percent)
            case "^": tokens.append(.power)
            case "(": tokens.append(.leftParen)
            case ")": tokens.append(.rightParen)
            case ",": tokens.append(.comma)
            default:
                return nil
            }
            i += 1
        }

        return insertImplicitMultiplication(tokens)
    }

    private static func insertImplicitMultiplication(_ rawTokens: [Token]) -> [Token] {
        var result: [Token] = []
        result.reserveCapacity(rawTokens.count)

        for token in rawTokens {
            if let prev = result.last {
                let prevIsValueEnd: Bool = switch prev {
                case .number, .rightParen, .percent: true
                case .identifier(let name): constants[name] != nil
                default: false
                }

                let currIsValueStart: Bool = switch token {
                case .leftParen, .identifier: true
                default: false
                }

                if prevIsValueEnd && currIsValueStart {
                    result.append(.multiply)
                }
            }
            result.append(token)
        }
        return result
    }

    // MARK: - Constants & Functions

    private static let constants: [String: Double] = [
        "pi": Double.pi,
        "tau": Double.pi * 2.0,
        "e": M_E
    ]

    private static func callFunction(_ name: String, args: [Double]) -> Double? {
        switch (name, args.count) {
        case ("sqrt", 1): return args[0] >= 0 ? sqrt(args[0]) : nil
        case ("abs", 1): return abs(args[0])
        case ("round", 1): return args[0].rounded()
        case ("floor", 1): return floor(args[0])
        case ("ceil", 1): return ceil(args[0])
        case ("sin", 1): return sin(args[0])
        case ("cos", 1): return cos(args[0])
        case ("tan", 1): return tan(args[0])
        case ("log", 1): return args[0] > 0 ? log10(args[0]) : nil
        case ("ln", 1): return args[0] > 0 ? log(args[0]) : nil
        case ("exp", 1): return exp(args[0])
        case ("pow", 2): return pow(args[0], args[1])
        case ("min", 1...): return args.min()
        case ("max", 1...): return args.max()
        default: return nil
        }
    }

    // MARK: - Recursive Descent Parser

    private struct Parser {
        let tokens: [Token]
        var index: Int = 0

        var isAtEnd: Bool { index >= tokens.count }
        var current: Token? { index < tokens.count ? tokens[index] : nil }

        mutating func advance() -> Token? {
            guard index < tokens.count else { return nil }
            let tok = tokens[index]
            index += 1
            return tok
        }

        mutating func parseExpression() -> Double? {
            parseAdditive()
        }

        private mutating func parseAdditive() -> Double? {
            guard var lhs = parseMultiplicative() else { return nil }

            while let tok = current {
                switch tok {
                case .plus:
                    _ = advance()
                    // Support `100 + 20%` -> 120
                    if let percentRHS = tryConsumePercentOperand() {
                        lhs += lhs * percentRHS
                    } else {
                        guard let rhs = parseMultiplicative() else { return nil }
                        lhs += rhs
                    }
                case .minus:
                    _ = advance()
                    // Support `100 - 20%` -> 80
                    if let percentRHS = tryConsumePercentOperand() {
                        lhs -= lhs * percentRHS
                    } else {
                        guard let rhs = parseMultiplicative() else { return nil }
                        lhs -= rhs
                    }
                default:
                    return lhs
                }
            }
            return lhs
        }

        private mutating func tryConsumePercentOperand() -> Double? {
            let saved = index
            guard let value = parsePower(), current == .percent else {
                index = saved
                return nil
            }
            // Only treat as relative percent when not followed by `of` or `*` / `/`.
            _ = advance() // consume '%'
            if current == .ofKeyword || current == .multiply || current == .divide {
                index = saved
                return nil
            }
            return value / 100.0
        }

        private mutating func parseMultiplicative() -> Double? {
            guard var lhs = parsePower() else { return nil }

            while let tok = current {
                switch tok {
                case .multiply:
                    _ = advance()
                    guard let rhs = parsePower() else { return nil }
                    lhs *= rhs
                case .divide:
                    _ = advance()
                    guard let rhs = parsePower(), rhs != 0 else { return nil }
                    lhs /= rhs
                case .modulo:
                    _ = advance()
                    guard let rhs = parsePower(), rhs != 0 else { return nil }
                    lhs = lhs.truncatingRemainder(dividingBy: rhs)
                case .percent:
                    _ = advance()
                    if current == .ofKeyword {
                        // `20% of 150`
                        _ = advance()
                        guard let rhs = parseMultiplicative() else { return nil }
                        lhs = (lhs / 100.0) * rhs
                    } else if let next = current, next == .number(0) || next == .leftParen {
                        // Fall back to modulo if another primary immediately follows
                        guard let rhs = parsePower(), rhs != 0 else { return nil }
                        lhs = lhs.truncatingRemainder(dividingBy: rhs)
                    } else {
                        // Check if another factor follows `%` (e.g. `10 % 3`)
                        let saved = index
                        if let rhs = parsePower(), rhs != 0 {
                            lhs = lhs.truncatingRemainder(dividingBy: rhs)
                        } else {
                            index = saved
                            lhs /= 100.0
                        }
                    }
                default:
                    return lhs
                }
            }
            return lhs
        }

        private mutating func parsePower() -> Double? {
            guard let base = parseUnary() else { return nil }
            if current == .power {
                _ = advance()
                guard let exponent = parsePower() else { return nil }
                return pow(base, exponent)
            }
            return base
        }

        private mutating func parseUnary() -> Double? {
            if current == .plus {
                _ = advance()
                return parseUnary()
            }
            if current == .minus {
                _ = advance()
                guard let value = parseUnary() else { return nil }
                return -value
            }
            return parsePrimary()
        }

        private mutating func parsePrimary() -> Double? {
            guard let tok = advance() else { return nil }

            switch tok {
            case .number(let val):
                return val

            case .identifier(let name):
                if let constant = MathParser.constants[name] {
                    return constant
                }
                guard current == .leftParen else { return nil }
                _ = advance() // '('
                var args: [Double] = []
                if current != .rightParen {
                    while true {
                        guard let arg = parseExpression() else { return nil }
                        args.append(arg)
                        if current == .comma {
                            _ = advance()
                        } else {
                            break
                        }
                    }
                }
                guard current == .rightParen else { return nil }
                _ = advance()
                return MathParser.callFunction(name, args: args)

            case .leftParen:
                guard let value = parseExpression(), current == .rightParen else { return nil }
                _ = advance()
                return value

            default:
                return nil
            }
        }
    }
}
