import os

/// Per-hop processing: denoise unless bypassed, and always fail open (pass input through)
/// if the model errors so a call never drops to silence.
///
/// The denoiser handle is mutated only from the DSP thread (`processHop`). Callers on
/// UI/watchdog threads submit intent via `OSAllocatedUnfairLock`.
public final class DspChain: @unchecked Sendable {
    private let denoiser: DenoiseProcessing
    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State: Sendable {
        var pendingStrength: Int? = nil
        var pendingReset = false
        var bypass = false
    }

    public init(denoiser: DenoiseProcessing) {
        self.denoiser = denoiser
    }

    public func requestStrength(_ strength: Int) {
        state.withLock { $0.pendingStrength = max(0, min(100, strength)) }
    }

    public func requestReset() {
        state.withLock { $0.pendingReset = true }
    }

    public func setBypass(_ on: Bool) {
        state.withLock { $0.bypass = on }
    }

    /// DSP thread only. Applies pending control changes, then denoises or passes through.
    public func processHop(_ input: [Float]) -> [Float] {
        let (strength, reset, bypass): (Int?, Bool, Bool) = state.withLock {
            let s = $0.pendingStrength; $0.pendingStrength = nil
            let r = $0.pendingReset; $0.pendingReset = false
            return (s, r, $0.bypass)
        }
        if let s = strength {
            denoiser.setAttenLimitDb(s >= 100 ? 100.0 : Float(s) * 0.4)
        }
        if reset {
            denoiser.reset()
        }
        if bypass {
            return input
        }
        return denoiser.process(input) ?? input
    }
}
