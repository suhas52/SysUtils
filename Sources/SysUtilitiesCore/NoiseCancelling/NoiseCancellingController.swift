import AVFoundation
import CoreAudio
import Foundation

/// High-level `@MainActor` controller managing on-demand Apple Voice Isolation passthrough:
/// stays completely idle (no hardware mic capture, no menu-bar mic indicator) until an
/// external application actively opens/reads the virtual `"SysUtilities Microphone"` device.
@MainActor
public final class NoiseCancellingController {
    public struct StatusSnapshot: Sendable {
        public let isEnabled: Bool
        public let isRunning: Bool
        public let selectedMicUID: String
        public let availableMics: [MicDevice]
        public let driverInstalled: Bool
        public let bridgeReady: Bool
        public let statusMessage: String

        public init(
            isEnabled: Bool,
            isRunning: Bool,
            selectedMicUID: String,
            availableMics: [MicDevice],
            driverInstalled: Bool,
            bridgeReady: Bool,
            statusMessage: String
        ) {
            self.isEnabled = isEnabled
            self.isRunning = isRunning
            self.selectedMicUID = selectedMicUID
            self.availableMics = availableMics
            self.driverInstalled = driverInstalled
            self.bridgeReady = bridgeReady
            self.statusMessage = statusMessage
        }
    }

    private static let enabledPrefKey = "voiceIsolationMicEnabled"
    private static let micUIDPrefKey = "voiceIsolationMicUID"
    private static let legacyEnabledPrefKey = "sottoEnabled"
    private static let legacyMicUIDPrefKey = "sottoMicUID"

    private let audioSystem = CoreAudioSystem()
    private let deviceMonitor: DeviceMonitor
    private var engine: AudioEngine?
    private var isEngineRunning = false
    private var isVirtualMicInUse = false
    private var watchedVirtualMicID: AudioDeviceID?
    private var virtualMicListenerBlock: AudioObjectPropertyListenerBlock?
    private var lastErrorMessage: String?

    public var onStatusChanged: (() -> Void)?

