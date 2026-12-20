import Foundation

/// Health state of the Sotto noise-cancelling audio engine.
public enum SottoWatchdogState: Equatable, Sendable {
    case ok
    case overloadSoft
    case overloadHard
    case noFrames
    case silent
}

/// Watches per-hop DSP processing duration and input energy, automatically bypassing
/// denoising if CPU overload persists so active calls never drop out.
public final class SottoWatchdog: @unchecked Sendable {
    private let softSec = 0.00375
    private let hardSec = 0.0075
    private let hardSustainedFrames = 20
    private let cooldownSec = 30.0
    private let noFramesSec = 3.0
    private let silentSec = 5.0
    private let window = 50

    private var hopTimes: [Double] = []
    private var hardStreak = 0
    private var bypassing = false
    private var bypassStartedAt = 0.0
    private var lastHopAt: Double?
    private var zerosSince: Double?
    private var lastEnergyWasZero = false

    private var hopCounter = 0
    private var lastSeenHopCounter = 0

    public init() {}

    public private(set) var state: SottoWatchdogState = .ok
    public var shouldBypass: Bool { bypassing }

    public func recordHopTime(_ seconds: Double) {
        hopTimes.append(seconds)
        if hopTimes.count > window {
            hopTimes.removeFirst(hopTimes.count - window)
        }
        hopCounter += 1
    }

    public func recordCapture(energy: Float) {
        lastEnergyWasZero = energy <= 1e-8
    }

    public func tick(now: Double) {
        updateFrameClock(now: now)
        updateZeroClock(now: now)
        updateOverload(now: now)

        if let last = lastHopAt, now - last > noFramesSec {
            state = .noFrames
        } else if let z = zerosSince, now - z > silentSec {
            state = .silent
        } else if bypassing {
            state = .overloadHard
        } else if movingAvg() > softSec {
            state = .overloadSoft
        } else {
            state = .ok
        }
    }

    private func movingAvg() -> Double {
        guard !hopTimes.isEmpty else { return 0 }
        return hopTimes.reduce(0, +) / Double(hopTimes.count)
    }

    private func updateFrameClock(now: Double) {
        if hopCounter != lastSeenHopCounter {
            lastHopAt = now
            lastSeenHopCounter = hopCounter
        }
    }

    private func updateZeroClock(now: Double) {
        if lastEnergyWasZero {
            if zerosSince == nil { zerosSince = now }
        } else {
            zerosSince = nil
        }
    }

    private func updateOverload(now: Double) {
        let avg = movingAvg()
        if avg > hardSec {
            hardStreak += 1
        } else {
            hardStreak = 0
        }
        if !bypassing && hardStreak >= hardSustainedFrames {
            bypassing = true
            bypassStartedAt = now
        } else if bypassing, now - bypassStartedAt >= cooldownSec, avg < softSec {
            bypassing = false
            hardStreak = 0
        }
    }
}
