import AppKit
import SysUtilitiesCore

@MainActor
private func runApplication() {
    let app = NSApplication.shared
    let coordinator = AppCoordinator()
    app.delegate = coordinator
    app.run()
}

runApplication()
