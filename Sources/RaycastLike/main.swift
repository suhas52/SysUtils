import AppKit
import RaycastLikeCore

@MainActor
private func runApplication() {
    let app = NSApplication.shared
    let coordinator = AppCoordinator()
    app.delegate = coordinator
    app.run()
}

runApplication()
