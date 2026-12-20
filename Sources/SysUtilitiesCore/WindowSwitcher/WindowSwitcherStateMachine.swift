import Foundation

/// Outcome of a `Tab` (or arrow) step inside ``WindowSwitcherStateMachine``.
public enum WindowSwitcherStepEffect: Sendable, Equatable {
    case none
    /// First `Cmd + Tab` press: wait `holdRevealDelay` before showing UI in case user releases `Cmd` quickly.
    case scheduleHoldReveal(selectedIndex: Int)
    /// Second+ `Tab` (or arrow) press: show the switcher immediately and highlight `selectedIndex`.
    case showAndSelect(selectedIndex: Int)
}

/// Pure state machine governing `Cmd + Tab` quick-switch vs. hold-to-show vs. multi-tab cycling.
///
/// Guarantees:
/// - Quick single `Cmd + Tab` release switches directly without flashing the switcher UI.
/// - Holding `Cmd` past the delay reveals the switcher UI and keeps it visible until `Cmd` release.
/// - Pressing `Tab` a second time (even before the hold delay elapses) immediately shows and cycles.
public struct WindowSwitcherStateMachine: Sendable {
    /// Delay before revealing the switcher UI when holding `Cmd` after the initial `Cmd + Tab`.
    public static let holdRevealDelaySeconds: TimeInterval = 0.15

    public private(set) var isSessionActive = false
    public private(set) var isOverlayVisible = false
    public private(set) var selectedIndex = 0
    public private(set) var windowCount = 0
    public private(set) var tabPressCount = 0

    public init() {}

    /// Processes a `Tab` or arrow step, starting a session if none is active.
    ///
    /// - Parameter startAtIndexZero: Pass `true` when the currently active app (e.g. Finder desktop
    ///   with no open Finder windows) is not represented at `windows[0]`, so the first `Cmd + Tab`
    ///   targets `windows[0]` instead of skipping it.
    public mutating func step(
        windowCount: Int,
        backward: Bool,
        startAtIndexZero: Bool = false
    ) -> WindowSwitcherStepEffect {
        if !isSessionActive {
            guard windowCount > 0 else { return .none }
            self.isSessionActive = true
            self.windowCount = windowCount
            self.tabPressCount = 1
            self.isOverlayVisible = false

            if windowCount == 1 || (startAtIndexZero && !backward) {
                self.selectedIndex = 0
            } else {
                self.selectedIndex = backward ? (windowCount - 1) : 1
            }
            return .scheduleHoldReveal(selectedIndex: self.selectedIndex)
        }

        guard self.windowCount > 0 else { return .none }
        self.tabPressCount += 1
        self.isOverlayVisible = true

        let delta = backward ? -1 : 1
        self.selectedIndex = (self.selectedIndex + delta + self.windowCount) % self.windowCount
        return .showAndSelect(selectedIndex: self.selectedIndex)
    }

    /// Invoked when the hold timer fires while `Cmd` is still held down.
    ///
    /// - Returns: The `selectedIndex` to highlight if the overlay should now be revealed, else `nil`.
    public mutating func holdDelayElapsed() -> Int? {
        guard isSessionActive, !isOverlayVisible else { return nil }
        isOverlayVisible = true
        return selectedIndex
    }

    /// Commits the current selection when `Cmd` is released, returning the chosen window index.
    public mutating func commitOnModifierRelease() -> Int? {
        guard isSessionActive else { return nil }
        let chosen = selectedIndex
        reset()
        return chosen
    }

    /// Aborts the current switching session without changing focus.
    public mutating func cancel() {
        reset()
    }

    private mutating func reset() {
        isSessionActive = false
        isOverlayVisible = false
        selectedIndex = 0
        windowCount = 0
        tabPressCount = 0
    }
}
