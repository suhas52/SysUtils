import AppKit
import CoreGraphics
import Foundation
import IOKit
import simd

/// Thread-safe system-wide trackpad listener translating quick 3-finger taps into middle clicks.
///
/// Uses `MultitouchSupport.framework` (`MultitouchBridge`) plus an IOKit device hot-plug
/// listener and wake-restart timer so built-in and external Magic Trackpads stay reliable.
public final class MiddleClickController: @unchecked Sendable {
    private static let sharedLock = NSLock()
    private nonisolated(unsafe) static weak var activeInstance: MiddleClickController?

    private let stateLock = NSLock()
    private var stateMachine = MiddleClickTapStateMachine()
    private var isStarted = false
    private var attachedDeviceArray: CFMutableArray?
    private var attachedDevices: [MultitouchBridge.MTDeviceRef] = []

    private var ioNotifyPort: IONotificationPortRef?
    private var ioIterator: io_iterator_t = 0
    private var restartTimer: Timer?

    private static let frameCallback: MultitouchBridge.FrameCallback = { _, touches, numTouches, timestamp, _ in
        sharedLock.lock()
        let instance = activeInstance
        sharedLock.unlock()
        guard let instance else { return }
        let typedTouches = touches?.assumingMemoryBound(to: MTTouch.self)
        instance.handleContactFrame(touches: typedTouches, count: Int(numTouches), timestamp: timestamp)
    }

    public init() {}

    deinit {
        stateLock.lock()
        isStarted = false
        stateMachine.reset()
        stateLock.unlock()

        Self.sharedLock.lock()
        if Self.activeInstance === self {
            Self.activeInstance = nil
        }
        Self.sharedLock.unlock()
    }

    @MainActor
    public func start() {
        stateLock.lock()
        let alreadyStarted = isStarted
        isStarted = true
        stateMachine.reset()
        stateLock.unlock()

        Self.sharedLock.lock()
        Self.activeInstance = self
        Self.sharedLock.unlock()

        if !alreadyStarted {
            setupHotplugListener()
            attachDevices()
        }
    }

    @MainActor
    public func stop() {
        restartTimer?.invalidate()
        restartTimer = nil

        stateLock.lock()
        isStarted = false
        stateMachine.reset()
        stateLock.unlock()

        Self.sharedLock.lock()
        if Self.activeInstance === self {
            Self.activeInstance = nil
        }
        Self.sharedLock.unlock()

        detachDevices()
        teardownHotplugListener()
    }

    /// Refreshes trackpad handles after system wake or Bluetooth trackpad connection changes.
    @MainActor
    public func scheduleRestart(delay: TimeInterval = 2.0) {
        restartTimer?.invalidate()
        restartTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.performRestart()
            }
        }
    }

    @MainActor
    private func performRestart() {
        let running: Bool = stateLock.withLock {
            let active = isStarted
            stateMachine.reset()
            return active
        }
        guard running else { return }
        detachDevices()
        attachDevices()
    }

    private func handleContactFrame(
        touches: UnsafePointer<MTTouch>?,
        count: Int,
        timestamp: Double
    ) {
        var positions: [SIMD2<Float>] = []
        if count > 0, let touches {
            positions.reserveCapacity(count)
            for i in 0..<count {
                let p = touches[i].normalizedVector.position
                positions.append(SIMD2<Float>(p.x, p.y))
            }
        }

        let effectiveTimestamp = timestamp > 0 ? timestamp : ProcessInfo.processInfo.systemUptime

        stateLock.lock()
        guard isStarted else {
            stateLock.unlock()
            return
        }
        let shouldMiddleClick = stateMachine.processFrame(
            fingerPositions: positions,
            timestamp: effectiveTimestamp
        )
        stateLock.unlock()

        if shouldMiddleClick {
            Self.emitMiddleClick()
        }
    }

    private static func emitMiddleClick() {
        let location = CGEvent(source: nil)?.location ?? .zero
        if let down = CGEvent(
            mouseEventSource: nil,
            mouseType: .otherMouseDown,
            mouseCursorPosition: location,
            mouseButton: .center
        ) {
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(
            mouseEventSource: nil,
            mouseType: .otherMouseUp,
            mouseCursorPosition: location,
            mouseButton: .center
        ) {
            up.post(tap: .cghidEventTap)
        }
    }

    private func attachDevices() {
        let bridge = MultitouchBridge.shared
        guard bridge.isAvailable else { return }
        detachDevices()
        guard let list = bridge.createDeviceList() else { return }
        attachedDeviceArray = list.array
        attachedDevices = list.devices
        for device in list.devices {
            bridge.start(device: device, callback: Self.frameCallback)
        }
    }

    private func detachDevices() {
        let bridge = MultitouchBridge.shared
        for device in attachedDevices {
            bridge.stop(device: device, callback: Self.frameCallback)
        }
        attachedDevices.removeAll()
        attachedDeviceArray = nil
    }

    @MainActor
    private func setupHotplugListener() {
        guard ioNotifyPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        let runLoopSource = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)

        let rawSelf = Unmanaged.passUnretained(self).toOpaque()
        var handle: io_iterator_t = 0
        let err = IOServiceAddMatchingNotification(
            port,
            kIOFirstMatchNotification,
            IOServiceMatching("AppleMultitouchDevice"),
            { refCon, iterator in
                while case let service = IOIteratorNext(iterator), service != 0 {
                    IOObjectRelease(service)
                }
                guard let refCon else { return }
                let controller = Unmanaged<MiddleClickController>.fromOpaque(refCon).takeUnretainedValue()
                Task { @MainActor in
                    controller.scheduleRestart(delay: 2.0)
                }
            },
            rawSelf,
            &handle
        )

        guard err == KERN_SUCCESS else {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
            IONotificationPortDestroy(port)
            return
        }

        while case let service = IOIteratorNext(handle), service != 0 {
            IOObjectRelease(service)
        }

        ioNotifyPort = port
        ioIterator = handle
    }

    private func teardownHotplugListener() {
        if ioIterator != 0 {
            IOObjectRelease(ioIterator)
            ioIterator = 0
        }
        if let port = ioNotifyPort {
            let runLoopSource = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
            IONotificationPortDestroy(port)
            ioNotifyPort = nil
        }
    }
}
