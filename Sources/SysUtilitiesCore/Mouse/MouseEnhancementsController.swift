import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Replaces Hammerspoon's `mouse_actions` and `reverse_mouse_scroll` modules natively
/// inside `SysUtilities` using a dedicated mouse/scroll `CGEventTap`.
public final class MouseEnhancementsController: @unchecked Sendable {
    private let onSpaceAction: @MainActor @Sendable (InstantSpaceAction) -> Void
    private let onToggleMissionControl: @MainActor @Sendable () -> Void

    private let stateLock = NSLock()
    private var reverseMouseScrollEnabled = false
    private var mouseActionsEnabled = false

    private var clickCount = 0
    private var doubleClickTimer: DispatchSourceTimer?
    private var lastNotchActionTime: TimeInterval = 0
    private var swallowNextLeftUp = false
    private var swallowNextRightUp = false
    private var swallowedOtherButtons = Set<Int64>()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private typealias CoreDockSendNotificationFn = @convention(c) (CFString, UnsafeMutableRawPointer?) -> Int32
    private static let coreDockSendNotification: CoreDockSendNotificationFn? = {
        let RTLD_DEFAULT = UnsafeMutableRawPointer(bitPattern: -2)
        return dlsym(RTLD_DEFAULT, "CoreDockSendNotification").map {
            unsafeBitCast($0, to: CoreDockSendNotificationFn.self)
        }
    }()

    public init(
        onSpaceAction: @escaping @MainActor @Sendable (InstantSpaceAction) -> Void,
        onToggleMissionControl: @escaping @MainActor @Sendable () -> Void
    ) {
        self.onSpaceAction = onSpaceAction
        self.onToggleMissionControl = onToggleMissionControl
    }

    deinit {
        stop()
    }

    /// Updates enabled toggles and installs/reconfigures/tears down the mouse/scroll `CGEventTap`.
    @MainActor
    public func configure(reverseMouseScroll: Bool, mouseActions: Bool) {
        let changed: Bool = stateLock.withLock {
            let prev = (reverseMouseScrollEnabled, mouseActionsEnabled)
            reverseMouseScrollEnabled = reverseMouseScroll
            mouseActionsEnabled = mouseActions
            if !mouseActions {
                resetClickStateLocked()
            }
            return prev != (reverseMouseScroll, mouseActions)
        }

        if !reverseMouseScroll && !mouseActions {
            teardownTap()
            return
        }

        if changed || eventTap == nil {
            installTap(reverseMouseScroll: reverseMouseScroll, mouseActions: mouseActions)
        }
    }

    public func stop() {
        stateLock.lock()
        reverseMouseScrollEnabled = false
        mouseActionsEnabled = false
        resetClickStateLocked()
        stateLock.unlock()
        teardownTap()
    }

    /// Toggles Mission Control natively (`CoreDockSendNotification` with `Mission Control.app` fallback).
    @MainActor
    public static func toggleMissionControl() {
        if let send = coreDockSendNotification {
            _ = send("com.apple.expose.awake" as CFString, nil)
            return
        }
        let mcURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        NSWorkspace.shared.open(mcURL)
    }

    /// Posts a synthetic trackpad Smart Zoom (`smartMagnify`) gesture event at the pointer.
    public static func postSmartMagnify() {
        guard let ev = CGEvent(source: nil) else { return }
        ev.setIntegerValueField(CGEventField(rawValue: 55)!, value: 29)  // kCGSEventGesture
        ev.setIntegerValueField(CGEventField(rawValue: 110)!, value: 22) // kIOHIDEventTypeZoomToggle -> .smartMagnify
        ev.post(tap: .cgSessionEventTap)
    }

    // MARK: - CGEventTap Setup

    private func installTap(reverseMouseScroll: Bool, mouseActions: Bool) {
        teardownTap()

        var mask: CGEventMask = 0
        if reverseMouseScroll {
            mask |= (1 << CGEventType.scrollWheel.rawValue)
        }
        if mouseActions {
            mask |= (1 << CGEventType.leftMouseDown.rawValue)
            mask |= (1 << CGEventType.leftMouseUp.rawValue)
            mask |= (1 << CGEventType.rightMouseDown.rawValue)
            mask |= (1 << CGEventType.rightMouseUp.rawValue)
            mask |= (1 << CGEventType.otherMouseDown.rawValue)
            mask |= (1 << CGEventType.otherMouseUp.rawValue)
        }
        guard mask != 0 else { return }

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<MouseEnhancementsController>.fromOpaque(refcon).takeUnretainedValue()
                return controller.handleCGEvent(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
    }

    private func teardownTap() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
    }

    // MARK: - Event Handling

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .scrollWheel {
            return handleScrollWheel(event)
        }

