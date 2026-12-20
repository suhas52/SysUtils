import AudioToolbox
import CoreAudio
import Foundation
import os
import RaycastLikeAudioRT

/// Captures the chosen physical mic, denoises each 10 ms hop on a real-time DSP
/// thread using `DeepFilterNet3`, and writes cleaned audio into the hidden
/// `"Sotto Bridge"` output device so `SottoAudio.driver` presents `"Sotto Microphone"`.
public final class AudioEngine: @unchecked Sendable {
    public enum EngineError: Error, LocalizedError, Sendable {
        case denoiserUnavailable
        case deviceNotFound(String)
        case ioProcFailed(OSStatus)
        case hopMismatch(Int)

        public var errorDescription: String? {
            switch self {
            case .denoiserUnavailable:
                return "libsotto_denoiser.dylib could not be loaded"
            case .deviceNotFound(let uid):
                return "Audio device not found (\(uid))"
            case .ioProcFailed(let status):
                return "Core Audio IOProc failed (status \(status))"
            case .hopMismatch(let hop):
                return "Unexpected denoiser hop size \(hop)"
            }
        }
    }

    private struct SendablePointer: @unchecked Sendable {
        let value: OpaquePointer
    }

    private struct SendableFloatBuffer: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<Float>
    }

    private let hop = 480
    private let sr = 48000.0
    public static let bridgeUID = "SottoBridge"
    public static let virtualMicUID = "SottoMicrophone"

    private let chain: DspChain
    private let denoiser: DFNDenoiser
    public let watchdog = SottoWatchdog()
    private let watchdogLock = NSLock()

    private var ringIn: OpaquePointer?
    private var ringOut: OpaquePointer?
    private var resampler: OpaquePointer?
    private var monoScratch: UnsafeMutableBufferPointer<Float>?
    private var rsScratch: UnsafeMutableBufferPointer<Float>?
    private var dspScratch: UnsafeMutableBufferPointer<Float>?

    private var micID = AudioDeviceID(0)
    private var bridgeID = AudioDeviceID(0)
    private var micProc: AudioDeviceIOProcID?
    private var bridgeProc: AudioDeviceIOProcID?

    private var dspThread: Thread?
    private let wake = DispatchSemaphore(value: 0)
    private let dspExited = DispatchSemaphore(value: 0)
    private let runningFlag = OSAllocatedUnfairLock(initialState: false)
    private var micChannels = 1
    private var micRate = 48000.0

    public var strength: Int = 90 {
        didSet { chain.requestStrength(strength) }
    }

    public var bypass: Bool = false {
        didSet { chain.setBypass(bypass) }
    }

    public init() throws {
        guard let d = DFNDenoiser() else {
            throw EngineError.denoiserUnavailable
        }
        denoiser = d
        chain = DspChain(denoiser: d)
        chain.requestStrength(strength)
    }

    deinit {
        stop()
    }

    public func start(micUID: String) throws {
        stop()
        guard denoiser.hopSize == hop else {
            throw EngineError.hopMismatch(denoiser.hopSize)
        }
        guard let mic = Self.deviceID(uid: micUID) else {
            throw EngineError.deviceNotFound(micUID)
        }
        guard let bridge = Self.deviceID(uid: Self.bridgeUID) else {
            throw EngineError.deviceNotFound(Self.bridgeUID)
        }

        micID = mic
        bridgeID = bridge
        (micRate, micChannels) = Self.inputFormat(mic)

        guard let rIn = spsc_create(UInt32(hop * 16)),
              let rOut = spsc_create(UInt32(hop * 16)) else {
            throw EngineError.ioProcFailed(-1)
        }
        ringIn = rIn
        ringOut = rOut

        if micRate != sr {
            resampler = rs_create(micRate, sr)
        }

        let maxCapture = 8192
        let rsCap = Int((Double(maxCapture) * sr / micRate).rounded(.up)) + 64
        let mono = UnsafeMutableBufferPointer<Float>.allocate(capacity: maxCapture)
        mono.initialize(repeating: 0)
        monoScratch = mono

        let rsBuf = UnsafeMutableBufferPointer<Float>.allocate(capacity: rsCap)
        rsBuf.initialize(repeating: 0)
        rsScratch = rsBuf

        let dspBuf = UnsafeMutableBufferPointer<Float>.allocate(capacity: hop)
        dspBuf.initialize(repeating: 0)
        dspScratch = dspBuf

        runningFlag.withLock { $0 = true }
        let thread = Thread { [unowned self] in
            self.dspLoop()
        }
        thread.name = "com.suhas.RaycastLike.sotto.dsp"
        thread.qualityOfService = .userInteractive
        thread.start()
        dspThread = thread

        do {
            try installMicProc()
            try installBridgeProc()
        } catch {
            stop()
            throw error
        }

        AudioDeviceStart(bridgeID, bridgeProc)
        AudioDeviceStart(micID, micProc)
    }

    public func stop() {
        let wasRunning = runningFlag.withLock { running -> Bool in
            defer { running = false }
            return running
        }
        guard wasRunning else {
            releaseResources()
            return
        }

        if let p = micProc {
            AudioDeviceStop(micID, p)
            AudioDeviceDestroyIOProcID(micID, p)
            micProc = nil
        }
        if let p = bridgeProc {
            AudioDeviceStop(bridgeID, p)
            AudioDeviceDestroyIOProcID(bridgeID, p)
            bridgeProc = nil
        }

        wake.signal()
        if dspThread != nil {
            dspExited.wait()
            dspThread = nil
        }

        releaseResources()
    }

    public func currentWatchdogState(now: TimeInterval) -> SottoWatchdogState {
        watchdogLock.withLock {
            watchdog.tick(now: now)
            if watchdog.shouldBypass && !bypass {
                chain.setBypass(true)
            }
            return watchdog.state
        }
    }

    private func releaseResources() {
        if let r = ringIn { spsc_destroy(r); ringIn = nil }
        if let r = ringOut { spsc_destroy(r); ringOut = nil }
        if let r = resampler { rs_destroy(r); resampler = nil }
        monoScratch?.deallocate(); monoScratch = nil
        rsScratch?.deallocate(); rsScratch = nil
        dspScratch?.deallocate(); dspScratch = nil
    }

    // MARK: - Real-time Audio Callbacks

    private func installMicProc() throws {
        guard let ringIn, let monoScratch, let rsScratch else {
            throw EngineError.ioProcFailed(-1)
        }
        let ring = SendablePointer(value: ringIn)
        let rs = resampler.map(SendablePointer.init(value:))
        let mono = SendableFloatBuffer(buffer: monoScratch)
        let rsOut = SendableFloatBuffer(buffer: rsScratch)
        let ch = micChannels
        let wakeSem = self.wake

        let rc = AudioDeviceCreateIOProcIDWithBlock(&micProc, micID, nil) { _, inData, _, _, _ in
            guard let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData)).first,
                  let data = abl.mData else {
                return
            }
            let totalSamples = Int(abl.mDataByteSize) / MemoryLayout<Float>.size
            let frames = ch > 0 ? totalSamples / ch : totalSamples
            guard frames > 0, frames <= mono.buffer.count else { return }

            let ptr = data.assumingMemoryBound(to: Float.self)
            let monoPtr = mono.buffer.baseAddress!
            if ch == 1 {
                monoPtr.update(from: ptr, count: frames)
            } else {
                for i in 0..<frames {
                    var acc: Float = 0
                    for c in 0..<ch {
                        acc += ptr[i * ch + c]
                    }
                    monoPtr[i] = acc / Float(ch)
                }
            }

            if let rs {
                let n = rs_process(
                    rs.value,
                    monoPtr,
                    UInt32(frames),
                    rsOut.buffer.baseAddress,
                    UInt32(rsOut.buffer.count)
                )
                _ = spsc_write(ring.value, rsOut.buffer.baseAddress, n)
            } else {
                _ = spsc_write(ring.value, monoPtr, UInt32(frames))
            }
            wakeSem.signal()
        }
        if rc != noErr {
            throw EngineError.ioProcFailed(rc)
        }
    }

    private func installBridgeProc() throws {
        guard let ringOut else { throw EngineError.ioProcFailed(-1) }
        let ring = SendablePointer(value: ringOut)

        let rc = AudioDeviceCreateIOProcIDWithBlock(&bridgeProc, bridgeID, nil) { _, _, _, outData, _ in
            guard let abl = UnsafeMutableAudioBufferListPointer(outData).first,
                  let data = abl.mData else {
                return
            }
            let frames = Int(abl.mDataByteSize) / MemoryLayout<Float>.size
            let ptr = data.assumingMemoryBound(to: Float.self)
            let got = spsc_read(ring.value, ptr, UInt32(frames))
            if Int(got) < frames {
                for i in Int(got)..<frames {
                    ptr[i] = 0
                }
            }
        }
        if rc != noErr {
            throw EngineError.ioProcFailed(rc)
        }
    }

    private func dspLoop() {
        guard let ringIn, let ringOut, let dspScratch else {
            dspExited.signal()
            return
        }

        while runningFlag.withLock({ $0 }) {
            wake.wait()
            while runningFlag.withLock({ $0 }), spsc_fill(ringIn) >= UInt32(hop) {
                let n = spsc_read(ringIn, dspScratch.baseAddress, UInt32(hop))
                if n < UInt32(hop) { break }

                let input = Array(UnsafeBufferPointer(start: dspScratch.baseAddress, count: hop))
                var energy: Float = 0
                for sample in input {
                    energy += sample * sample
                }

                let t0 = CFAbsoluteTimeGetCurrent()
                let out = chain.processHop(input)
                let elapsed = CFAbsoluteTimeGetCurrent() - t0

                watchdogLock.withLock {
                    watchdog.recordCapture(energy: energy)
                    watchdog.recordHopTime(elapsed)
                }

                _ = out.withUnsafeBufferPointer {
                    spsc_write(ringOut, $0.baseAddress, UInt32(hop))
                }
            }
        }

        dspExited.signal()
    }

    // MARK: - Core Audio Helpers

    public static func deviceID(uid: String) -> AudioDeviceID? {
        var cf = uid as CFString
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let st = withUnsafeMutablePointer(to: &cf) { ptr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                UInt32(MemoryLayout<CFString>.size),
                ptr,
                &size,
                &dev
            )
        }
        return (st == noErr && dev != 0) ? dev : nil
    }

    public static func inputFormat(_ dev: AudioDeviceID) -> (Double, Int) {
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &asbd) == noErr {
            return (asbd.mSampleRate, max(1, Int(asbd.mChannelsPerFrame)))
        }
        return (48000.0, 1)
    }
}
