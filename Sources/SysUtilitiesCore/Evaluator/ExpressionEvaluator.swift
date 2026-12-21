import Foundation

/// Unified entry point for evaluating calculator expressions, physical unit conversions,
/// height shorthand (`5'11`), currency conversions, and timezone lookups/conversions.
public final class ExpressionEvaluator: Sendable {
    public let currencyService: CurrencyService
    public let timezoneService: TimezoneService

    public init(
        currencyService: CurrencyService = CurrencyService(),
        timezoneService: TimezoneService = TimezoneService()
    ) {
        self.currencyService = currencyService
        self.timezoneService = timezoneService
    }

    /// Evaluates `rawQuery`, returning `nil` if it does not look like a calculation or conversion.
    public func evaluate(_ rawQuery: String, now: Date = Date()) -> EvaluationResult? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        // 1. Height shorthand such as `5'11`, `5'11"`, `5'11 in cm`
        if let heightResult = evaluateHeightShorthand(query) {
            return heightResult
        }

        // 2. Explicit unit/currency conversion syntax: `<left> (to|in|into|as|->) <target>`
        if let explicitResult = evaluateExplicitConversion(query) {
            return explicitResult
        }

        // 3. Implicit unit/currency conversion syntax: `<expr> <unitOrCurrency>` or `$50`
        if let implicitResult = evaluateImplicitConversion(query) {
            return implicitResult
        }

        // 4. Timezone lookup or time conversion (`tokyo time`, `japan time`, `jst`, `3pm pst to jst`)
        if let timezoneResult = timezoneService.evaluate(query, now: now) {
            return timezoneResult
        }

        // 5. Plain mathematical expression
        if let value = MathParser.evaluate(query, requireOperatorOrFunction: true) {
            let formatted = MathParser.formatNumber(value)
            let copyable = MathParser.formatNumber(value, grouping: false)
            return EvaluationResult(
                kind: .calculation,
                inputSummary: query,
                formattedAnswer: formatted,
                copyValue: copyable,
                detail: "Press Enter to copy result"
            )
        }

