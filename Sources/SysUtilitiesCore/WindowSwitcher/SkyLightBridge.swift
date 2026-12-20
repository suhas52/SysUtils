import AppKit
import CoreGraphics
import Foundation

/// Dynamic `dlopen`/`dlsym` bridge to macOS's private `SkyLight` Space APIs.
///
/// Used to identify the active Space ID on the current display and verify which Space(s)
/// a `CGWindowID` belongs to so windows from other Spaces (including minimized ones) are
/// strictly excluded. Gracefully returns `nil` if Apple changes private symbols in a future OS,
/// allowing callers to fall back to public `.optionOnScreenOnly` CoreGraphics queries.
final class SkyLightBridge: @unchecked Sendable {
    struct SpaceDisplayInfo: Sendable, Equatable {
        let displayID: String
        let currentIndex: Int
        let spaceCount: Int
    }

    static let shared = SkyLightBridge()

    private typealias MainConnectionIDFn = @convention(c) () -> UInt32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn = @convention(c) (UInt32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias GetActiveSpaceFn = @convention(c) (UInt32) -> UInt64

    private let mainConnectionID: MainConnectionIDFn?
    private let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn?
    private let copySpacesForWindows: CopySpacesForWindowsFn?
    private let getActiveSpace: GetActiveSpaceFn?

    var isAvailable: Bool {
        mainConnectionID != nil && copySpacesForWindows != nil && (copyManagedDisplaySpaces != nil || getActiveSpace != nil)
    }

    private init() {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let handle = dlopen(path, RTLD_LAZY) else {
            mainConnectionID = nil
            copyManagedDisplaySpaces = nil
            copySpacesForWindows = nil
            getActiveSpace = nil
            return
        }

        mainConnectionID = dlsym(handle, "CGSMainConnectionID").map {
            unsafeBitCast($0, to: MainConnectionIDFn.self)
        }
        copyManagedDisplaySpaces = dlsym(handle, "CGSCopyManagedDisplaySpaces").map {
            unsafeBitCast($0, to: CopyManagedDisplaySpacesFn.self)
        }
        copySpacesForWindows = dlsym(handle, "CGSCopySpacesForWindows").map {
            unsafeBitCast($0, to: CopySpacesForWindowsFn.self)
        }
        getActiveSpace = dlsym(handle, "CGSGetActiveSpace").map {
            unsafeBitCast($0, to: GetActiveSpaceFn.self)
        }
    }

    /// Returns the active Space ID for `screen` (or the global active Space ID if display lookup fails).
    @MainActor
    func activeSpaceID(for screen: NSScreen?) -> UInt64? {
        guard let cid = mainConnectionID?() else { return nil }

        if let screen,
           let displayUUID = Self.displayUUIDString(for: screen),
           let displaySpaces = copyManagedDisplaySpaces?(cid)?.takeRetainedValue() as? [[String: Any]] {
            for entry in displaySpaces {
                if let id = entry["Display Identifier"] as? String,
                   id.caseInsensitiveCompare(displayUUID) == .orderedSame,
                   let current = entry["Current Space"] as? [String: Any],
                   let spaceID = (current["ManagedSpaceID"] as? NSNumber)?.uint64Value {
                    return spaceID
                }
            }
        }

        if let spaceID = getActiveSpace?(cid), spaceID != 0 {
            return spaceID
        }
        return nil
    }

    /// Returns the set of Space IDs containing `windowID`, or `nil` if SkyLight is unavailable.
    func spaceIDs(for windowID: CGWindowID) -> Set<UInt64>? {
        guard let cid = mainConnectionID?(),
              let copySpaces = copySpacesForWindows else {
            return nil
        }
        let ids: [NSNumber] = [NSNumber(value: windowID)]
        // Mask 0x7 (kCGSAllSpacesMask) queries user + fullscreen + system spaces for the window.
        guard let cfSpaces = copySpaces(cid, 0x7, ids as CFArray)?.takeRetainedValue() as? [NSNumber] else {
            return []
        }
        return Set(cfSpaces.map(\.uint64Value))
    }

    /// Returns zero-based current space index and total space count for the display under the cursor.
    @MainActor
    func currentSpaceInfoForCursorDisplay() -> SpaceDisplayInfo? {
        guard let cid = mainConnectionID?(),
              let displaySpaces = copyManagedDisplaySpaces?(cid)?.takeRetainedValue() as? [[String: Any]],
              !displaySpaces.isEmpty else {
            return nil
        }

        let mouse = NSEvent.mouseLocation
        let cursorScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let targetUUID = cursorScreen.flatMap { Self.displayUUIDString(for: $0) }

        let targetDict: [String: Any] = {
            if let targetUUID,
               let matched = displaySpaces.first(where: {
                   ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(targetUUID) == .orderedSame
               }) {
                return matched
            }
            return displaySpaces[0]
        }()

        let displayID = (targetDict["Display Identifier"] as? String) ?? ""
        guard let spaces = targetDict["Spaces"] as? [[String: Any]], !spaces.isEmpty else {
            return nil
        }

        let currentDict = targetDict["Current Space"] as? [String: Any]
        let displayActiveID = (currentDict?["id64"] as? NSNumber)?.uint64Value
            ?? (currentDict?["ManagedSpaceID"] as? NSNumber)?.uint64Value
            ?? getActiveSpace?(cid)

        var currentIndex = 0
        var total = 0
        var found = false

        for space in spaces {
            guard let id64 = (space["id64"] as? NSNumber)?.uint64Value
                ?? (space["ManagedSpaceID"] as? NSNumber)?.uint64Value else {
                continue
            }
            if !found, let displayActiveID, id64 == displayActiveID {
                currentIndex = total
                found = true
            }
            total += 1
        }

        guard total > 0 else { return nil }
        return SpaceDisplayInfo(displayID: displayID, currentIndex: currentIndex, spaceCount: total)
    }

    @MainActor
    private static func displayUUIDString(for screen: NSScreen) -> String? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let displayID = CGDirectDisplayID(num.uint32Value)
        guard let uuidRef = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(kCFAllocatorDefault, uuidRef) as String?
    }
}
