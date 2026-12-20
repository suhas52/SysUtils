import AppKit
import CoreGraphics
import Foundation

/// Pure Swift implementation of animation-free macOS Space switching (matching `InstantSpaceSwitcher`).
///
/// Uses `SkyLightBridge` for current-display Space enumeration and posts DockControl + companion
/// Gesture events (`CGEvent`) augmented with macOS 27+ raw IOHID payloads when required.
@MainActor
public final class InstantSpaceSwitcherController {
    public enum Direction: Sendable, Equatable {
        case left
        case right
    }

    private static let kCGSEventTypeField = CGEventField(rawValue: 55)!
    private static let kCGEventGestureHIDType = CGEventField(rawValue: 110)!
    private static let kCGEventGestureSwipeMask = CGEventField(rawValue: 115)!
    private static let kCGEventGestureSwipeMotion = CGEventField(rawValue: 123)!
    private static let kCGEventGestureSwipeProgress = CGEventField(rawValue: 124)!
    private static let kCGEventGestureSwipePositionX = CGEventField(rawValue: 125)!
    private static let kCGEventGestureSwipePositionY = CGEventField(rawValue: 126)!
    private static let kCGEventGestureSwipeVelocityX = CGEventField(rawValue: 129)!
    private static let kCGEventGestureSwipeVelocityY = CGEventField(rawValue: 130)!
    private static let kCGEventGesturePhase = CGEventField(rawValue: 132)!
    private static let kCGEventGesturePhaseAlias = CGEventField(rawValue: 134)!
    private static let kCGEventGestureZoomDeltaY = CGEventField(rawValue: 138)!
    private static let kCGEventSourceTimestampAlias = CGEventField(rawValue: 169)!

    private static let kCGSEventGesture: Int64 = 29
    private static let kCGSEventDockControl: Int64 = 30
    private static let kIOHIDEventTypeDockSwipe: Int64 = 23
    private static let kCGGestureMotionHorizontal: Int64 = 1

    private static let phaseBegan: Int64 = 1
    private static let phaseChanged: Int64 = 2
    private static let phaseEnded: Int64 = 4

    private static let predictionTTL: CFTimeInterval = 1.0
    private static let modernFlingVelocity: Double = 9999.0
    private static let legacyGestureSpeed: Double = 2000.0

    private var predictionsByDisplayID: [String: Int] = [:]
    private var lastGestureTime: CFAbsoluteTime = 0
    private nonisolated(unsafe) var spaceObserver: NSObjectProtocol?

