import AVFoundation
import Foundation

/// High-level `@MainActor` controller managing Sotto noise cancellation lifecycle,
/// mic permission checks, device fallback, preferences, and status reporting for Settings.
@MainActor
public final class NoiseCancellingController {
    public struct StatusSnapshot: Sendable {
        public let isEnabled: Bool
        public let isRunning: Bool
        public let strength: Int
        public let selectedMicUID: String
        public let availableMics: [MicDevice]
        public let driverInstalled: Bool
        public let bridgeReady: Bool
        public let dylibAvailable: Bool
        public let statusMessage: String

        public init(
            isEnabled: Bool,
            isRunning: Bool,
            strength: Int,
            selectedMicUID: String,
            availableMics: [MicDevice],
            driverInstalled: Bool,
            bridgeReady: Bool,
            dylibAvailable: Bool,
            statusMessage: String
        ) {
            self.isEnabled = isEnabled
            self.isRunning = isRunning
            self.strength = strength
            self.selectedMicUID = selectedMicUID
            self.availableMics = availableMics
            self.driverInstalled = driverInstalled
            self.bridgeReady = bridgeReady
            self.dylibAvailable = dylibAvailable
            self.statusMessage = statusMessage
        }
    }

    private static let enabledPrefKey = "sottoEnabled"
    private static let strengthPrefKey = "sottoStrength"
    private static let micUIDPrefKey = "sottoMicUID"

    private let audioSystem = CoreAudioSystem()
    private let deviceMonitor: DeviceMonitor
    private var engine: AudioEngine?
    private var isEngineRunning = false
    private var lastErrorMessage: String?

    public var onStatusChanged: (() -> Void)?

    public var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledPrefKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledPrefKey) }
    }

    public var strength: Int {
        get {
            if UserDefaults.standard.object(forKey: Self.strengthPrefKey) == nil {
                return 90
            }
            return max(0, min(100, UserDefaults.standard.integer(forKey: Self.strengthPrefKey)))
        }
        set {
            let clamped = max(0, min(100, newValue))
            UserDefaults.standard.set(clamped, forKey: Self.strengthPrefKey)
            engine?.strength = clamped
        }
    }

    public var savedMicUID: String? {
        get { UserDefaults.standard.string(forKey: Self.micUIDPrefKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.micUIDPrefKey) }
    }

    public init() {
        deviceMonitor = DeviceMonitor(system: audioSystem)
        deviceMonitor.onNeedRebuild = { [weak self] fallback in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                self.savedMicUID = fallback.uid
                self.restartIfEnabled()
            }
        }
        deviceMonitor.onDevicesRefreshed = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onStatusChanged?()
            }
        }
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
            startPipeline()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if granted {
                        if self.isEnabled {
                            self.startPipeline()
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
        if isEnabled {
            restartIfEnabled()
        } else {
            onStatusChanged?()
        }
    }

    public func installDriverAndRefresh() {
        do {
            try SottoDriverInstaller.installBundledDriver()
            lastErrorMessage = "Driver installed. Wait 1–2s for Core Audio to register Sotto Microphone."
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                guard let self else { return }
                if self.isEnabled && !self.isEngineRunning {
                    self.startPipeline()
                }
                self.onStatusChanged?()
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
        onStatusChanged?()
    }

    public func stop() {
        engine?.stop()
        isEngineRunning = false
    }

    public func statusSnapshot() -> StatusSnapshot {
        let mics = deviceMonitor.physicalInputs
        let selected = deviceMonitor.selectedUID
            ?? deviceMonitor.preferredInitialDevice(savedUID: savedMicUID)?.uid
            ?? ""
        let driverInstalled = SottoDriverInstaller.isDriverBundlePresent
        let bridgeReady = SottoDriverInstaller.isVirtualMicReady
        let dylibAvailable = SottoDenoiserBridge.shared.isAvailable

        let message: String
        if let err = lastErrorMessage {
            message = err
        } else if !dylibAvailable {
            message = "DeepFilterNet3 library not built yet (run scripts/build-sotto.sh)."
        } else if !driverInstalled {
            message = "Install SottoAudio.driver once to create the virtual \"Sotto Microphone\"."
        } else if !bridgeReady {
            message = "Driver installed; waiting for Core Audio (restart Core Audio or wait a moment)."
        } else if isEngineRunning {
            let activeName = mics.first(where: { $0.uid == selected })?.name ?? "Default Mic"
            message = "Active · Cleaning \"\(activeName)\" → Select \"Sotto Microphone\" in call apps."
        } else {
            message = "Ready · Toggle on and select \"Sotto Microphone\" in Zoom/Meet/Discord."
        }

        return StatusSnapshot(
            isEnabled: isEnabled,
            isRunning: isEngineRunning,
            strength: strength,
            selectedMicUID: selected,
            availableMics: mics,
            driverInstalled: driverInstalled,
            bridgeReady: bridgeReady,
            dylibAvailable: dylibAvailable,
            statusMessage: message
        )
    }

    // MARK: - Private

    private func restartIfEnabled() {
        stop()
        if isEnabled {
            startPipeline()
        }
    }

    private func startPipeline() {
        guard SottoDenoiserBridge.shared.isAvailable else {
            isEnabled = false
            lastErrorMessage = "libsotto_denoiser.dylib missing (run scripts/build-sotto.sh)."
            onStatusChanged?()
            return
        }
        guard SottoDriverInstaller.isVirtualMicReady else {
            isEnabled = false
            lastErrorMessage = SottoDriverInstaller.isDriverBundlePresent
                ? "Sotto Bridge device not visible yet; wait a second or restart coreaudiod."
                : "Install SottoAudio.driver first using the button below."
            onStatusChanged?()
            return
        }
        guard let mic = deviceMonitor.preferredInitialDevice(savedUID: savedMicUID) else {
            isEnabled = false
            lastErrorMessage = "No physical input microphone detected."
            onStatusChanged?()
            return
        }

        do {
            if engine == nil {
                engine = try AudioEngine()
            }
            engine?.strength = strength
            engine?.bypass = false
            deviceMonitor.select(uid: mic.uid)
            savedMicUID = mic.uid
            try engine?.start(micUID: mic.uid)
            isEngineRunning = true
            lastErrorMessage = nil
        } catch {
            isEnabled = false
            isEngineRunning = false
            lastErrorMessage = error.localizedDescription
        }
        onStatusChanged?()
    }
}
