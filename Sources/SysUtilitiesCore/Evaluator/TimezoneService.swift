import Foundation

/// Resolves timezone abbreviations, city/country names, UTC offsets, and IANA identifiers,
/// evaluates current-time and time-conversion queries relative to a configurable default timezone.
public final class TimezoneService: @unchecked Sendable {
    public static let defaultTimezonePrefKey = "defaultTimezoneIdentifier"

    public struct PickerOption: Sendable, Equatable {
        public let identifier: String
        public let title: String

        public init(identifier: String, title: String) {
            self.identifier = identifier
            self.title = title
        }
    }

    private struct ResolvedZone {
        let timeZone: TimeZone
        let label: String
    }

    private let lock = NSLock()
    private let userDefaults: UserDefaults?
    private var storedIdentifier: String?

    public init(
        defaultTimeZoneIdentifier: String? = nil,
        userDefaults: UserDefaults? = .standard
    ) {
        self.userDefaults = userDefaults
        if let explicit = defaultTimeZoneIdentifier {
            self.storedIdentifier = Self.sanitizedIdentifier(explicit)
        } else if let persisted = userDefaults?.string(forKey: Self.defaultTimezonePrefKey) {
            self.storedIdentifier = Self.sanitizedIdentifier(persisted)
        } else {
            self.storedIdentifier = nil
        }
    }

    /// Persisted IANA identifier (`""` when following System Local).
    public var defaultTimeZoneIdentifier: String {
        lock.withLock { storedIdentifier ?? "" }
    }

    /// Effective default timezone (falls back to `TimeZone.current` when unset or invalid).
    public var defaultTimeZone: TimeZone {
        let id = lock.withLock { storedIdentifier }
        if let id, let tz = TimeZone(identifier: id) {
            return tz
        }
        return TimeZone.current
    }

    /// Updates the default timezone (`nil` or `""` resets to System Local).
    public func setDefaultTimeZone(identifier: String?) {
        let cleaned = Self.sanitizedIdentifier(identifier)
        lock.withLock {
            storedIdentifier = cleaned
        }
        if let cleaned {
            userDefaults?.set(cleaned, forKey: Self.defaultTimezonePrefKey)
        } else {
            userDefaults?.removeObject(forKey: Self.defaultTimezonePrefKey)
        }
    }

