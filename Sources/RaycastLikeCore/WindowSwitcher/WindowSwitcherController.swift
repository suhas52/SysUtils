import AppKit
import Foundation

/// Coordinates `WindowEnumerator`, `WindowSwitcherStateMachine`, hold-reveal timing,
/// and `WindowSwitcherPanel` for the `Cmd + Tab` window switcher.
@MainActor
public final class WindowSwitcherController {
    private let panel = WindowSwitcherPanel()
    private var stateMachine = WindowSwitcherStateMachine()
    private var windows: [SwitchableWindow] = []
    private var holdRevealWorkItem: DispatchWorkItem?
    private let onSessionEnded: () -> Void

    public init(onSessionEnded: @escaping () -> Void) {
        self.onSessionEnded = onSessionEnded
        panel.onSelectIndex = { [weak self] index in
            self?.commitIndex(index)
        }
    }

    /// Invoked on `Cmd + Tab` / `Cmd + Shift + Tab`.
    public func handleTabPressed(backward: Bool) {
        var startAtZero = false
        if !stateMachine.isSessionActive {
            let discovered = WindowEnumerator.currentSpaceWindows()
            guard !discovered.isEmpty else {
                onSessionEnded()
                return
            }
            windows = discovered
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if let frontPID, discovered[0].pid != frontPID {
                startAtZero = true
            }
        }

        let effect = stateMachine.step(
            windowCount: windows.count,
            backward: backward,
            startAtIndexZero: startAtZero
        )
        switch effect {
        case .none:
            onSessionEnded()

        case .scheduleHoldReveal:
            scheduleHoldRevealTimer()

        case .showAndSelect(let selectedIndex):
            cancelHoldRevealTimer()
            if panel.isVisible {
                panel.updateSelection(selectedIndex)
            } else {
                panel.show(windows: windows, selectedIndex: selectedIndex, onScreen: activeScreen())
            }
        }
    }

    /// Invoked on `Left` / `Right` arrow while the switcher session is active.
    public func handleArrowPressed(backward: Bool) {
        guard stateMachine.isSessionActive else { return }
        let effect = stateMachine.step(windowCount: windows.count, backward: backward)
        if case .showAndSelect(let selectedIndex) = effect {
            cancelHoldRevealTimer()
            if panel.isVisible {
                panel.updateSelection(selectedIndex)
            } else {
                panel.show(windows: windows, selectedIndex: selectedIndex, onScreen: activeScreen())
            }
        }
    }

    /// Invoked when `Cmd` is released. Commits the selected window without showing the UI
    /// if the hold timer hasn't fired yet.
    public func commitSelection() {
        cancelHoldRevealTimer()
        guard let index = stateMachine.commitOnModifierRelease(),
              index >= 0, index < windows.count else {
            cleanupSession()
            return
        }
        let target = windows[index]
        cleanupSession()
        WindowEnumerator.focus(target)
    }

    /// Cancels the active switcher session without changing window focus.
    public func cancel() {
        cancelHoldRevealTimer()
        stateMachine.cancel()
        cleanupSession()
        onSessionEnded()
    }

    private func commitIndex(_ index: Int) {
        guard index >= 0, index < windows.count else {
            cancel()
            return
        }
        let target = windows[index]
        cancelHoldRevealTimer()
        stateMachine.cancel()
        cleanupSession()
        onSessionEnded()
        WindowEnumerator.focus(target)
    }

    private func scheduleHoldRevealTimer() {
        cancelHoldRevealTimer()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard let selectedIndex = self.stateMachine.holdDelayElapsed() else { return }
            self.panel.show(
                windows: self.windows,
                selectedIndex: selectedIndex,
                onScreen: self.activeScreen()
            )
        }
        holdRevealWorkItem = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + WindowSwitcherStateMachine.holdRevealDelaySeconds,
            execute: work
        )
    }

    private func cancelHoldRevealTimer() {
        holdRevealWorkItem?.cancel()
        holdRevealWorkItem = nil
    }

    private func cleanupSession() {
        panel.hide()
        windows.removeAll()
    }

    private func activeScreen() -> NSScreen? {
        WindowEnumerator.activeScreen()
    }
}
