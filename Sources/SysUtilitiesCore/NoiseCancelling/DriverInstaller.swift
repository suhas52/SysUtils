import AppKit
import Foundation

/// Checks installation status and installs `SysUtilitiesAudio.driver` into
/// `/Library/Audio/Plug-Ins/HAL/` via macOS administrator prompt.
@MainActor
public enum VirtualMicDriverInstaller {
    public static let installedDriverPath = "/Library/Audio/Plug-Ins/HAL/SysUtilitiesAudio.driver"
    private static let legacySottoDriverPath = "/Library/Audio/Plug-Ins/HAL/SottoAudio.driver"

    public enum InstallError: Error, LocalizedError {
        case bundledDriverMissing
        case executionFailed(String)

        public var errorDescription: String? {
            switch self {
            case .bundledDriverMissing:
                return "SysUtilitiesAudio.driver was not found in app Resources or Vendor/VirtualAudioDriver/build."
            case .executionFailed(let message):
                return message
            }
        }
    }

    public static var isDriverBundlePresent: Bool {
        FileManager.default.fileExists(atPath: installedDriverPath)
    }

    public static var isVirtualMicReady: Bool {
        AudioEngine.deviceID(uid: AudioEngine.bridgeUID) != nil
    }

    public static func bundledDriverURL() -> URL? {
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("SysUtilitiesAudio.driver"),
           FileManager.default.fileExists(atPath: resURL.path) {
            return resURL
        }
        let devURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Vendor/VirtualAudioDriver/build/SysUtilitiesAudio.driver")
        if FileManager.default.fileExists(atPath: devURL.path) {
            return devURL
        }
        return nil
    }

    /// Copies `SysUtilitiesAudio.driver` to `/Library/Audio/Plug-Ins/HAL/` (removing any legacy
    /// `SottoAudio.driver` bundle) and restarts `coreaudiod`.
    public static func installBundledDriver() throws {
        guard let sourceURL = bundledDriverURL() else {
            throw InstallError.bundledDriverMissing
        }

        let escapedSource = sourceURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let escapedDest = installedDriverPath.replacingOccurrences(of: "'", with: "'\\''")
        let escapedLegacy = legacySottoDriverPath.replacingOccurrences(of: "'", with: "'\\''")
        let shellCommand = "mkdir -p '/Library/Audio/Plug-Ins/HAL' && rm -rf '\(escapedLegacy)' '\(escapedDest)' && cp -R '\(escapedSource)' '\(escapedDest)' && chown -R root:wheel '\(escapedDest)' && killall coreaudiod || true"
        let appleScriptSource = "do shell script \"\(shellCommand.replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"

        guard let script = NSAppleScript(source: appleScriptSource) else {
            throw InstallError.executionFailed("Could not initialize AppleScript installer.")
        }
        var errorDict: NSDictionary?
        _ = script.executeAndReturnError(&errorDict)
        if let errorDict {
            let msg = (errorDict[NSAppleScript.errorMessage] as? String) ?? "Installation cancelled or failed."
            throw InstallError.executionFailed(msg)
        }
    }
}
