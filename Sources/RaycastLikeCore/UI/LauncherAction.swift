import AppKit

/// Declarative action descriptor rendered inside the `Cmd + K` Actions menu.
///
/// Designed as a simple, extensible data model so future per-app or per-result
/// actions can be added without modifying the menu UI itself.
@MainActor
public struct LauncherAction {
    public let id: String
    public let title: String
    public let systemImage: String
    public let shortcutHint: String?
    public let isDestructive: Bool
    public let perform: @MainActor () -> Void

    public init(
        id: String,
        title: String,
        systemImage: String,
        shortcutHint: String? = nil,
        isDestructive: Bool = false,
        perform: @escaping @MainActor () -> Void
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.shortcutHint = shortcutHint
        self.isDestructive = isDestructive
        self.perform = perform
    }
}

/// Dependencies supplied by the launcher coordinator to execute item actions.
@MainActor
public struct ActionContext {
    public let appIcon: (AppEntry) -> NSImage
    public let currentShortcut: (AppEntry) -> HotkeySpec?
    public let openApp: (AppEntry) -> Void
    public let openShortcutRecorder: (AppEntry) -> Void
    public let removeShortcut: (AppEntry) -> Void
    public let copyText: (String, String) -> Void
    public let revealInFinder: (AppEntry) -> Void
    public let pasteClipboardEntry: (ClipboardEntry) -> Void
    public let previewClipboardEntry: (ClipboardEntry) -> Void
    public let togglePinClipboardEntry: (ClipboardEntry) -> Void
    public let shareClipboardEntry: (ClipboardEntry) -> Void
    public let deleteClipboardEntry: (ClipboardEntry) -> Void

    public init(
        appIcon: @escaping (AppEntry) -> NSImage,
        currentShortcut: @escaping (AppEntry) -> HotkeySpec?,
        openApp: @escaping (AppEntry) -> Void,
        openShortcutRecorder: @escaping (AppEntry) -> Void,
        removeShortcut: @escaping (AppEntry) -> Void,
        copyText: @escaping (String, String) -> Void,
        revealInFinder: @escaping (AppEntry) -> Void,
        pasteClipboardEntry: @escaping (ClipboardEntry) -> Void,
        previewClipboardEntry: @escaping (ClipboardEntry) -> Void,
        togglePinClipboardEntry: @escaping (ClipboardEntry) -> Void,
        shareClipboardEntry: @escaping (ClipboardEntry) -> Void,
        deleteClipboardEntry: @escaping (ClipboardEntry) -> Void
    ) {
        self.appIcon = appIcon
        self.currentShortcut = currentShortcut
        self.openApp = openApp
        self.openShortcutRecorder = openShortcutRecorder
        self.removeShortcut = removeShortcut
        self.copyText = copyText
        self.revealInFinder = revealInFinder
        self.pasteClipboardEntry = pasteClipboardEntry
        self.previewClipboardEntry = previewClipboardEntry
        self.togglePinClipboardEntry = togglePinClipboardEntry
        self.shareClipboardEntry = shareClipboardEntry
        self.deleteClipboardEntry = deleteClipboardEntry
    }
}

