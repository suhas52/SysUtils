import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os
import SysUtilitiesAudioRT

/// Captures the chosen physical microphone through `AVAudioEngine` (so macOS attaches
/// Control Center's Mic Mode — including Apple **Voice Isolation**) via a lock-free
/// `AVAudioSinkNode` and writes the mono 48 kHz stream into `"SysUtilities Bridge"` so
/// `SysUtilitiesAudio.driver` presents `"SysUtilities Microphone"`.
///
/// Designed to run **strictly on-demand**: while no external application is actively
/// reading `"SysUtilities Microphone"`, `AudioEngine` remains stopped so macOS shows no
/// orange microphone indicator in the menu bar.
public final class AudioEngine: @unchecked Sendable {
    public enum EngineError: Error, LocalizedError, Sendable {
        case deviceNotFound(String)
        case audioUnitUnavailable
        case ioProcFailed(OSStatus)
        case avEngineStartFailed(String)

        public var errorDescription: String? {
            switch self {
            case .deviceNotFound(let uid):
                return "Audio device not found (\(uid))"
            case .audioUnitUnavailable:
                return "AVAudioEngine input AudioUnit unavailable"
            case .ioProcFailed(let status):
                return "Core Audio IOProc failed (status \(status))"
            case .avEngineStartFailed(let reason):
                return "Audio capture failed to start (\(reason))"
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
    private let targetSampleRate = 48000.0
    public static let bridgeUID = "SysUtilitiesBridge"
    public static let virtualMicUID = "SysUtilitiesMicrophone"

    private var ringOut: OpaquePointer?
    private var resampler: OpaquePointer?
    private var resamplerRate: Double = 48000.0
    private var monoScratch: UnsafeMutableBufferPointer<Float>?
    private var rsScratch: UnsafeMutableBufferPointer<Float>?

    private var avEngine: AVAudioEngine?
    private var sinkNode: AVAudioSinkNode?
    private var bridgeID = AudioDeviceID(0)
    private var bridgeProc: AudioDeviceIOProcID?
    private let stateLock = NSLock()
    private let runningFlag = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    deinit {
        stop()
    }

    /// Starts forwarding from `micUID` through macOS's `AVAudioEngine` input pipeline
    /// (enabling Control Center Mic Mode / Voice Isolation) into `SysUtilitiesBridge`.
    public func start(micUID: String) throws {
        stop()

        guard let micID = Self.deviceID(uid: micUID) else {
            throw EngineError.deviceNotFound(micUID)
        }
        guard let bridge = Self.deviceID(uid: Self.bridgeUID) else {
            throw EngineError.deviceNotFound(Self.bridgeUID)
        }

        bridgeID = bridge

        guard let rOut = spsc_create(UInt32(hop * 16)) else {
            throw EngineError.ioProcFailed(-1)
        }
        ringOut = rOut

        let maxCapture = 16384
        let mono = UnsafeMutableBufferPointer<Float>.allocate(capacity: maxCapture)
        mono.initialize(repeating: 0)
        monoScratch = mono

        let rsBuf = UnsafeMutableBufferPointer<Float>.allocate(capacity: maxCapture * 4)
        rsBuf.initialize(repeating: 0)
        rsScratch = rsBuf

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        guard let audioUnit = inputNode.audioUnit else {
            releaseResources()
            throw EngineError.audioUnitUnavailable
        }

        var selectedID = micID
        let setDevStatus = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &selectedID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard setDevStatus == noErr else {
            releaseResources()
            throw EngineError.ioProcFailed(setDevStatus)
        }

        // Must read `inputFormat(forBus: 0)` AFTER updating `CurrentDevice`; `outputFormat(forBus: 0)`
        // can still carry the system default aggregate rate and trigger -10868 (`kAudioUnitErr_FormatNotSupported`).
        let hwFormat = inputNode.inputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            releaseResources()
            throw EngineError.avEngineStartFailed("Invalid hardware format for device \(micUID)")
        }

        if hwFormat.sampleRate != targetSampleRate {
            resampler = rs_create(hwFormat.sampleRate, targetSampleRate)
            resamplerRate = hwFormat.sampleRate
        } else {
            resampler = nil
            resamplerRate = targetSampleRate
        }

        let ringBox = SendablePointer(value: rOut)
        let rsBox = resampler.map(SendablePointer.init(value:))
        let monoBox = SendableFloatBuffer(buffer: mono)
        let rsOutBox = SendableFloatBuffer(buffer: rsBuf)
        let channels = Int(hwFormat.channelCount)

        let sink = AVAudioSinkNode { _, frameCount, inputData -> OSStatus in
            let frames = min(Int(frameCount), monoBox.buffer.count)
            guard frames > 0, channels > 0 else { return noErr }

            let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
            guard !abl.isEmpty else { return noErr }

            let monoPtr = monoBox.buffer.baseAddress!
            if channels == 1 {
                if let src = abl[0].mData?.assumingMemoryBound(to: Float.self) {
                    monoPtr.update(from: src, count: frames)
                }
            } else if abl.count == 1 {
                if let src = abl[0].mData?.assumingMemoryBound(to: Float.self) {
                    for i in 0..<frames {
                        var acc: Float = 0
                        for c in 0..<channels {
                            acc += src[i * channels + c]
                        }
                        monoPtr[i] = acc / Float(channels)
                    }
                }
            } else {
                let activeChannels = min(channels, abl.count)
                for i in 0..<frames {
                    var acc: Float = 0
                    for c in 0..<activeChannels {
                        if let ptr = abl[c].mData?.assumingMemoryBound(to: Float.self) {
                            acc += ptr[i]
                        }
                    }
                    monoPtr[i] = acc / Float(activeChannels)
                }
            }

            if let rsBox {
                let produced = rs_process(
                    rsBox.value,
                    monoPtr,
                    UInt32(frames),
                    rsOutBox.buffer.baseAddress,
                    UInt32(rsOutBox.buffer.count)
                )
                _ = spsc_write(ringBox.value, rsOutBox.buffer.baseAddress, produced)
            } else {
                _ = spsc_write(ringBox.value, monoPtr, UInt32(frames))
            }
            return noErr
        }

        engine.attach(sink)
        engine.connect(inputNode, to: sink, format: hwFormat)

        avEngine = engine
        sinkNode = sink

        do {
            try installBridgeProc()
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            if let engineError = error as? EngineError {
                throw engineError
            }
            throw EngineError.avEngineStartFailed(error.localizedDescription)
        }

        let startRC = AudioDeviceStart(bridgeID, bridgeProc)
        if startRC != noErr {
            stop()
            throw EngineError.ioProcFailed(startRC)
        }
        runningFlag.withLock { $0 = true }
    }

    /// Stops capture and tears down `AVAudioEngine` + `SysUtilitiesBridge` output so no
    /// microphone indicator remains active.
    public func stop() {
        runningFlag.withLock { $0 = false }

        if let engine = avEngine {
            engine.stop()
            if let sink = sinkNode {
                engine.detach(sink)
            }
            avEngine = nil
            sinkNode = nil
        }

        if let proc = bridgeProc {
            AudioDeviceStop(bridgeID, proc)
            AudioDeviceDestroyIOProcID(bridgeID, proc)
            bridgeProc = nil
        }

        releaseResources()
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

    private func releaseResources() {
        stateLock.withLock {
            if let r = resampler {
                rs_destroy(r)
                resampler = nil
            }
            resamplerRate = targetSampleRate
        }
        if let r = ringOut {
            spsc_destroy(r)
            ringOut = nil
        }
        monoScratch?.deallocate()
        monoScratch = nil
        rsScratch?.deallocate()
        rsScratch = nil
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

    /// Returns `true` when any application is actively running audio I/O on `"SysUtilities Microphone"`.
    public static func isVirtualMicRunning() -> Bool {
        guard let dev = deviceID(uid: virtualMicUID) else { return false }
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let st = AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &running)
        return st == noErr && running != 0
    }
}
