import Foundation

/// Outcome of evaluating a calculator or unit/currency conversion query.
public struct EvaluationResult: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case calculation
        case unitConversion
        case currencyConversion
        case timezoneConversion
    }

    public let kind: Kind
    /// Normalized representation of what was evaluated (e.g., `180 cm -> ft in`).
    public let inputSummary: String
    /// Human-readable answer shown prominently in the launcher row.
    public let formattedAnswer: String
    /// Plain value copied to clipboard when the user presses Enter.
    public let copyValue: String
    /// Secondary detail shown below or beside the answer (e.g., exchange rate timestamp or unit hint).
    public let detail: String

    public init(
        kind: Kind,
        inputSummary: String,
        formattedAnswer: String,
        copyValue: String,
        detail: String
    ) {
        self.kind = kind
        self.inputSummary = inputSummary
        self.formattedAnswer = formattedAnswer
        self.copyValue = copyValue
        self.detail = detail
    }
}

/// Unified search row rendered by the launcher results list.
public enum SearchResult: Sendable, Equatable {
    case evaluation(EvaluationResult)
    case command(command: LauncherCommand, score: Double, launchCount: Int, matchedIndices: [Int])
    case systemSetting(pane: SystemSettingsPane, score: Double, launchCount: Int, matchedIndices: [Int])
    case application(app: AppEntry, score: Double, launchCount: Int, matchedIndices: [Int])
    case clipboard(entry: ClipboardEntry, matchedIndices: [Int])
    case emoji(item: EmojiItem)

    /// Stable identifier for diffing/selection preservation.
    public var id: String {
        switch self {
        case .evaluation(let eval):
            return "eval:\(eval.kind.rawValue):\(eval.formattedAnswer)"
        case .command(let cmd, _, _, _):
            return "cmd:\(cmd.commandKey)"
        case .systemSetting(let pane, _, _, _):
            return "syspref:\(pane.paneKey)"
        case .application(let app, _, _, _):
            return "app:\(app.appKey)"
        case .clipboard(let entry, _):
            return "clip:\(entry.id)"
        case .emoji(let item):
            return "emoji:\(item.character)"
        }
    }
}
