import ApplicationServices
import Carbon
import Foundation

/// Intercepts global keyboard shortcuts and powers the system-wide Hyper key using a single
/// `CGEventTap` at the session head:
/// 1. Converts the HID-remapped Caps Lock (`F18`) into `Control + Command + Option` while held,
///    swallowing standalone taps so quick presses do nothing.
/// 2. Intercepts `Cmd + Tab` / `Cmd + Shift + Tab` to drive the Space-scoped window switcher
///    and detect `Cmd` release via `.flagsChanged`.
/// 3. Intercepts the reserved `Cmd + Space` launcher toggle (swallowed so Spotlight does not appear).
/// 4. Dispatches user-configured per-app and command shortcuts persisted in SQLite.
///
/// Requires Accessibility permission (`AXIsProcessTrusted`). If permission is not yet granted,
/// this monitor polls at a low interval and activates the tap automatically the moment access is allowed.
public final class GlobalHotkeyMonitor: @unchecked Sendable {
    private let onTrigger: @MainActor @Sendable () -> Void
    private let onAppShortcut: (@MainActor @Sendable (String) -> Void)?
    private let onWindowSwitcherTab: (@MainActor @Sendable (Bool) -> Void)?
    private let onWindowSwitcherArrow: (@MainActor @Sendable (Bool) -> Void)?
    private let onWindowSwitcherCommit: (@MainActor @Sendable () -> Void)?
    private let onWindowSwitcherCancel: (@MainActor @Sendable () -> Void)?
    private let onInstantSpaceAction: (@MainActor @Sendable (InstantSpaceAction) -> Void)?
    private let onPermissionChanged: (@MainActor @Sendable (Bool) -> Void)?

    private let stateLock = NSLock()
    private var appShortcutsBySpec: [HotkeySpec: String] = [:]
    private var hyperProcessor = HyperKeyProcessor(isEnabled: true)
    private var recordingSuspended = false
    private var windowSwitcherEnabled = true
    private var instantSpaceSwitcherEnabled = true
    private var windowSwitcherActive = false
    private var swallowedKeyUpCodes = Set<UInt16>()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var retryTimer: Timer?
    private var lastReportedTrustState: Bool?

    public init(
        onTrigger: @escaping @MainActor @Sendable () -> Void,
        onAppShortcut: (@MainActor @Sendable (String) -> Void)? = nil,
        onWindowSwitcherTab: (@MainActor @Sendable (Bool) -> Void)? = nil,
        onWindowSwitcherArrow: (@MainActor @Sendable (Bool) -> Void)? = nil,
        onWindowSwitcherCommit: (@MainActor @Sendable () -> Void)? = nil,
        onWindowSwitcherCancel: (@MainActor @Sendable () -> Void)? = nil,
        onInstantSpaceAction: (@MainActor @Sendable (InstantSpaceAction) -> Void)? = nil,
        onPermissionChanged: (@MainActor @Sendable (Bool) -> Void)? = nil
    ) {
        self.onTrigger = onTrigger
        self.onAppShortcut = onAppShortcut
        self.onWindowSwitcherTab = onWindowSwitcherTab
        self.onWindowSwitcherArrow = onWindowSwitcherArrow
        self.onWindowSwitcherCommit = onWindowSwitcherCommit
        self.onWindowSwitcherCancel = onWindowSwitcherCancel
        self.onInstantSpaceAction = onInstantSpaceAction
        self.onPermissionChanged = onPermissionChanged
    }

    /// Enables or disables instant `Hyper + J/K/1..0` Space switching.
    public func setInstantSpaceSwitcherEnabled(_ enabled: Bool) {
        stateLock.lock()
        instantSpaceSwitcherEnabled = enabled
        stateLock.unlock()
    }

    /// Enables or disables `Cmd + Tab` window switcher interception.
    public func setWindowSwitcherEnabled(_ enabled: Bool) {
        stateLock.lock()
        windowSwitcherEnabled = enabled
        if !enabled {
            windowSwitcherActive = false
        }
        stateLock.unlock()
    }

