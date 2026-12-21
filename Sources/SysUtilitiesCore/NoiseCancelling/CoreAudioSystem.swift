import CoreAudio
import Foundation

public struct MicDevice: Equatable, Sendable {
    public let uid: String
    public let name: String

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

/// Injectable Core Audio device abstraction for hardware-free unit testing.
public protocol AudioSystem: AnyObject {
    func inputDevices() -> [MicDevice]
    func defaultInputDeviceUID() -> String
    func onDevicesChanged(_ cb: @escaping @Sendable () -> Void)
}

/// Core Audio HAL implementation listing physical input devices and observing
/// hardware plug/unplug, default-input changes, and `coreaudiod` restarts.
public final class CoreAudioSystem: AudioSystem, @unchecked Sendable {
    private var callback: (@Sendable () -> Void)?

    public init() {
        installListeners()
    }

    public func inputDevices() -> [MicDevice] {
        allDeviceIDs().compactMap { id in
            guard hasInputStreams(id),
                  let uid = stringProp(id, kAudioDevicePropertyDeviceUID) else {
                return nil
            }
            let name = stringProp(id, kAudioObjectPropertyName) ?? uid
            return MicDevice(uid: uid, name: name)
        }
    }

    public func defaultInputDeviceUID() -> String {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return stringProp(id, kAudioDevicePropertyDeviceUID) ?? ""
    }

    public func onDevicesChanged(_ cb: @escaping @Sendable () -> Void) {
        callback = cb
    }

    private func installListeners() {
        for selector in [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyServiceRestarted
        ] {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                DispatchQueue.main
            ) { [weak self] _, _ in
                self?.callback?()
            }
        }
    }

    private func allDeviceIDs() -> [AudioDeviceID] {
        var size = UInt32(0)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
        return ids
    }

    private func hasInputStreams(_ id: AudioDeviceID) -> Bool {
        var size = UInt32(0)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size)
        return size > 0
    }

    private func stringProp(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let st = withUnsafeMutablePointer(to: &ref) { ptr in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, UnsafeMutableRawPointer(ptr))
        }
        if st == noErr, let cfStr = ref?.takeRetainedValue() {
            return cfStr as String
        }
        return nil
    }
}

/// Tracks physical input devices (excluding SysUtilities' virtual audio devices) and emits
/// fallback rebuild requests when the active mic disappears or system devices change.
public final class DeviceMonitor: @unchecked Sendable {
    private let system: AudioSystem
    private let lock = NSLock()
    private var cachedInputs: [MicDevice] = []
    private var _selectedUID: String?

    public var selectedUID: String? { lock.withLock { _selectedUID } }
    public var onNeedRebuild: (@Sendable (MicDevice) -> Void)?
    public var onDevicesRefreshed: (@Sendable ([MicDevice]) -> Void)?

    public init(system: AudioSystem) {
        self.system = system
        cachedInputs = Self.physicalOnly(system.inputDevices())
        system.onDevicesChanged { [weak self] in
            self?.handleChange()
        }
    }

    public var physicalInputs: [MicDevice] { lock.withLock { cachedInputs } }

    public func select(uid: String) {
        lock.withLock { _selectedUID = uid }
    }

    public func preferredInitialDevice(savedUID: String?) -> MicDevice? {
        let inputs = physicalInputs
        if let savedUID, let matched = inputs.first(where: { $0.uid == savedUID }) {
            return matched
        }
        let defaultUID = system.defaultInputDeviceUID()
        return inputs.first(where: { $0.uid == defaultUID }) ?? inputs.first
    }

    private static func physicalOnly(_ devices: [MicDevice]) -> [MicDevice] {
        devices.filter { !$0.uid.hasPrefix("SysUtilities") && !$0.uid.hasPrefix("Sotto") }
    }

    private func handleChange() {
        let inputs = Self.physicalOnly(system.inputDevices())
        let fallbackToNotify: MicDevice? = lock.withLock {
            cachedInputs = inputs
            guard let sel = _selectedUID,
                  !inputs.contains(where: { $0.uid == sel }) else {
                return nil
            }
            let defaultUID = system.defaultInputDeviceUID()
            let fallback = inputs.first(where: { $0.uid == defaultUID }) ?? inputs.first
            if let fb = fallback {
                _selectedUID = fb.uid
            }
            return fallback
        }
        onDevicesRefreshed?(inputs)
        if let fb = fallbackToNotify {
            onNeedRebuild?(fb)
        }
    }
}