    /// Evaluates timezone lookups (`"tokyo time"`, `"japan time"`, `"jst"`) and time conversions
    /// (`"3pm pst to jst"`, `"15:00 in tokyo"`, `"3pm pst"`, `"3pm to jst"`).
    public func evaluate(_ rawQuery: String, now: Date = Date()) -> EvaluationResult? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }

        // 1. Explicit conversion: `<time> [<sourceTZ>] (to|in|into|as|->) <targetTZ>`
        if let explicit = evaluateExplicitTimeConversion(query, now: now) {
            return explicit
        }

        // 2. Natural current-time queries: `"tokyo time"`, `"japan time"`, `"time in tokyo"`, `"local time"`
        if let currentTimeResult = evaluateCurrentTimePhrase(query, now: now) {
            return currentTimeResult
        }

        // 3. Implicit conversion: `<time> <sourceTZ>` -> default timezone (e.g., `"3pm pst"`, `"15:00 jst"`)
        if let implicit = evaluateImplicitTimeConversion(query, now: now) {
            return implicit
        }

        // 4. Standalone timezone code, UTC offset, or IANA identifier (e.g., `"jst"`, `"utc+9"`, `"Asia/Tokyo"`)
        if let standalone = resolveStandaloneToken(query) {
            return makeCurrentTimeResult(for: standalone, inputSummary: query, now: now)
        }

        return nil
    }

    /// Returns ordered picker entries for the Settings Default Timezone dropdown.
    public static func pickerOptions(now: Date = Date()) -> [PickerOption] {
        let systemTZ = TimeZone.current
        let systemLabel = "System Local (\(zoneShortDisplay(systemTZ, at: now)), \(formatUTCOffset(systemTZ, at: now)))"
        var options: [PickerOption] = [PickerOption(identifier: "", title: systemLabel)]

        var seen = Set<String>()
        for (id, cityLabel) in curatedPickerZones {
            guard let tz = TimeZone(identifier: id) else { continue }
            seen.insert(id)
            let offset = formatUTCOffset(tz, at: now)
            let abbr = zoneShortDisplay(tz, at: now)
            options.append(PickerOption(identifier: id, title: "\(cityLabel) (\(abbr), \(offset))"))
        }

        let remaining = TimeZone.knownTimeZoneIdentifiers
            .filter { !seen.contains($0) }
            .sorted()
        for id in remaining {
            guard let tz = TimeZone(identifier: id) else { continue }
            let offset = formatUTCOffset(tz, at: now)
            options.append(PickerOption(identifier: id, title: "\(id) (\(offset))"))
        }
        return options
    }

    // MARK: - Query Parsers

    private func evaluateExplicitTimeConversion(_ query: String, now: Date) -> EvaluationResult? {
        let pattern = #"^(.+?)\s+(?:to|in|into|as|->)\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)),
              let leftRange = Range(match.range(at: 1), in: query),
              let rightRange = Range(match.range(at: 2), in: query) else {
            return nil
        }

        let leftPart = String(query[leftRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rightPart = String(query[rightRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let targetZone = resolveZone(rightPart, allowCitySuffixFallback: true) else {
            return nil
        }

        let lowerLeft = leftPart.lowercased()
        if lowerLeft == "now" || lowerLeft == "time" || lowerLeft == "current time" || lowerLeft == "what time is it" {
            return makeCurrentTimeResult(for: targetZone, inputSummary: query, now: now)
        }

        // Try `<time> <sourceTZ>` first, then bare `<time>` (using default timezone as source).
        if let (parsedTime, sourceToken) = splitTimeAndZone(leftPart),
           let sourceZone = resolveZone(sourceToken, allowCitySuffixFallback: false) {
            return makeConversionResult(
                parsedTime: parsedTime,
                from: sourceZone,
                to: targetZone,
                usedDefaultSource: false,
                now: now
            )
        }

        if let parsedTime = parseClockTime(leftPart) {
            let defTZ = defaultTimeZone
            let sourceZone = ResolvedZone(timeZone: defTZ, label: Self.zoneShortDisplay(defTZ, at: now))
            return makeConversionResult(
                parsedTime: parsedTime,
                from: sourceZone,
                to: targetZone,
                usedDefaultSource: true,
                now: now
            )
        }

        return nil
    }

    private func evaluateCurrentTimePhrase(_ query: String, now: Date) -> EvaluationResult? {
        let lower = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        if lower == "local time" || lower == "my time" || lower == "default time" || lower == "current time" {
            let defTZ = defaultTimeZone
            let resolved = ResolvedZone(timeZone: defTZ, label: defTZ.identifier)
            return makeCurrentTimeResult(for: resolved, inputSummary: query, now: now)
        }

        // Prefix forms: `"time in tokyo"`, `"time at london"`, `"current time in japan"`, `"now in tokyo"`, `"time tokyo"`
        let prefixPatterns = [
            #"^(?:what\s+)?(?:current\s+)?time\s+(?:is\s+it\s+)?(?:in|at)\s+(.+)$"#,
            #"^(?:now|current)\s+(?:in|at)\s+(.+)$"#,
            #"^time\s+(.+)$"#,
        ]
        for pattern in prefixPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)),
               let targetRange = Range(match.range(at: 1), in: query) {
                let candidate = String(query[targetRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "?"))
                if let zone = resolveZone(candidate, allowCitySuffixFallback: true) {
                    return makeCurrentTimeResult(for: zone, inputSummary: query, now: now)
                }
            }
        }

        // Suffix forms: `"tokyo time"`, `"japan time"`, `"jst time"`, `"current tokyo time"`
        let suffixPattern = #"^(?:current\s+)?(.+?)\s+time$"#
        if let regex = try? NSRegularExpression(pattern: suffixPattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: query, range: NSRange(query.startIndex..., in: query)),
           let targetRange = Range(match.range(at: 1), in: query) {
            let candidate = String(query[targetRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let zone = resolveZone(candidate, allowCitySuffixFallback: true) {
                return makeCurrentTimeResult(for: zone, inputSummary: query, now: now)
            }
        }

        return nil
    }

    private func evaluateImplicitTimeConversion(_ query: String, now: Date) -> EvaluationResult? {
        guard let (parsedTime, sourceToken) = splitTimeAndZone(query),
              let sourceZone = resolveZone(sourceToken, allowCitySuffixFallback: false) else {
            return nil
        }
        let defTZ = defaultTimeZone
        let targetZone = ResolvedZone(timeZone: defTZ, label: Self.zoneShortDisplay(defTZ, at: now))
        return makeConversionResult(
            parsedTime: parsedTime,
            from: sourceZone,
            to: targetZone,
            usedDefaultSource: false,
            now: now
        )
    }

    // MARK: - Formatting

    private func makeCurrentTimeResult(
        for target: ResolvedZone,
        inputSummary: String,
        now: Date
    ) -> EvaluationResult {
        let timeStr = Self.formatTime(now, in: target.timeZone)
        let abbr = Self.zoneShortDisplay(target.timeZone, at: now)
        let dateStr = Self.formatShortDate(now, in: target.timeZone)
        let offsetStr = Self.formatUTCOffset(target.timeZone, at: now)

        let defTZ = defaultTimeZone
        let diffStr = Self.formatDifference(from: defTZ, to: target.timeZone, at: now)
        let defAbbr = Self.zoneShortDisplay(defTZ, at: now)

        let dayNote = Self.dayDeltaLabel(from: defTZ, to: target.timeZone, for: now)
        let answer = dayNote.isEmpty ? "\(timeStr) \(abbr)" : "\(timeStr) \(abbr) \(dayNote)"
        let copyable = "\(timeStr) \(abbr)"

        let relation: String
        if target.timeZone.secondsFromGMT(for: now) == defTZ.secondsFromGMT(for: now) {
            relation = "Same as default (\(defAbbr))"
        } else {
            relation = "\(diffStr) from \(defAbbr)"
        }

        let zoneName = target.timeZone.identifier
        let detail = "\(zoneName) (\(offsetStr)) · \(dateStr) · \(relation)"

        return EvaluationResult(
            kind: .timezoneConversion,
            inputSummary: inputSummary,
            formattedAnswer: answer,
            copyValue: copyable,
            detail: detail
        )
    }

    private func makeConversionResult(
        parsedTime: (hour: Int, minute: Int),
        from source: ResolvedZone,
        to target: ResolvedZone,
        usedDefaultSource: Bool,
        now: Date
    ) -> EvaluationResult? {
        var srcCal = Calendar(identifier: .gregorian)
        srcCal.timeZone = source.timeZone

        var comps = srcCal.dateComponents([.year, .month, .day], from: now)
        comps.hour = parsedTime.hour
        comps.minute = parsedTime.minute
        comps.second = 0

        guard let instant = srcCal.date(from: comps) else { return nil }

        let srcTimeStr = Self.formatTime(instant, in: source.timeZone)
        let srcAbbr = Self.zoneShortDisplay(source.timeZone, at: instant)
        let srcOffset = Self.formatUTCOffset(source.timeZone, at: instant)

        let dstTimeStr = Self.formatTime(instant, in: target.timeZone)
        let dstAbbr = Self.zoneShortDisplay(target.timeZone, at: instant)
        let dstOffset = Self.formatUTCOffset(target.timeZone, at: instant)
        let dstDateStr = Self.formatShortDate(instant, in: target.timeZone)

        let dayNote = Self.dayDeltaLabel(from: source.timeZone, to: target.timeZone, for: instant)
        let answer = dayNote.isEmpty ? "\(dstTimeStr) \(dstAbbr)" : "\(dstTimeStr) \(dstAbbr) \(dayNote)"
        let copyable = "\(dstTimeStr) \(dstAbbr)"

        let diffStr = Self.formatDifference(from: source.timeZone, to: target.timeZone, at: instant)
        let srcLabel = usedDefaultSource ? "\(srcTimeStr) \(srcAbbr) (Default)" : "\(srcTimeStr) \(srcAbbr)"
        let detail = "\(srcLabel) (\(srcOffset)) → \(target.timeZone.identifier) (\(dstOffset)) · \(dstDateStr) · \(diffStr)"

        return EvaluationResult(
            kind: .timezoneConversion,
            inputSummary: "\(srcTimeStr) \(srcAbbr) -> \(dstAbbr)",
            formattedAnswer: answer,
            copyValue: copyable,
            detail: detail
        )
    }

    // MARK: - Clock Time Parsing

    private func splitTimeAndZone(_ input: String) -> ((hour: Int, minute: Int), String)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^(\d{1,2}(?::\d{2})?\s*(?:am|pm)?)\s+([a-zA-Z0-9/_+\-: ]+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let timeRange = Range(match.range(at: 1), in: trimmed),
              let zoneRange = Range(match.range(at: 2), in: trimmed) else {
            return nil
        }

        let timeStr = String(trimmed[timeRange])
        let zoneStr = String(trimmed[zoneRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = parseClockTime(timeStr), !zoneStr.isEmpty else {
            return nil
        }
        return (parsed, zoneStr)
    }

    /// Parses `"3pm"`, `"3:30 pm"`, `"15:00"`, `"09:45"`. Rejects bare integers without `:` or `am`/`pm`
    /// so unit/currency queries like `"10 kg"` or `"50 usd"` never collide.
    private func parseClockTime(_ raw: String) -> (hour: Int, minute: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pattern = #"^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let hourRange = Range(match.range(at: 1), in: trimmed),
              let rawHour = Int(trimmed[hourRange]) else {
            return nil
        }

        let minuteRange = Range(match.range(at: 2), in: trimmed)
        let ampmRange = Range(match.range(at: 3), in: trimmed)

        // Require either minutes (`:mm`) or `am`/`pm` suffix.
        guard minuteRange != nil || ampmRange != nil else {
            return nil
        }

        let minute = minuteRange.flatMap { Int(trimmed[$0]) } ?? 0
        guard (0...59).contains(minute) else { return nil }

        if let ampmRange {
            let suffix = String(trimmed[ampmRange])
            guard (1...12).contains(rawHour) else { return nil }
            var hour = rawHour % 12
            if suffix == "pm" {
                hour += 12
            }
            return (hour, minute)
        } else {
            guard (0...23).contains(rawHour) else { return nil }
            return (rawHour, minute)
        }
    }

    // MARK: - Timezone Resolution

    private func resolveStandaloneToken(_ raw: String) -> ResolvedZone? {
        let key = Self.normalizeZoneKey(raw)
        if let tz = Self.parseUTCOffset(key) {
            return ResolvedZone(timeZone: tz, label: raw.uppercased())
        }
        if let id = Self.standaloneAbbreviations[key], let tz = Self.buildTimeZone(fromSpec: id) {
            return ResolvedZone(timeZone: tz, label: key.uppercased())
        }
        if raw.contains("/"), let tz = Self.matchKnownIdentifier(raw) {
            return ResolvedZone(timeZone: tz, label: tz.identifier)
        }
        return nil
    }

    private func resolveZone(_ raw: String, allowCitySuffixFallback: Bool) -> ResolvedZone? {
        let key = Self.normalizeZoneKey(raw)
        guard !key.isEmpty else { return nil }

        if let tz = Self.parseUTCOffset(key) {
            return ResolvedZone(timeZone: tz, label: raw.uppercased())
        }
        if let spec = Self.standaloneAbbreviations[key], let tz = Self.buildTimeZone(fromSpec: spec) {
            return ResolvedZone(timeZone: tz, label: key.uppercased())
        }
        if let spec = Self.placeAndZoneAliases[key], let tz = Self.buildTimeZone(fromSpec: spec) {
            return ResolvedZone(timeZone: tz, label: raw)
        }
        if let tz = Self.matchKnownIdentifier(raw) {
            return ResolvedZone(timeZone: tz, label: tz.identifier)
        }
        if allowCitySuffixFallback, key.count >= 4 {
            let underscoreKey = key.replacingOccurrences(of: " ", with: "_")
            if let matchID = TimeZone.knownTimeZoneIdentifiers.first(where: {
                $0.lowercased().hasSuffix("/\(underscoreKey)")
            }), let tz = TimeZone(identifier: matchID) {
                return ResolvedZone(timeZone: tz, label: tz.identifier)
            }
        }
        return nil
    }

    private static func normalizeZoneKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ".", with: "")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func sanitizedIdentifier(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              TimeZone(identifier: trimmed) != nil else {
            return nil
        }
        return trimmed
    }

    private static func matchKnownIdentifier(_ raw: String) -> TimeZone? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = TimeZone(identifier: trimmed) {
            return direct
        }
        let lower = trimmed.lowercased().replacingOccurrences(of: " ", with: "_")
        if let found = TimeZone.knownTimeZoneIdentifiers.first(where: { $0.lowercased() == lower }) {
            return TimeZone(identifier: found)
        }
        return nil
    }

    private static func buildTimeZone(fromSpec spec: String) -> TimeZone? {
        if spec.hasPrefix("OFFSET:") {
            let secondsStr = String(spec.dropFirst("OFFSET:".count))
            if let seconds = Int(secondsStr) {
                return TimeZone(secondsFromGMT: seconds)
            }
            return nil
        }
        return TimeZone(identifier: spec)
    }

    private static func parseUTCOffset(_ key: String) -> TimeZone? {
        let compact = key.replacingOccurrences(of: " ", with: "")
        if compact == "utc" || compact == "gmt" || compact == "z" {
            return TimeZone(secondsFromGMT: 0)
        }
        let pattern = #"^(?:utc|gmt)([+-])(\d{1,2})(?::?(\d{2}))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: compact, range: NSRange(compact.startIndex..., in: compact)),
              let signRange = Range(match.range(at: 1), in: compact),
              let hourRange = Range(match.range(at: 2), in: compact),
              let hours = Int(compact[hourRange]) else {
            return nil
        }
        let mins = Range(match.range(at: 3), in: compact).flatMap { Int(compact[$0]) } ?? 0
        guard hours <= 14, mins < 60 else { return nil }
        let sign = compact[signRange] == "-" ? -1 : 1
        return TimeZone(secondsFromGMT: sign * (hours * 3600 + mins * 60))
    }

    // MARK: - Formatting Helpers

    private static func formatTime(_ date: Date, in tz: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = tz
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date)
    }

    private static func formatShortDate(_ date: Date, in tz: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = tz
        formatter.dateFormat = "EEE, MMM d"
        return formatter.string(from: date)
    }

    private static func zoneShortDisplay(_ tz: TimeZone, at date: Date) -> String {
        let isDST = tz.isDaylightSavingTime(for: date)
        if let mapped = canonicalDisplayAbbreviations[tz.identifier] {
            return isDST ? (mapped.daylight ?? mapped.standard) : mapped.standard
        }
        if let abbr = tz.abbreviation(for: date), !abbr.isEmpty {
            return abbr
        }
        return formatUTCOffset(tz, at: date)
    }

    private static let canonicalDisplayAbbreviations: [String: (standard: String, daylight: String?)] = [
        "UTC": ("UTC", nil),
        "GMT": ("GMT", nil),
        "Asia/Tokyo": ("JST", nil),
        "Asia/Kolkata": ("IST", nil),
        "Asia/Calcutta": ("IST", nil),
        "Asia/Seoul": ("KST", nil),
        "Asia/Singapore": ("SGT", nil),
        "Asia/Hong_Kong": ("HKT", nil),
        "Asia/Shanghai": ("CST", nil),
        "Asia/Taipei": ("CST", nil),
        "Asia/Dubai": ("GST", nil),
        "Asia/Karachi": ("PKT", nil),
        "Asia/Bangkok": ("ICT", nil),
        "Asia/Manila": ("PHT", nil),
        "Asia/Kathmandu": ("NPT", nil),
        "Asia/Dhaka": ("BDT", nil),
        "Asia/Jakarta": ("WIB", nil),
        "Asia/Kuala_Lumpur": ("MYT", nil),
        "Asia/Jerusalem": ("IST", "IDT"),
        "Europe/London": ("GMT", "BST"),
        "Europe/Dublin": ("GMT", "IST"),
        "Europe/Lisbon": ("WET", "WEST"),
        "Europe/Paris": ("CET", "CEST"),
        "Europe/Berlin": ("CET", "CEST"),
        "Europe/Amsterdam": ("CET", "CEST"),
        "Europe/Brussels": ("CET", "CEST"),
        "Europe/Zurich": ("CET", "CEST"),
        "Europe/Madrid": ("CET", "CEST"),
        "Europe/Rome": ("CET", "CEST"),
        "Europe/Vienna": ("CET", "CEST"),
        "Europe/Warsaw": ("CET", "CEST"),
        "Europe/Prague": ("CET", "CEST"),
        "Europe/Stockholm": ("CET", "CEST"),
        "Europe/Oslo": ("CET", "CEST"),
        "Europe/Copenhagen": ("CET", "CEST"),
        "Europe/Athens": ("EET", "EEST"),
        "Europe/Helsinki": ("EET", "EEST"),
        "Europe/Istanbul": ("TRT", nil),
        "Europe/Moscow": ("MSK", nil),
        "America/New_York": ("EST", "EDT"),
        "America/Toronto": ("EST", "EDT"),
        "America/Chicago": ("CST", "CDT"),
        "America/Mexico_City": ("CST", nil),
        "America/Denver": ("MST", "MDT"),
        "America/Phoenix": ("MST", nil),
        "America/Los_Angeles": ("PST", "PDT"),
        "America/Vancouver": ("PST", "PDT"),
        "America/Anchorage": ("AKST", "AKDT"),
        "Pacific/Honolulu": ("HST", nil),
        "America/Halifax": ("AST", "ADT"),
        "America/St_Johns": ("NST", "NDT"),
        "America/Sao_Paulo": ("BRT", nil),
        "America/Argentina/Buenos_Aires": ("ART", nil),
        "Australia/Sydney": ("AEST", "AEDT"),
        "Australia/Melbourne": ("AEST", "AEDT"),
        "Australia/Brisbane": ("AEST", nil),
        "Australia/Adelaide": ("ACST", "ACDT"),
        "Australia/Perth": ("AWST", nil),
        "Pacific/Auckland": ("NZST", "NZDT"),
        "Africa/Johannesburg": ("SAST", nil),
        "Africa/Nairobi": ("EAT", nil),
        "Africa/Lagos": ("WAT", nil),
    ]

    private static func formatUTCOffset(_ tz: TimeZone, at date: Date) -> String {
        let seconds = tz.secondsFromGMT(for: date)
        if seconds == 0 { return "UTC+0" }
        let sign = seconds >= 0 ? "+" : "-"
        let absSeconds = abs(seconds)
        let hours = absSeconds / 3600
        let mins = (absSeconds % 3600) / 60
        if mins == 0 {
            return "UTC\(sign)\(hours)"
        }
        return String(format: "UTC%@%d:%02d", sign, hours, mins)
    }

    private static func formatDifference(from src: TimeZone, to dst: TimeZone, at date: Date) -> String {
        let delta = dst.secondsFromGMT(for: date) - src.secondsFromGMT(for: date)
        if delta == 0 { return "0h" }
        let sign = delta >= 0 ? "+" : "-"
        let absDelta = abs(delta)
        let hours = absDelta / 3600
        let mins = (absDelta % 3600) / 60
        if mins == 0 {
            return "\(sign)\(hours)h"
        }
        if hours == 0 {
            return "\(sign)\(mins)m"
        }
        return "\(sign)\(hours)h \(mins)m"
    }

    private static func dayDeltaLabel(from src: TimeZone, to dst: TimeZone, for date: Date) -> String {
        var srcCal = Calendar(identifier: .gregorian)
        srcCal.timeZone = src
        var dstCal = Calendar(identifier: .gregorian)
        dstCal.timeZone = dst

        let s = srcCal.dateComponents([.year, .month, .day], from: date)
        let d = dstCal.dateComponents([.year, .month, .day], from: date)
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        if let sDate = utcCal.date(from: s), let dDate = utcCal.date(from: d),
           let diff = utcCal.dateComponents([.day], from: sDate, to: dDate).day, diff != 0 {
            if diff == 1 { return "(+1 day)" }
            if diff == -1 { return "(-1 day)" }
            return diff > 0 ? "(+\(diff) days)" : "(\(diff) days)"
        }
        return ""
    }

    // MARK: - Lookup Tables

    private static let standaloneAbbreviations: [String: String] = [
        "utc": "OFFSET:0",
        "gmt": "GMT",
        "jst": "Asia/Tokyo",
        "ist": "Asia/Kolkata",
        "pst": "America/Los_Angeles",
        "pdt": "OFFSET:-25200",
        "est": "America/New_York",
        "edt": "OFFSET:-14400",
        "cst": "America/Chicago",
        "cdt": "OFFSET:-18000",
        "mst": "America/Denver",
        "mdt": "OFFSET:-21600",
        "akst": "America/Anchorage",
        "akdt": "OFFSET:-28800",
        "hst": "Pacific/Honolulu",
        "ast": "America/Halifax",
        "nst": "America/St_Johns",
        "bst": "Europe/London",
        "cet": "Europe/Paris",
        "cest": "OFFSET:7200",
        "eet": "Europe/Athens",
        "eest": "OFFSET:10800",
        "wet": "Europe/Lisbon",
        "west": "OFFSET:3600",
        "kst": "Asia/Seoul",
        "sgt": "Asia/Singapore",
        "hkt": "Asia/Hong_Kong",
        "aest": "Australia/Sydney",
        "aedt": "OFFSET:39600",
        "acst": "Australia/Adelaide",
        "acdt": "OFFSET:37800",
        "awst": "Australia/Perth",
        "nzst": "Pacific/Auckland",
        "nzdt": "OFFSET:46800",
        "ict": "Asia/Bangkok",
        "pht": "Asia/Manila",
        "pkt": "Asia/Karachi",
        "gst": "Asia/Dubai",
        "msk": "Europe/Moscow",
        "brt": "America/Sao_Paulo",
        "art": "America/Argentina/Buenos_Aires",
        "sast": "Africa/Johannesburg",
        "eat": "Africa/Nairobi",
        "wat": "Africa/Lagos",
        "trt": "Europe/Istanbul",
        "idt": "Asia/Jerusalem",
        "wib": "Asia/Jakarta",
        "wita": "Asia/Makassar",
        "wit": "Asia/Jayapura",
        "myt": "Asia/Kuala_Lumpur",
        "npt": "Asia/Kathmandu",
        "bdt": "Asia/Dhaka",
        "irst": "Asia/Tehran",
    ]

    private static let placeAndZoneAliases: [String: String] = [
        // Ambiguity-free short regional codes (used after `to`/`in` or `<city> time`, not standalone)
        "pt": "America/Los_Angeles",
        "et": "America/New_York",
        "ct": "America/Chicago",
        "mt": "America/Denver",
        "akt": "America/Anchorage",
        "aet": "Australia/Sydney",
        "nzt": "Pacific/Auckland",
        "pacific": "America/Los_Angeles",
        "eastern": "America/New_York",
        "central": "America/Chicago",
        "mountain": "America/Denver",

        // Japan & East Asia
        "japan": "Asia/Tokyo",
        "tokyo": "Asia/Tokyo",
        "osaka": "Asia/Tokyo",
        "kyoto": "Asia/Tokyo",
        "yokohama": "Asia/Tokyo",
        "sapporo": "Asia/Tokyo",
        "korea": "Asia/Seoul",
        "south korea": "Asia/Seoul",
        "seoul": "Asia/Seoul",
        "busan": "Asia/Seoul",
        "china": "Asia/Shanghai",
        "beijing": "Asia/Shanghai",
        "shanghai": "Asia/Shanghai",
        "shenzhen": "Asia/Shanghai",
        "guangzhou": "Asia/Shanghai",
        "hong kong": "Asia/Hong_Kong",
        "hk": "Asia/Hong_Kong",
        "taiwan": "Asia/Taipei",
        "taipei": "Asia/Taipei",

        // South & Southeast Asia
        "india": "Asia/Kolkata",
        "mumbai": "Asia/Kolkata",
        "delhi": "Asia/Kolkata",
        "new delhi": "Asia/Kolkata",
        "bangalore": "Asia/Kolkata",
        "bengaluru": "Asia/Kolkata",
        "hyderabad": "Asia/Kolkata",
        "chennai": "Asia/Kolkata",
        "kolkata": "Asia/Kolkata",
        "pune": "Asia/Kolkata",
        "sri lanka": "Asia/Colombo",
        "colombo": "Asia/Colombo",
        "nepal": "Asia/Kathmandu",
        "kathmandu": "Asia/Kathmandu",
        "bangladesh": "Asia/Dhaka",
        "dhaka": "Asia/Dhaka",
        "pakistan": "Asia/Karachi",
        "karachi": "Asia/Karachi",
        "lahore": "Asia/Karachi",
        "islamabad": "Asia/Karachi",
        "singapore": "Asia/Singapore",
        "sg": "Asia/Singapore",
        "thailand": "Asia/Bangkok",
        "bangkok": "Asia/Bangkok",
        "vietnam": "Asia/Ho_Chi_Minh",
        "ho chi minh": "Asia/Ho_Chi_Minh",
        "hanoi": "Asia/Ho_Chi_Minh",
        "indonesia": "Asia/Jakarta",
        "jakarta": "Asia/Jakarta",
        "bali": "Asia/Makassar",
        "malaysia": "Asia/Kuala_Lumpur",
        "kuala lumpur": "Asia/Kuala_Lumpur",
        "philippines": "Asia/Manila",
        "manila": "Asia/Manila",

        // Middle East & Africa
        "dubai": "Asia/Dubai",
        "uae": "Asia/Dubai",
        "abu dhabi": "Asia/Dubai",
        "saudi arabia": "Asia/Riyadh",
        "riyadh": "Asia/Riyadh",
        "qatar": "Asia/Qatar",
        "doha": "Asia/Qatar",
        "iran": "Asia/Tehran",
        "tehran": "Asia/Tehran",
        "israel": "Asia/Jerusalem",
        "tel aviv": "Asia/Jerusalem",
        "jerusalem": "Asia/Jerusalem",
        "egypt": "Africa/Cairo",
        "cairo": "Africa/Cairo",
        "nigeria": "Africa/Lagos",
        "lagos": "Africa/Lagos",
        "kenya": "Africa/Nairobi",
        "nairobi": "Africa/Nairobi",
        "south africa": "Africa/Johannesburg",
        "johannesburg": "Africa/Johannesburg",
        "cape town": "Africa/Johannesburg",

        // Europe
        "uk": "Europe/London",
        "england": "Europe/London",
        "britain": "Europe/London",
        "london": "Europe/London",
        "manchester": "Europe/London",
        "edinburgh": "Europe/London",
        "ireland": "Europe/Dublin",
        "dublin": "Europe/Dublin",
        "portugal": "Europe/Lisbon",
        "lisbon": "Europe/Lisbon",
        "france": "Europe/Paris",
        "paris": "Europe/Paris",
        "germany": "Europe/Berlin",
        "berlin": "Europe/Berlin",
        "munich": "Europe/Berlin",
        "frankfurt": "Europe/Berlin",
        "hamburg": "Europe/Berlin",
        "netherlands": "Europe/Amsterdam",
        "amsterdam": "Europe/Amsterdam",
        "belgium": "Europe/Brussels",
        "brussels": "Europe/Brussels",
        "switzerland": "Europe/Zurich",
        "zurich": "Europe/Zurich",
        "geneva": "Europe/Zurich",
        "spain": "Europe/Madrid",
        "madrid": "Europe/Madrid",
        "barcelona": "Europe/Madrid",
        "italy": "Europe/Rome",
        "rome": "Europe/Rome",
        "milan": "Europe/Rome",
        "sweden": "Europe/Stockholm",
        "stockholm": "Europe/Stockholm",
        "norway": "Europe/Oslo",
        "oslo": "Europe/Oslo",
        "denmark": "Europe/Copenhagen",
        "copenhagen": "Europe/Copenhagen",
        "finland": "Europe/Helsinki",
        "helsinki": "Europe/Helsinki",
        "poland": "Europe/Warsaw",
        "warsaw": "Europe/Warsaw",
        "prague": "Europe/Prague",
        "vienna": "Europe/Vienna",
        "austria": "Europe/Vienna",
        "greece": "Europe/Athens",
        "athens": "Europe/Athens",
        "turkey": "Europe/Istanbul",
        "istanbul": "Europe/Istanbul",
        "russia": "Europe/Moscow",
        "moscow": "Europe/Moscow",

        // Americas
        "new york": "America/New_York",
        "nyc": "America/New_York",
        "ny": "America/New_York",
        "manhattan": "America/New_York",
        "boston": "America/New_York",
        "miami": "America/New_York",
        "atlanta": "America/New_York",
        "philadelphia": "America/New_York",
        "washington": "America/New_York",
        "dc": "America/New_York",
        "toronto": "America/Toronto",
        "ottawa": "America/Toronto",
        "montreal": "America/Toronto",
        "chicago": "America/Chicago",
        "dallas": "America/Chicago",
        "houston": "America/Chicago",
        "austin": "America/Chicago",
        "mexico city": "America/Mexico_City",
        "denver": "America/Denver",
        "phoenix": "America/Phoenix",
        "arizona": "America/Phoenix",
        "los angeles": "America/Los_Angeles",
        "la": "America/Los_Angeles",
        "san francisco": "America/Los_Angeles",
        "sf": "America/Los_Angeles",
        "san jose": "America/Los_Angeles",
        "san diego": "America/Los_Angeles",
        "seattle": "America/Los_Angeles",
        "california": "America/Los_Angeles",
        "silicon valley": "America/Los_Angeles",
        "vancouver": "America/Vancouver",
        "alaska": "America/Anchorage",
        "anchorage": "America/Anchorage",
        "hawaii": "Pacific/Honolulu",
        "honolulu": "Pacific/Honolulu",
        "brazil": "America/Sao_Paulo",
        "sao paulo": "America/Sao_Paulo",
        "rio": "America/Sao_Paulo",
        "argentina": "America/Argentina/Buenos_Aires",
        "buenos aires": "America/Argentina/Buenos_Aires",

        // Oceania
        "australia": "Australia/Sydney",
        "sydney": "Australia/Sydney",
        "melbourne": "Australia/Sydney",
        "canberra": "Australia/Sydney",
        "brisbane": "Australia/Brisbane",
        "perth": "Australia/Perth",
        "adelaide": "Australia/Adelaide",
        "new zealand": "Pacific/Auckland",
        "auckland": "Pacific/Auckland",
        "wellington": "Pacific/Auckland",
    ]

    private static let curatedPickerZones: [(identifier: String, label: String)] = [
        ("UTC", "UTC"),
        ("America/Los_Angeles", "Los Angeles / San Francisco"),
        ("America/Denver", "Denver"),
        ("America/Chicago", "Chicago"),
        ("America/New_York", "New York"),
        ("America/Toronto", "Toronto"),
        ("America/Sao_Paulo", "São Paulo"),
        ("Europe/London", "London"),
        ("Europe/Paris", "Paris"),
        ("Europe/Berlin", "Berlin"),
        ("Europe/Zurich", "Zurich"),
        ("Europe/Amsterdam", "Amsterdam"),
        ("Europe/Athens", "Athens"),
        ("Europe/Istanbul", "Istanbul"),
        ("Europe/Moscow", "Moscow"),
        ("Asia/Dubai", "Dubai"),
        ("Asia/Karachi", "Karachi"),
        ("Asia/Kolkata", "Kolkata / Mumbai / Delhi"),
        ("Asia/Dhaka", "Dhaka"),
        ("Asia/Bangkok", "Bangkok"),
        ("Asia/Singapore", "Singapore"),
        ("Asia/Shanghai", "Beijing / Shanghai"),
        ("Asia/Hong_Kong", "Hong Kong"),
        ("Asia/Taipei", "Taipei"),
        ("Asia/Seoul", "Seoul"),
        ("Asia/Tokyo", "Tokyo"),
        ("Australia/Perth", "Perth"),
        ("Australia/Sydney", "Sydney / Melbourne"),
        ("Pacific/Auckland", "Auckland"),
        ("Pacific/Honolulu", "Honolulu"),
    ]
}