    /// Clears the active `Cmd + Tab` session flag (for example if cancelled via UI).
    public func clearWindowSwitcherSession() {
        stateLock.lock()
        windowSwitcherActive = false
        stateLock.unlock()
    }

    /// Enables or disables Hyper key processing inside the event tap.
    public func setHyperKeyEnabled(_ enabled: Bool) {
        stateLock.lock()
        hyperProcessor.isEnabled = enabled
        stateLock.unlock()
    }

    /// Clears any held Hyper key state (for example on system wake).
    public func resetHyperState() {
        stateLock.lock()
        hyperProcessor.reset()
        stateLock.unlock()
    }

    /// Replaces the active per-app global shortcut table atomically.
    public func setAppShortcuts(_ records: [String: AppShortcutRecord]) {
        var mapping: [HotkeySpec: String] = [:]
        mapping.reserveCapacity(records.count)
        for (appKey, record) in records {
            mapping[record.spec] = appKey
        }
        stateLock.lock()
        appShortcutsBySpec = mapping
        stateLock.unlock()
    }

    /// Temporarily suspends custom app shortcuts (while keeping `Cmd + Space` or shortcut recording
    /// clean) so pressing an existing app shortcut inside the recorder reassigns it instead of launching.
    public func setRecordingSuspended(_ suspended: Bool) {
        stateLock.lock()
        recordingSuspended = suspended
        stateLock.unlock()
    }

    deinit {
        stop()
    }