        return nil
    }

    // MARK: - Height Shorthand (`5'11`, `5'11" to cm`)

    private func evaluateHeightShorthand(_ query: String) -> EvaluationResult? {
        let pattern = #"^(-?\d+(?:\.\d+)?)\s*(?:'|ft)\s*(\d+(?:\.\d+)?)\s*(?:"|in)?(?:\s+(?:to|in|into|as|->)\s+(.+))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(query.startIndex..., in: query)
        guard let match = regex.firstMatch(in: query, range: range),
              let feetRange = Range(match.range(at: 1), in: query),
              let inchesRange = Range(match.range(at: 2), in: query),
              let feet = Double(query[feetRange]),
              let inches = Double(query[inchesRange]) else {
            return nil
        }

        let totalInches = feet * 12.0 + inches
        let targetRaw = Range(match.range(at: 3), in: query).map { String(query[$0]) } ?? "cm"
        guard let inchesUnit = UnitRegistry.resolve("in"),
              let targetUnit = UnitRegistry.resolve(targetRaw),
              let converted = UnitRegistry.convert(value: totalInches, from: inchesUnit, to: targetUnit) else {
            return nil
        }

        let formattedNumber = MathParser.formatNumber(converted, maxFractionDigits: 2)
        let answer = "\(formattedNumber) \(targetUnit.displaySymbol)"
        return EvaluationResult(
            kind: .unitConversion,
            inputSummary: "\(Int(feet))'\(MathParser.formatNumber(inches, maxFractionDigits: 1, grouping: false))\"",
            formattedAnswer: answer,
            copyValue: formattedNumber,
            detail: "Height conversion -> \(targetUnit.displaySymbol)"
        )
    }

    // MARK: - Explicit Conversion (`100 usd to inr`, `180 cm in ft`)

    private func evaluateExplicitConversion(_ query: String) -> EvaluationResult? {
        let pattern = #"^(.+?)\s+(?:to|in|into|as|->)\s+([a-zA-Z°$€£¥₹/0-9 ]+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(query.startIndex..., in: query)
        guard let match = regex.firstMatch(in: query, range: range),
              let leftRange = Range(match.range(at: 1), in: query),
              let rightRange = Range(match.range(at: 2), in: query) else {
            return nil
        }

        let leftPart = String(query[leftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rightUnitToken = String(query[rightRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let (amount, sourceToken) = splitAmountAndUnit(leftPart) else { return nil }

        return convert(amount: amount, fromToken: sourceToken, toToken: rightUnitToken)
    }

    // MARK: - Implicit Conversion (`$50`, `70 kg`, `180 cm`)

    private func evaluateImplicitConversion(_ query: String) -> EvaluationResult? {
        guard let (amount, sourceToken) = splitAmountAndUnit(query) else { return nil }

        if let sourceCode = currencyService.resolveCurrencyCode(sourceToken) {
            let targetCode = currencyService.defaultTargetCurrency(for: sourceCode)
            return convert(amount: amount, fromToken: sourceToken, toToken: targetCode)
        }

        if let sourceUnit = UnitRegistry.resolve(sourceToken) {
            return convert(amount: amount, fromToken: sourceToken, toToken: sourceUnit.defaultTargetAlias)
        }

        return nil
    }

    // MARK: - Shared Conversion Core

    private func convert(amount: Double, fromToken: String, toToken: String) -> EvaluationResult? {
        // Check currency conversion first
        if let srcCode = currencyService.resolveCurrencyCode(fromToken),
           let dstCode = currencyService.resolveCurrencyCode(toToken),
           srcCode != dstCode,
           let outcome = currencyService.convert(amount: amount, from: srcCode, to: dstCode) {
            let srcStr = MathParser.formatNumber(amount, maxFractionDigits: 2)
            let dstStr = MathParser.formatNumber(outcome.value, maxFractionDigits: 2)
            let copyStr = MathParser.formatNumber(outcome.value, maxFractionDigits: 2, grouping: false)
            return EvaluationResult(
                kind: .currencyConversion,
                inputSummary: "\(srcStr) \(srcCode) -> \(dstCode)",
                formattedAnswer: "\(dstStr) \(dstCode)",
                copyValue: copyStr,
                detail: outcome.rateDescription
            )
        }

        // Check physical unit conversion
        if let srcUnit = UnitRegistry.resolve(fromToken),
           let dstUnit = UnitRegistry.resolve(toToken),
           let converted = UnitRegistry.convert(value: amount, from: srcUnit, to: dstUnit) {
            let srcStr = MathParser.formatNumber(amount, maxFractionDigits: 4)
            let dstStr = MathParser.formatNumber(converted, maxFractionDigits: 4)
            let copyStr = MathParser.formatNumber(converted, maxFractionDigits: 4, grouping: false)

            // When converting cm/m to feet, show helpful ft + in breakdown alongside decimal feet.
            var detail = "\(srcStr) \(srcUnit.displaySymbol) = \(dstStr) \(dstUnit.displaySymbol)"
            var displayAnswer = "\(dstStr) \(dstUnit.displaySymbol)"
            if srcUnit.category == .length, dstUnit.dimension == UnitLength.feet,
               let inchesUnit = UnitRegistry.resolve("in"),
               let totalInches = UnitRegistry.convert(value: amount, from: srcUnit, to: inchesUnit) {
                let ftIn = UnitRegistry.formatFeetAndInches(fromInches: totalInches)
                displayAnswer = ftIn
                detail = "\(dstStr) ft (\(srcStr) \(srcUnit.displaySymbol))"
            }

            return EvaluationResult(
                kind: .unitConversion,
                inputSummary: "\(srcStr) \(srcUnit.displaySymbol) -> \(dstUnit.displaySymbol)",
                formattedAnswer: displayAnswer,
                copyValue: copyStr,
                detail: detail
            )
        }

        return nil
    }

    /// Extracts a numeric expression and an accompanying unit/currency token from strings like:
    /// `"$50"`, `"50 usd"`, `"25 * 4 kg"`, `"100°f"`, `"70kg"`.
    private func splitAmountAndUnit(_ input: String) -> (Double, String)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Prefix currency symbols: `$50`, `€100`, `£25.50`, `¥1000`, `₹500`, `US$50`
        for symbol in ["us$", "$", "€", "£", "¥", "₹"] {
            if trimmed.lowercased().hasPrefix(symbol) {
                let rest = String(trimmed.dropFirst(symbol.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let value = MathParser.evaluate(rest, requireOperatorOrFunction: false) {
                    return (value, symbol)
                }
            }
        }

        // Trailing unit/currency token: `<expr> <unit>` or `<number><unit>`
        let pattern = #"^(.+?)\s*([a-zA-Z°$€£¥₹/][a-zA-Z°/0-9 ]*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, range: range),
              let exprRange = Range(match.range(at: 1), in: trimmed),
              let unitRange = Range(match.range(at: 2), in: trimmed) else {
            return nil
        }

        let exprPart = String(trimmed[exprRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let unitPart = String(trimmed[unitRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exprPart.isEmpty, !unitPart.isEmpty else { return nil }

        // Validate that unitPart is actually a known unit or currency before parsing exprPart.
        guard UnitRegistry.resolve(unitPart) != nil || currencyService.resolveCurrencyCode(unitPart) != nil else {
            return nil
        }
        guard let value = MathParser.evaluate(exprPart, requireOperatorOrFunction: false) else {
            return nil
        }
        return (value, unitPart)
    }
}
