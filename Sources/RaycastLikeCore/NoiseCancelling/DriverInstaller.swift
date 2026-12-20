import AppKit
import Foundation

/// Checks installation status and installs `SottoAudio.driver` into
/// `/Library/Audio/Plug-Ins/HAL/` via macOS administrator prompt.
@MainActor
public enum SottoDriverInstaller {
    public static let installedDriverPath = "/Library/Audio/Plug-Ins/HAL/SottoAudio.driver"

    public enum InstallError: Error, LocalizedError {
        case bundledDriverMissing
        case executionFailed(String)

        public var errorDescription: String? {
            switch self {
            case .bundledDriverMissing:
                return "SottoAudio.driver was not found in app Resources or Vendor/SottoDriver/build."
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
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("SottoAudio.driver"),
           FileManager.default.fileExists(atPath: resURL.path) {
            return resURL
        }
        let devURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Vendor/SottoDriver/build/SottoAudio.driver")
        if FileManager.default.fileExists(atPath: devURL.path) {
            return devURL
        }
        return nil
    }

    /// Copies `SottoAudio.driver` to `/Library/Audio/Plug-Ins/HAL/` and restarts `coreaudiod`.
    public static func installBundledDriver() throws {
        guard let sourceURL = bundledDriverURL() else {
            throw InstallError.bundledDriverMissing
        }

        let escapedSource = sourceURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let escapedDest = installedDriverPath.replacingOccurrences(of: "'", with: "'\\''")
        let shellCommand = "mkdir -p '/Library/Audio/Plug-Ins/HAL' && rm -rf '\(escapedDest)' && cp -R '\(escapedSource)' '\(escapedDest)' && chown -R root:wheel '\(escapedDest)' && killall coreaudiod || true"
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