/// Single factory producing `Cmd + K` actions for any selected `SearchResult`.
@MainActor
public enum LauncherActionBuilder {
    public static func actions(
        for result: SearchResult,
        context: ActionContext
    ) -> (headerTitle: String, headerIcon: NSImage?, actions: [LauncherAction]) {
        switch result {
        case .application(let app, _, _, _):
            let existingShortcut = context.currentShortcut(app)
            var items: [LauncherAction] = [
                LauncherAction(
                    id: "app.open",
                    title: "Open \(app.name)",
                    systemImage: "arrow.up.forward.app",
                    shortcutHint: "↩",
                    perform: { context.openApp(app) }
                ),
                LauncherAction(
                    id: "app.shortcut.setup",
                    title: existingShortcut == nil
                        ? "Setup Global Shortcut…"
                        : "Change Global Shortcut (\(existingShortcut!.displayString))…",
                    systemImage: "keyboard",
                    shortcutHint: existingShortcut?.displayString,
                    perform: { context.openShortcutRecorder(app) }
                )
            ]

            if existingShortcut != nil {
                items.append(
                    LauncherAction(
                        id: "app.shortcut.remove",
                        title: "Remove Global Shortcut",
                        systemImage: "keyboard.badge.ellipsis",
                        isDestructive: true,
                        perform: { context.removeShortcut(app) }
                    )
                )
            }

            items.append(
                LauncherAction(
                    id: "app.reveal",
                    title: "Reveal in Finder",
                    systemImage: "folder",
                    perform: { context.revealInFinder(app) }
                )
            )
            items.append(
                LauncherAction(
                    id: "app.copyPath",
                    title: "Copy App Path",
                    systemImage: "doc.on.doc",
                    perform: { context.copyText(app.path, "Copied path") }
                )
            )
            if let bundleID = app.bundleID {
                items.append(
                    LauncherAction(
                        id: "app.copyBundleID",
                        title: "Copy Bundle ID",
                        systemImage: "barcode",
                        perform: { context.copyText(bundleID, "Copied \(bundleID)") }
                    )
                )
            }

            return (app.name, context.appIcon(app), items)

        case .evaluation(let eval):
            let items: [LauncherAction] = [
                LauncherAction(
                    id: "eval.copyResult",
                    title: "Copy Answer (\(eval.copyValue))",
                    systemImage: "doc.on.doc",
                    shortcutHint: "↩",
                    perform: { context.copyText(eval.copyValue, "Copied \(eval.copyValue)") }
                ),
                LauncherAction(
                    id: "eval.copyFull",
                    title: "Copy Formatted (\(eval.formattedAnswer))",
                    systemImage: "text.quote",
                    perform: { context.copyText(eval.formattedAnswer, "Copied \(eval.formattedAnswer)") }
                )
            ]
            let icon = NSImage(systemSymbolName: "equal.square.fill", accessibilityDescription: "Calculation")
            return (eval.inputSummary, icon, items)

        case .clipboard(let entry, _):
            let pinTitle = entry.isPinned ? "Unpin Entry" : "Pin to Top"
            let pinSymbol = entry.isPinned ? "pin.slash" : "pin"
            let items: [LauncherAction] = [
                LauncherAction(
                    id: "clipboard.paste",
                    title: "Paste",
                    systemImage: "doc.on.clipboard",
                    shortcutHint: "↩",
                    perform: { context.pasteClipboardEntry(entry) }
                ),
                LauncherAction(
                    id: "clipboard.preview",
                    title: "Preview",
                    systemImage: "eye",
                    shortcutHint: "⌘Y",
                    perform: { context.previewClipboardEntry(entry) }
                ),
                LauncherAction(
                    id: "clipboard.pin",
                    title: pinTitle,
                    systemImage: pinSymbol,
                    shortcutHint: "⌘P",
                    perform: { context.togglePinClipboardEntry(entry) }
                ),
                LauncherAction(
                    id: "clipboard.share",
                    title: "Share…",
                    systemImage: "square.and.arrow.up",
                    perform: { context.shareClipboardEntry(entry) }
                ),
                LauncherAction(
                    id: "clipboard.delete",
                    title: "Delete Entry",
                    systemImage: "trash",
                    isDestructive: true,
                    perform: { context.deleteClipboardEntry(entry) }
                )
            ]

            let headerSymbol: String
            switch entry.kind {
            case .text: headerSymbol = "doc.text"
            case .image: headerSymbol = "photo"
            case .video: headerSymbol = "film"
            case .file: headerSymbol = "doc"
            }
            let icon = NSImage(systemSymbolName: headerSymbol, accessibilityDescription: entry.kind.rawValue)
            return (entry.displayTitle, icon, items)
        }
    }
}