        return handleMouseButton(type: type, event: event)
    }

    private func handleScrollWheel(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let enabled: Bool = stateLock.withLock { reverseMouseScrollEnabled }
        guard enabled else { return Unmanaged.passUnretained(event) }

        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
        let dy = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let dx = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)

        guard let reversed = MouseActionsLogic.reversedMouseScrollDeltas(
            deltaY: dy,
            deltaX: dx,
            isContinuous: isContinuous
        ) else {
            return Unmanaged.passUnretained(event)
        }

        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: reversed.deltaY)
        if dx != 0 {
            event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: reversed.deltaX)
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleMouseButton(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let actionsEnabled: Bool = stateLock.withLock { mouseActionsEnabled }
        guard actionsEnabled else { return Unmanaged.passUnretained(event) }

        // Swallow matching button-up events for intercepted mouse-down gestures.
        switch type {
        case .leftMouseUp:
            let swallow: Bool = stateLock.withLock {
                let s = swallowNextLeftUp
                swallowNextLeftUp = false
                return s
            }
            return swallow ? nil : Unmanaged.passUnretained(event)

        case .rightMouseUp:
            let swallow: Bool = stateLock.withLock {
                let s = swallowNextRightUp
                swallowNextRightUp = false
                return s
            }
            return swallow ? nil : Unmanaged.passUnretained(event)

        case .otherMouseUp:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            let swallow: Bool = stateLock.withLock { swallowedOtherButtons.remove(button) != nil }
            return swallow ? nil : Unmanaged.passUnretained(event)

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            break

        default:
            return Unmanaged.passUnretained(event)
        }

        // 1. Check Notch Actions first (matches Hammerspoon notchTap priority).
        if isCursorUnderNotch(at: event.location) {
            let now = ProcessInfo.processInfo.systemUptime
            let withinCooldown: Bool = stateLock.withLock {
                if (now - lastNotchActionTime) < MouseActionsLogic.notchCooldown {
                    markSwallowLocked(type: type, button: event.getIntegerValueField(.mouseEventButtonNumber))
                    return true
                }
                return false
            }
            if withinCooldown {
                return nil
            }

            switch type {
            case .leftMouseDown:
                stateLock.withLock {
                    lastNotchActionTime = now
                    swallowNextLeftUp = true
                }
                dispatchSpaceAction(.previous)
                return nil

            case .rightMouseDown:
                stateLock.withLock {
                    lastNotchActionTime = now
                    swallowNextRightUp = true
                }
                dispatchSpaceAction(.next)
                return nil

            case .otherMouseDown:
                let button = event.getIntegerValueField(.mouseEventButtonNumber)
                if button == 2 {
                    stateLock.withLock {
                        lastNotchActionTime = now
                        _ = swallowedOtherButtons.insert(button)
                    }
                    dispatchMissionControl()
                    return nil
                }

            default:
                break
            }
        }

        // 2. Check Cmd + Extra Mouse Buttons (button 2 = middle, 3 = back, 4 = forward).
        if type == .otherMouseDown && event.flags.contains(.maskCommand) {
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            switch button {
            case 2:
                _ = stateLock.withLock { swallowedOtherButtons.insert(button) }
                handleCmdMiddleClick()
                return nil
            case 3:
                _ = stateLock.withLock { swallowedOtherButtons.insert(button) }
                dispatchSpaceAction(.previous)
                return nil
            case 4:
                _ = stateLock.withLock { swallowedOtherButtons.insert(button) }
                dispatchSpaceAction(.next)
                return nil
            default:
                break
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleCmdMiddleClick() {
        enum MiddleAction {
            case waitForSecondClick
            case triggerSmartZoom
        }

        let decision: MiddleAction = stateLock.withLock {
            clickCount += 1
            if clickCount == 1 {
                doubleClickTimer?.cancel()
                let timer = DispatchSource.makeTimerSource(queue: .main)
                timer.schedule(deadline: .now() + MouseActionsLogic.doubleClickWindow)
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    let shouldToggle: Bool = self.stateLock.withLock {
                        let valid = (self.clickCount == 1)
                        self.clickCount = 0
                        self.doubleClickTimer = nil
                        return valid
                    }
                    if shouldToggle {
                        self.dispatchMissionControl()
                    }
                }
                doubleClickTimer = timer
                timer.resume()
                return .waitForSecondClick
            } else {
                doubleClickTimer?.cancel()
                doubleClickTimer = nil
                clickCount = 0
                return .triggerSmartZoom
            }
        }

        if decision == .triggerSmartZoom {
            DispatchQueue.main.async {
                Self.postSmartMagnify()
            }
        }
    }

    private func dispatchSpaceAction(_ action: InstantSpaceAction) {
        let handler = onSpaceAction
        DispatchQueue.main.async {
            Task { @MainActor in
                handler(action)
            }
        }
    }

    private func dispatchMissionControl() {
        let handler = onToggleMissionControl
        DispatchQueue.main.async {
            Task { @MainActor in
                handler()
            }
        }
    }

    private func isCursorUnderNotch(at location: CGPoint) -> Bool {
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(location, 1, &displayID, &count) == .success, count > 0 else {
            return false
        }
        let bounds = CGDisplayBounds(displayID)
        return MouseActionsLogic.isUnderNotch(cursorLocation: location, displayBounds: bounds)
    }

    private func markSwallowLocked(type: CGEventType, button: Int64) {
        switch type {
        case .leftMouseDown: swallowNextLeftUp = true
        case .rightMouseDown: swallowNextRightUp = true
        case .otherMouseDown: swallowedOtherButtons.insert(button)
        default: break
        }
    }

    private func resetClickStateLocked() {
        doubleClickTimer?.cancel()
        doubleClickTimer = nil
        clickCount = 0
        swallowNextLeftUp = false
        swallowNextRightUp = false
        swallowedOtherButtons.removeAll()
    }
}