    public init() {
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resetPredictionsIfSettled()
            }
        }
    }

    deinit {
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
    }

    public func perform(_ action: InstantSpaceAction) {
        switch action {
        case .next:
            _ = switchSpace(direction: .right)
        case .previous:
            _ = switchSpace(direction: .left)
        case .space(let index):
            _ = switchSpace(toIndex: index)
        }
    }

    @discardableResult
    public func switchSpace(direction: Direction) -> Bool {
        if let info = SkyLightBridge.shared.currentSpaceInfoForCursorDisplay() {
            let current = predictedIndex(for: info.displayID) ?? info.currentIndex
            if direction == .left, current <= 0 {
                return false
            }
            if direction == .right, current + 1 >= info.spaceCount {
                return false
            }

            let target = (direction == .left) ? (current - 1) : (current + 1)
            guard performSwitchGesture(direction: direction, legacyVelocity: Self.legacyGestureSpeed) else {
                return false
            }
            recordPrediction(target, for: info.displayID)
            return true
        }

        return performSwitchGesture(direction: direction, legacyVelocity: Self.legacyGestureSpeed)
    }

    @discardableResult
    public func switchSpace(toIndex requestedIndex: Int) -> Bool {
        guard let info = SkyLightBridge.shared.currentSpaceInfoForCursorDisplay(), info.spaceCount > 0 else {
            return false
        }

        let targetIndex = min(max(0, requestedIndex), info.spaceCount - 1)
        let currentIndex = predictedIndex(for: info.displayID) ?? info.currentIndex

        if currentIndex == targetIndex {
            return requestedIndex < info.spaceCount
        }

        let direction: Direction = (currentIndex < targetIndex) ? .right : .left
        let steps = abs(targetIndex - currentIndex)
        let velocity = Self.legacyGestureSpeed * Double(steps)

        for _ in 0..<steps {
            guard performSwitchGesture(direction: direction, legacyVelocity: velocity) else {
                return false
            }
        }

        recordPrediction(targetIndex, for: info.displayID)
        return requestedIndex < info.spaceCount
    }

    // MARK: - Prediction Cache

    private func gesturesInFlight() -> Bool {
        (CFAbsoluteTimeGetCurrent() - lastGestureTime) < Self.predictionTTL
    }

    private func predictedIndex(for displayID: String) -> Int? {
        guard !displayID.isEmpty else { return nil }
        if !gesturesInFlight() {
            predictionsByDisplayID.removeAll()
            return nil
        }
        return predictionsByDisplayID[displayID]
    }

    private func recordPrediction(_ index: Int, for displayID: String) {
        guard !displayID.isEmpty else { return }
        predictionsByDisplayID[displayID] = index
    }

    private func resetPredictionsIfSettled() {
        if gesturesInFlight() { return }
        predictionsByDisplayID.removeAll()
    }

    // MARK: - Synthetic Dock Gesture Posting

    private func performSwitchGesture(direction: Direction, legacyVelocity: Double) -> Bool {
        lastGestureTime = CFAbsoluteTimeGetCurrent()
        return postDockSwipe(phase: Self.phaseBegan, direction: direction, legacyVelocity: legacyVelocity)
            && postDockSwipe(phase: Self.phaseChanged, direction: direction, legacyVelocity: legacyVelocity)
            && postDockSwipe(phase: Self.phaseEnded, direction: direction, legacyVelocity: legacyVelocity)
    }

    private func postDockSwipe(phase: Int64, direction: Direction, legacyVelocity: Double) -> Bool {
        if Self.requiresEventAugmentation() {
            return postModernDockSwipe(phase: phase, direction: direction)
        }

        let isRight = (direction == .right)
        let progress = isRight ? 0.000016 : -0.000016
        let vel = isRight ? legacyVelocity : -legacyVelocity

        guard let ev = CGEvent(source: nil) else { return false }
        ev.setIntegerValueField(Self.kCGSEventTypeField, value: Self.kCGSEventDockControl)
        ev.setIntegerValueField(Self.kCGEventGestureHIDType, value: Self.kIOHIDEventTypeDockSwipe)
        ev.setIntegerValueField(Self.kCGEventGesturePhase, value: phase)
        ev.setDoubleValueField(Self.kCGEventGestureSwipeProgress, value: progress)
        ev.setIntegerValueField(Self.kCGEventGestureSwipeMotion, value: Self.kCGGestureMotionHorizontal)
        ev.setDoubleValueField(Self.kCGEventGestureSwipeVelocityX, value: vel)
        ev.setDoubleValueField(Self.kCGEventGestureSwipeVelocityY, value: vel)
        ev.post(tap: .cgSessionEventTap)
        return true
    }

    private func postModernDockSwipe(phase: Int64, direction: Direction) -> Bool {
        let sign = Self.modernSwipeSign(direction: direction)

        guard let ev = CGEvent(source: nil) else { return false }
        ev.setIntegerValueField(Self.kCGSEventTypeField, value: Self.kCGSEventDockControl)
        ev.setIntegerValueField(Self.kCGEventGestureHIDType, value: Self.kIOHIDEventTypeDockSwipe)
        ev.setIntegerValueField(Self.kCGEventGesturePhase, value: phase)
        ev.setIntegerValueField(Self.kCGEventGestureSwipeMotion, value: Self.kCGGestureMotionHorizontal)
        ev.setDoubleValueField(Self.kCGEventGestureSwipeProgress, value: sign * 0.000016)
        ev.setIntegerValueField(Self.kCGEventGesturePhaseAlias, value: phase)
        ev.setDoubleValueField(Self.kCGEventGestureZoomDeltaY, value: 3.0)
        ev.setDoubleValueField(Self.kCGEventSourceTimestampAlias, value: Double(mach_absolute_time()))
        ev.setDoubleValueField(Self.kCGEventGestureSwipePositionX, value: 0.1)

        if phase == Self.phaseEnded {
            ev.setDoubleValueField(Self.kCGEventGestureSwipeVelocityX, value: sign * Self.modernFlingVelocity)
        }

        guard let augmented = Self.augmentDockSwipeEvent(ev),
              let companion = CGEvent(source: nil) else {
            return false
        }
        companion.setIntegerValueField(Self.kCGSEventTypeField, value: Self.kCGSEventGesture)

        augmented.post(tap: .cgSessionEventTap)
        companion.post(tap: .cgSessionEventTap)
        return true
    }

    // MARK: - macOS 27+ Raw IOHID Payload Builder

    static func requiresEventAugmentation() -> Bool {
        if let override = ProcessInfo.processInfo.environment["ISS_FORCE_EVENT_AUGMENTATION"] {
            return override == "1"
        }
        var size = 0
        sysctlbyname("kern.osproductversion", nil, &size, nil, 0)
        guard size > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osproductversion", &buffer, &size, nil, 0) == 0 else { return false }
        let utf8Bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let version = String(decoding: utf8Bytes, as: UTF8.self)
        guard let majorStr = version.split(separator: ".").first,
              let major = Int(majorStr) else {
            return false
        }
        return major >= 27
    }

    static func modernSwipeSign(direction: Direction) -> Double {
        var valid: DarwinBoolean = false
        let natural = CFPreferencesGetAppBooleanValue(
            "com.apple.swipescrolldirection" as CFString,
            kCFPreferencesAnyApplication,
            &valid
        )
        let isNatural = (!valid.boolValue || natural)
        let sign: Double = (direction == .right) ? -1.0 : 1.0
        return isNatural ? sign : -sign
    }

    static func doubleToFixed1616(_ value: Double) -> Int32 {
        let fixed = Int32(clamping: Int64(value * 65536.0))
        if fixed == 0 && value != 0.0 {
            return value > 0.0 ? 1 : -1
        }
        return fixed
    }

    /// Serializes `IOHIDSystemQueueElementHeader` (28B) + `IOHIDFluidTouchGestureData` (40B)
    /// + optional `IOHIDVelocityEventData` (28B) matching Apple's raw Dock swipe queue format.
    static func buildIOHIDPayload(
        timestamp: UInt64,
        phase: Int64,
        motion: Int64,
        progress: Double,
        posX: Double,
        posY: Double,
        velX: Double,
        velY: Double,
        swipeMask: Int64
    ) -> Data {
        let includeVelocity = (velX != 0.0 || velY != 0.0 || phase == phaseEnded)
        let eventCount: UInt32 = includeVelocity ? 2 : 1
        let totalSize = 28 + 40 + (includeVelocity ? 28 : 0)

        var data = Data(count: totalSize)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }

            func store<T>(_ value: T, at offset: Int) {
                var v = value
                withUnsafeBytes(of: &v) { src in
                    base.advanced(by: offset).copyMemory(from: src.baseAddress!, byteCount: src.count)
                }
            }

            // IOHIDSystemQueueElementHeader (28 bytes)
            store(timestamp, at: 0)
            store(UInt64(0), at: 8)
            store(UInt32(0), at: 16)
            store(UInt32(0), at: 20)
            store(eventCount, at: 24)

            // IOHIDFluidTouchGestureData (40 bytes at offset 28)
            let fluidOffset = 28
            store(UInt32(40), at: fluidOffset + 0)
            store(UInt32(23), at: fluidOffset + 4) // kIOHIDEventTypeFluidTouchGesture
            store(UInt32(truncatingIfNeeded: (phase & 0xFF) << 24), at: fluidOffset + 8)
            store(UInt8(0), at: fluidOffset + 12)  // depth = 0
            store(doubleToFixed1616(posX), at: fluidOffset + 16)
            store(doubleToFixed1616(posY), at: fluidOffset + 20)
            store(Int32(0), at: fluidOffset + 24)
            store(UInt32(truncatingIfNeeded: swipeMask), at: fluidOffset + 28)
            store(UInt16(truncatingIfNeeded: motion), at: fluidOffset + 32)
            store(UInt16(3), at: fluidOffset + 34) // kIOHIDGestureFlavorDockPrimary
            store(doubleToFixed1616(progress), at: fluidOffset + 36)

            if includeVelocity {
                // IOHIDVelocityEventData (28 bytes at offset 68)
                let velOffset = 68
                store(UInt32(28), at: velOffset + 0)
                store(UInt32(9), at: velOffset + 4) // kIOHIDEventTypeVelocity
                store(UInt32(0), at: velOffset + 8)
                store(UInt8(1), at: velOffset + 12) // depth = 1
                store(doubleToFixed1616(velX), at: velOffset + 16)
                store(doubleToFixed1616(velY), at: velOffset + 20)
                store(Int32(0), at: velOffset + 24)
            }
        }
        return data
    }

    static func augmentDockSwipeEvent(_ event: CGEvent) -> CGEvent? {
        guard let originalData = event.data as Data?,
              originalData.count >= 4,
              originalData[0] == 0,
              originalData[1] == 0,
              originalData[2] == 0,
              originalData[3] == 2 else {
            return nil
        }

        let phase = event.getIntegerValueField(kCGEventGesturePhase)
        let motion = event.getIntegerValueField(kCGEventGestureSwipeMotion)
        let progress = event.getDoubleValueField(kCGEventGestureSwipeProgress)
        let posX = event.getDoubleValueField(kCGEventGestureSwipePositionX)
        let posY = event.getDoubleValueField(kCGEventGestureSwipePositionY)
        let velX = event.getDoubleValueField(kCGEventGestureSwipeVelocityX)
        let velY = event.getDoubleValueField(kCGEventGestureSwipeVelocityY)
        let swipeMask = event.getIntegerValueField(kCGEventGestureSwipeMask)
        let rawTimestamp = UInt64(event.timestamp)
        let timestamp = rawTimestamp == 0 ? mach_absolute_time() : rawTimestamp

        let payload = buildIOHIDPayload(
            timestamp: timestamp,
            phase: phase,
            motion: motion,
            progress: progress,
            posX: posX,
            posY: posY,
            velX: velX,
            velY: velY,
            swipeMask: swipeMask
        )

        var newData = Data(capacity: originalData.count + 4 + payload.count)
        newData.append(originalData)
        let len = UInt16(payload.count)
        let tag: UInt16 = 4205
        newData.append(UInt8((len >> 8) & 0xFF))
        newData.append(UInt8(len & 0xFF))
        newData.append(UInt8((tag >> 8) & 0xFF))
        newData.append(UInt8(tag & 0xFF))
        newData.append(payload)

        return CGEvent(withDataAllocator: kCFAllocatorDefault, data: newData as CFData)
    }
}
