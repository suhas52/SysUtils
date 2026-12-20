import AppKit

/// Minimal menu-bar status item containing only Open Launcher, Settings, and Quit.
@MainActor
public final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let onOpenLauncher: () -> Void
    private let onOpenSettings: () -> Void

    public init(
        onOpenLauncher: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.onOpenLauncher = onOpenLauncher
        self.onOpenSettings = onOpenSettings
        super.init()
        setupMenu()
    }

    private func setupMenu() {
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "command.square", accessibilityDescription: "SysUtilities")
            button.image?.isTemplate = true
        }

        let menu = NSMenu()

        let openItem = NSMenuItem(title: "Open Launcher (⌘Space)", action: #selector(handleOpen), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(handleOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit SysUtilities", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func handleOpen() {
        onOpenLauncher()
    }

    @objc private func handleOpenSettings() {
        onOpenSettings()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
