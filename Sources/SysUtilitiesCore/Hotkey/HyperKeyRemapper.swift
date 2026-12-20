import AppKit
import Foundation
import IOKit.hid

/// Manages the system-wide HID `UserKeyMapping` that disables Caps Lock and remaps it to `F18`,
/// allowing `GlobalHotkeyMonitor` to turn it into a zero-delay Hyper key (`⌃⌥⌘`) without
/// triggering macOS's Caps Lock LED or uppercase state.
///
/// Automatically re-applies the mapping when new keyboards connect or the Mac wakes from sleep,
/// and restores normal Caps Lock behavior when disabled or when the app exits.
@MainActor
public final class HyperKeyRemapper {
    /// HID usage page + usage ID for Keyboard Caps Lock (`0x700000039`).
    private static let capsLockUsage: UInt64 = 0x7_0000_0039
    /// HID usage page + usage ID for F18 (`0x70000006D`), matching `kVK_F18`.
    private static let f18Usage: UInt64 = 0x7_0000_006D

    private let workQueue = DispatchQueue(label: "com.suhas.SysUtilities.hyperRemapper", qos: .utility)
    private var isActive = false
    private var hidManager: IOHIDManager?
    private var wakeObserver: NSObjectProtocol?

    public init() {}

    /// Enables the HID Caps Lock -> F18 remap and watches for newly attached keyboards / wake events.
    public func enable() {
        let alreadyActive = isActive
        isActive = true

        applyMappingAsync(enabled: true)
        if !alreadyActive {
            startMonitoringDevices()
        }
    }

    /// Disables the HID Caps Lock -> F18 remap and stops watching for device changes.
    public func disable(synchronous: Bool = false) {
        isActive = false
        stopMonitoringDevices()

        if synchronous {
            _ = Self.runHidutil(userKeyMapping: [])
        } else {
            applyMappingAsync(enabled: false)
        }
    }

    // MARK: - HID Mapping

    private func applyMappingAsync(enabled: Bool) {
        let mappings: [[String: UInt64]] = enabled
            ? [["HIDKeyboardModifierMappingSrc": Self.capsLockUsage, "HIDKeyboardModifierMappingDst": Self.f18Usage]]
            : []

        workQueue.async {
            _ = Self.runHidutil(userKeyMapping: mappings)
        }
    }

    @discardableResult
    private nonisolated static func runHidutil(userKeyMapping: [[String: UInt64]]) -> Bool {
        let payload: [String: Any] = ["UserKeyMapping": userKeyMapping]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonString = String(data: data, encoding: .utf8) else {
            return false
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = ["property", "--set", jsonString]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    // MARK: - Device & Wake Monitoring

    private func startMonitoringDevices() {
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isActive else { return }
                    self.applyMappingAsync(enabled: true)
                }
            }
        }

        guard hidManager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [[String: Int]] = [
            [
                kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard
            ],
            [
                kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey: kHIDUsage_GD_Keypad
            ]
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, _ in
            guard let context else { return }
            let remapper = Unmanaged<HyperKeyRemapper>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                guard remapper.isActive else { return }
                remapper.applyMappingAsync(enabled: true)
            }
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.hidManager = manager
    }

    private func stopMonitoringDevices() {
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }

        if let manager = hidManager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            hidManager = nil
        }
    }
}