    /// Returns whether the process currently holds macOS Accessibility trust.
    public static func isAccessibilityTrusted(promptIfNeeded: Bool = false) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: promptIfNeeded ? kCFBooleanTrue! : kCFBooleanFalse!] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Starts monitoring for `Cmd + Space`. Prompts for Accessibility if `promptIfNeeded` is true.
    @MainActor
    public func start(promptIfNeeded: Bool = true) {
        let trusted = Self.isAccessibilityTrusted(promptIfNeeded: promptIfNeeded)
        reportPermissionIfChanged(trusted)

        if installEventTap() {
            stopRetryTimer()
            return
        }

        startRetryTimer()
    }

    /// Tears down the active `CGEventTap` and any pending permission retry timer.
    public func stop() {
        stopRetryTimer()
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
    }

    @MainActor
    private func startRetryTimer() {
        guard retryTimer == nil else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let trusted = Self.isAccessibilityTrusted(promptIfNeeded: false)
                self.reportPermissionIfChanged(trusted)
                if trusted && self.installEventTap() {
                    self.stopRetryTimer()
                }
            }
        }
    }

    private func stopRetryTimer() {
        retryTimer?.invalidate()
        retryTimer = nil
    }

    @MainActor
    private func reportPermissionIfChanged(_ trusted: Bool) {
        guard lastReportedTrustState != trusted else { return }
        lastReportedTrustState = trusted
        onPermissionChanged?(trusted)
    }

    @MainActor
    @discardableResult
    private func installEventTap() -> Bool {
        if eventTap != nil { return true }

        let eventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handleCGEvent(type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        reportPermissionIfChanged(true)
        return true
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            hyperProcessor.reset()
            let wasSwitching = windowSwitcherActive
            windowSwitcherActive = false
            stateLock.unlock()
            if wasSwitching, let cancelHandler = onWindowSwitcherCancel {
                DispatchQueue.main.async {
                    Task { @MainActor in cancelHandler() }
                }
            }
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        let rawKeyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard rawKeyCode >= 0 && rawKeyCode <= Int64(UInt16.max) else {
            return Unmanaged.passUnretained(event)
        }
        let keyCode = UInt16(rawKeyCode)

        stateLock.lock()
        let hyperAction = hyperProcessor.process(type: type, keyCode: keyCode, flags: event.flags)
        stateLock.unlock()

        switch hyperAction {
        case .swallow:
            return nil
        case .rewriteFlags(let rewrittenFlags):
            event.flags = rewrittenFlags
        case .passThrough:
            break
        }

        if type == .flagsChanged {
            stateLock.lock()
            let shouldCommit = windowSwitcherActive && !event.flags.contains(.maskCommand)
            if shouldCommit {
                windowSwitcherActive = false
            }
            stateLock.unlock()

            if shouldCommit, let commitHandler = onWindowSwitcherCommit {
                DispatchQueue.main.async {
                    Task { @MainActor in
                        commitHandler()
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyUp {
            stateLock.lock()
            let shouldSwallow = swallowedKeyUpCodes.remove(keyCode) != nil
            stateLock.unlock()
            return shouldSwallow ? nil : Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let pressedSpec = HotkeySpec(
            keyCode: keyCode,
            modifiers: HotkeyModifiers(cgFlags: event.flags)
        )
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        // Handle Cmd+Tab / Cmd+Shift+Tab and active-session navigation (Left/Right/Esc).
        stateLock.lock()
        let switcherEnabled = windowSwitcherEnabled && !recordingSuspended
        let isSwitching = windowSwitcherActive
        stateLock.unlock()

        if switcherEnabled && (pressedSpec == HotkeySpec.windowSwitcher || pressedSpec == HotkeySpec.windowSwitcherBackward) {
            stateLock.lock()
            windowSwitcherActive = true
            swallowedKeyUpCodes.insert(keyCode)
            stateLock.unlock()

            if !isRepeat, let tabHandler = onWindowSwitcherTab {
                let backward = pressedSpec.modifiers.contains(.shift)
                DispatchQueue.main.async {
                    Task { @MainActor in
                        tabHandler(backward)
                    }
                }
            }
            return nil
        }

        if isSwitching {
            if keyCode == UInt16(kVK_Escape) {
                stateLock.lock()
                windowSwitcherActive = false
                swallowedKeyUpCodes.insert(keyCode)
                stateLock.unlock()

                if let cancelHandler = onWindowSwitcherCancel {
                    DispatchQueue.main.async {
                        Task { @MainActor in
                            cancelHandler()
                        }
                    }
                }
                return nil
            }

            if keyCode == UInt16(kVK_RightArrow) || keyCode == UInt16(kVK_LeftArrow) {
                stateLock.lock()
                swallowedKeyUpCodes.insert(keyCode)
                stateLock.unlock()

                let backward = (keyCode == UInt16(kVK_LeftArrow))
                if let arrowHandler = onWindowSwitcherArrow {
                    DispatchQueue.main.async {
                        Task { @MainActor in
                            arrowHandler(backward)
                        }
                    }
                }
                return nil
            }
        }

        if pressedSpec == HotkeySpec.launcherToggle {
            stateLock.lock()
            swallowedKeyUpCodes.insert(keyCode)
            stateLock.unlock()

            if !isRepeat {
                let trigger = onTrigger
                DispatchQueue.main.async {
                    Task { @MainActor in
                        trigger()
                    }
                }
            }
            return nil
        }

        stateLock.lock()
        let suspended = recordingSuspended
        let spaceSwitchEnabled = instantSpaceSwitcherEnabled && !suspended
        let matchedAppKey = suspended ? nil : appShortcutsBySpec[pressedSpec]
        let matchedSpaceAction = (matchedAppKey == nil && spaceSwitchEnabled)
            ? InstantSpaceAction.from(spec: pressedSpec)
            : nil
        if matchedAppKey != nil || matchedSpaceAction != nil {
            swallowedKeyUpCodes.insert(keyCode)
        }
        stateLock.unlock()

        if let appKey = matchedAppKey {
            if !isRepeat, let handler = onAppShortcut {
                DispatchQueue.main.async {
                    Task { @MainActor in
                        handler(appKey)
                    }
                }
            }
            return nil
        }

        if let spaceAction = matchedSpaceAction {
            if !isRepeat, let spaceHandler = onInstantSpaceAction {
                DispatchQueue.main.async {
                    Task { @MainActor in
                        spaceHandler(spaceAction)
                    }
                }
            }
            return nil
        }

        return Unmanaged.passUnretained(event)
    }
}
