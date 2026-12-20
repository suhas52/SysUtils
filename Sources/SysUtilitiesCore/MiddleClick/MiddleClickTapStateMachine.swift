import Foundation
import simd

/// Pure, deterministic state machine translating quick 3-finger trackpad taps
/// into middle-click triggers (`MiddleClick` behavior).
public struct MiddleClickTapStateMachine: Sendable {
    public static let requiredFingers = 3
    public static let maxDistanceDelta: Float = 0.05
    public static let maxTimeDelta: TimeInterval = 0.30
    public static let cooldownDelta: TimeInterval = 0.09

    private var touchStartTime: TimeInterval?
    private var maybeMiddleClick = false
    private var initialSum: SIMD2<Float> = .zero
    private var latestSum: SIMD2<Float> = .zero
    private var lastEmittedTime: TimeInterval?

    public init() {}

    public mutating func reset() {
        touchStartTime = nil
        maybeMiddleClick = false
        initialSum = .zero
        latestSum = .zero
    }

    /// Processes a single multitouch contact frame (`fingerPositions` normalized `0...1`).
    /// Returns `true` when the gesture completes as a valid 3-finger tap.
    public mutating func processFrame(
        fingerPositions: [SIMD2<Float>],
        timestamp: TimeInterval
    ) -> Bool {
        if fingerPositions.isEmpty {
            return handleTouchEnd(at: timestamp)
        }

        if touchStartTime == nil {
            touchStartTime = timestamp
            maybeMiddleClick = true
            initialSum = .zero
            latestSum = .zero
        } else if maybeMiddleClick, let start = touchStartTime, (timestamp - start) > Self.maxTimeDelta {
            maybeMiddleClick = false
        }

        let count = fingerPositions.count
        if count < Self.requiredFingers {
            return false
        }

        // Strict 3-finger tap: cancel if a 4th/5th finger lands during the gesture.
        if count > Self.requiredFingers {
            maybeMiddleClick = false
            initialSum = .zero
            return false
        }

        var sum: SIMD2<Float> = .zero
        for pos in fingerPositions {
            sum += pos
        }

        if maybeMiddleClick {
            initialSum = sum
            latestSum = sum
            maybeMiddleClick = false
        } else {
            latestSum = sum
        }

        return false
    }

    private mutating func handleTouchEnd(at timestamp: TimeInterval) -> Bool {
        guard let start = touchStartTime else { return false }
        let elapsed = timestamp - start
        let startSum = initialSum
        let endSum = latestSum
        reset()

        guard startSum != .zero, elapsed >= 0, elapsed <= Self.maxTimeDelta else {
            return false
        }

        let distance = abs(startSum.x - endSum.x) + abs(startSum.y - endSum.y)
        guard distance < Self.maxDistanceDelta else {
            return false
        }

        if let last = lastEmittedTime, (timestamp - last) < Self.cooldownDelta {
            return false
        }
        lastEmittedTime = timestamp
        return true
    }
}