    public var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: Self.enabledPrefKey) != nil {
                return UserDefaults.standard.bool(forKey: Self.enabledPrefKey)
            }
            return UserDefaults.standard.bool(forKey: Self.legacyEnabledPrefKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledPrefKey)
        }
    }

    public var savedMicUID: String? {
        get {
            UserDefaults.standard.string(forKey: Self.micUIDPrefKey)
                ?? UserDefaults.standard.string(forKey: Self.legacyMicUIDPrefKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.micUIDPrefKey)
        }
    }

    public init() {
        deviceMonitor = DeviceMonitor(system: audioSystem)
        deviceMonitor.onNeedRebuild = { [weak self] fallback in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                self.savedMicUID = fallback.uid
                if self.isEngineRunning {
                    self.stopPipeline()
                    self.syncPipelineWithVirtualMicDemand()
                } else {
                    self.onStatusChanged?()
                }
            }
        }
        deviceMonitor.onDevicesRefreshed = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isEnabled {
                    self.installVirtualMicListenerIfNeeded()
                    self.syncPipelineWithVirtualMicDemand()
                } else {
                    self.onStatusChanged?()
                }
            }
        }
    }

    /// Pure state transition helper used by both runtime coordination and unit tests.
    public static func shouldRunPassthrough(
        enabled: Bool,
        virtualMicInUse: Bool,
        bridgeReady: Bool,
        hasPhysicalMic: Bool
    ) -> Bool {
        enabled && virtualMicInUse && bridgeReady && hasPhysicalMic
    }

    public func startIfEnabled() {
        guard isEnabled else { return }
        setEnabled(true)
    }

    public func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            stop()
            onStatusChanged?()
            return
        }

        lastErrorMessage = nil
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        switch micStatus {
        case .authorized:
            armOnDemandPassthrough()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if granted {
                        if self.isEnabled {
                            self.armOnDemandPassthrough()
                        }
                    } else {
                        self.isEnabled = false
                        self.lastErrorMessage = "Microphone permission denied in System Settings."
                        self.onStatusChanged?()
                    }
                }
            }
        case .denied, .restricted:
            isEnabled = false
            lastErrorMessage = "Grant Microphone access in System Settings → Privacy & Security."
            onStatusChanged?()
        @unknown default:
            isEnabled = false
            onStatusChanged?()
        }
    }

    public func selectMicrophone(uid: String) {
        savedMicUID = uid
        deviceMonitor.select(uid: uid)
        if isEnabled && isEngineRunning {
            stopPipeline()
            syncPipelineWithVirtualMicDemand()
        } else {
            onStatusChanged?()
        }
    }

    public func installDriverAndRefresh() {
        do {
            try VirtualMicDriverInstaller.installBundledDriver()
            lastErrorMessage = "Driver installed. Wait 1–2s for Core Audio to register SysUtilities Microphone."
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                guard let self else { return }
                if self.isEnabled {
                    self.installVirtualMicListenerIfNeeded()
                    self.syncPipelineWithVirtualMicDemand()
                }
                self.onStatusChanged?()
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        onStatusChanged?()
    }

    public func stop() {
        removeVirtualMicListener()
        isVirtualMicInUse = false
        stopPipeline()
    }

    public func statusSnapshot() -> StatusSnapshot {
        let mics = deviceMonitor.physicalInputs
        let selected = deviceMonitor.selectedUID
            ?? deviceMonitor.preferredInitialDevice(savedUID: savedMicUID)?.uid
            ?? ""
        let driverInstalled = VirtualMicDriverInstaller.isDriverBundlePresent
        let bridgeReady = VirtualMicDriverInstaller.isVirtualMicReady

        let message: String
        if let err = lastErrorMessage {
            message = err
        } else if !driverInstalled {
            message = "Driver not installed"
        } else if !bridgeReady {
            message = "Waiting for Core Audio…"
        } else if isEngineRunning {
            let activeName = mics.first(where: { $0.uid == selected })?.name ?? "Default Mic"
            message = "Active · \(activeName)"
        } else if isEnabled {
            message = "Armed (Idle)"
        } else {
            message = "Off"
        }

        return StatusSnapshot(
            isEnabled: isEnabled,
            isRunning: isEngineRunning,
            selectedMicUID: selected,
            availableMics: mics,
            driverInstalled: driverInstalled,
            bridgeReady: bridgeReady,
            statusMessage: message
        )
    }

    // MARK: - On-Demand Core Audio Activity Tracking

    private func armOnDemandPassthrough() {
        guard VirtualMicDriverInstaller.isVirtualMicReady else {
            isEnabled = false
            lastErrorMessage = VirtualMicDriverInstaller.isDriverBundlePresent
                ? "SysUtilities Bridge device not visible yet; wait a second or restart coreaudiod."
                : "Install SysUtilitiesAudio.driver first using the button below."
            onStatusChanged?()
            return
        }
        guard let mic = deviceMonitor.preferredInitialDevice(savedUID: savedMicUID) else {
            isEnabled = false
            lastErrorMessage = "No physical input microphone detected."
            onStatusChanged?()
            return
        }

        deviceMonitor.select(uid: mic.uid)
        savedMicUID = mic.uid
        installVirtualMicListenerIfNeeded()
        syncPipelineWithVirtualMicDemand()
    }

    private func installVirtualMicListenerIfNeeded() {
        let currentID = AudioEngine.deviceID(uid: AudioEngine.virtualMicUID)
        if currentID == watchedVirtualMicID, virtualMicListenerBlock != nil {
            return
        }
        removeVirtualMicListener()
        guard let micID = currentID else { return }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.syncPipelineWithVirtualMicDemand()
            }
        }
        let st = AudioObjectAddPropertyListenerBlock(micID, &addr, DispatchQueue.main, block)
        if st == noErr {
            watchedVirtualMicID = micID
            virtualMicListenerBlock = block
        }
    }

    private func removeVirtualMicListener() {
        guard let micID = watchedVirtualMicID, let block = virtualMicListenerBlock else {
            watchedVirtualMicID = nil
            virtualMicListenerBlock = nil
            return
        }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(micID, &addr, DispatchQueue.main, block)
        watchedVirtualMicID = nil
        virtualMicListenerBlock = nil
    }

    private func syncPipelineWithVirtualMicDemand() {
        isVirtualMicInUse = AudioEngine.isVirtualMicRunning()
        let bridgeReady = VirtualMicDriverInstaller.isVirtualMicReady
        let physicalMic = deviceMonitor.preferredInitialDevice(savedUID: savedMicUID)

        let wantRunning = Self.shouldRunPassthrough(
            enabled: isEnabled,
            virtualMicInUse: isVirtualMicInUse,
            bridgeReady: bridgeReady,
            hasPhysicalMic: physicalMic != nil
        )

        if wantRunning {
            if !isEngineRunning, let mic = physicalMic {
                startPipeline(mic: mic)
            } else {
                onStatusChanged?()
            }
        } else {
            if isEngineRunning {
                stopPipeline()
            }
            onStatusChanged?()
        }
    }

    private func startPipeline(mic: MicDevice) {
        do {
            if engine == nil {
                engine = AudioEngine()
            }
            deviceMonitor.select(uid: mic.uid)
            savedMicUID = mic.uid
            try engine?.start(micUID: mic.uid)
            isEngineRunning = true
            lastErrorMessage = nil
        } catch {
            isEngineRunning = false
            lastErrorMessage = error.localizedDescription
        }
        onStatusChanged?()
    }

    private func stopPipeline() {
        engine?.stop()
        isEngineRunning = false
    }
}
