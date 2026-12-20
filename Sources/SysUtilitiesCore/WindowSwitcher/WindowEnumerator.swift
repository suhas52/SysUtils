import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(
    _ element: AXUIElement,
    _ windowID: UnsafeMutablePointer<CGWindowID>
) -> AXError

/// Represents a single switchable application window in the current Space/display.
public struct SwitchableWindow: @unchecked Sendable {
    public let windowID: CGWindowID
    public let pid: pid_t
    public let appName: String
    public let windowTitle: String
    public let appIcon: NSImage
    public let isMinimized: Bool
    /// Exact Accessibility element for raising/unminimizing this specific window.
    public let axElement: AXUIElement?

    /// Display label shown above the app icon (prefers window title, falls back to app name).
    public var displayTitle: String {
        let trimmed = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }
}

/// Discovers individual windows on the current Space/display in front-to-back MRU order
/// and raises/focuses the selected window using Accessibility (`AXUIElement`) + `NSRunningApplication`.
@MainActor
public enum WindowEnumerator {
    /// Captures all eligible standard windows on the active Space of the current display,
    /// ordered front-to-back (most-recently-used first).
    ///
    /// - Queries `.optionOnScreenOnly` first so invisible AppKit/Metal backing windows (`onScreen=false`)
    ///   never pollute the top of the MRU list (a known issue with Kitty, Electron, and menu-bar shadows).
    /// - Optionally appends minimized/hidden windows belonging to the active Space when SkyLight is available.
    /// - Ensures the frontmost application's focused window sits at index `0` when present.
    public static func currentSpaceWindows() -> [SwitchableWindow] {
        let currentScreen = activeScreen()
        let activeSpace = SkyLightBridge.shared.activeSpaceID(for: currentScreen)
        let useSkyLight = SkyLightBridge.shared.isAvailable && activeSpace != nil

        let onScreenList = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let allList: [[String: Any]] = useSkyLight
            ? ((CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? [])
            : []

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let activeScreenCGRect = currentScreen.map(cgRect(for:))
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let frontmostPID = frontmostApp?.processIdentifier
        let frontmostFocusedWindowID = frontmostPID.flatMap { focusedWindowID(for: $0) }

        var axWindowsByPID: [pid_t: [CGWindowID: AXWindowMeta]] = [:]
        var runningAppsByPID: [pid_t: NSRunningApplication] = [:]
        var iconCacheByPID: [pid_t: NSImage] = [:]

        var results: [SwitchableWindow] = []
        var seenWindowIDs = Set<CGWindowID>()

        func processWindowInfo(_ info: [String: Any], requireMinimizedOrHidden: Bool) {
            guard let windowNumber = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == 0,
                  pid != ownPID else {
                return
            }

            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                return
            }

            let windowID = CGWindowID(windowNumber)
            guard seenWindowIDs.insert(windowID).inserted else { return }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width >= 50,
                  bounds.height >= 50 else {
                return
            }

            if !useSkyLight, let screenRect = activeScreenCGRect, !bounds.intersects(screenRect) {
                return
            }

            let app: NSRunningApplication
            if let cached = runningAppsByPID[pid] {
                app = cached
            } else if let resolved = NSRunningApplication(processIdentifier: pid) {
                runningAppsByPID[pid] = resolved
                app = resolved
            } else {
                return
            }

            guard app.activationPolicy == .regular else { return }

            if useSkyLight, let activeSpace {
                guard let spaces = SkyLightBridge.shared.spaceIDs(for: windowID),
                      spaces.contains(activeSpace) else {
                    return
                }
            }

            let axMap: [CGWindowID: AXWindowMeta]
            if let cachedMap = axWindowsByPID[pid] {
                axMap = cachedMap
            } else {
                let fetched = fetchAXWindows(for: pid)
                axWindowsByPID[pid] = fetched
                axMap = fetched
            }

            let axMeta = axMap[windowID]
            if !axMap.isEmpty {
                guard let axMeta, axMeta.isSwitchable else { return }
            }

            if requireMinimizedOrHidden {
                let isMinimized = axMeta?.isMinimized ?? false
                guard isMinimized || app.isHidden else { return }
            }

            let cgTitle = (info[kCGWindowName as String] as? String) ?? ""
            let title = (axMeta?.title.isEmpty == false) ? axMeta!.title : cgTitle
            let appName = app.localizedName ?? (info[kCGWindowOwnerName as String] as? String) ?? "App"

            // Skip Finder's desktop surface if AX metadata wasn't available.
            if app.bundleIdentifier == "com.apple.finder" && axMeta == nil && title.isEmpty {
                return
            }

            let icon: NSImage
            if let cachedIcon = iconCacheByPID[pid] {
                icon = cachedIcon
            } else {
                let resolvedIcon = app.icon ?? NSImage()
                iconCacheByPID[pid] = resolvedIcon
                icon = resolvedIcon
            }

            results.append(
                SwitchableWindow(
                    windowID: windowID,
                    pid: pid,
                    appName: appName,
                    windowTitle: title,
                    appIcon: icon,
                    isMinimized: axMeta?.isMinimized ?? false,
                    axElement: axMeta?.element
                )
            )
        }

        // 1. Visible windows on the active Space in guaranteed front-to-back MRU order.
        for info in onScreenList {
            processWindowInfo(info, requireMinimizedOrHidden: false)
        }

        // 2. Append minimized or Cmd+H-hidden windows belonging to this Space.
        for info in allList {
            let onScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            if !onScreen {
                processWindowInfo(info, requireMinimizedOrHidden: true)
            }
        }

        // 3. Ensure the truly focused window of the frontmost app is at index 0.
        if let focusedID = frontmostFocusedWindowID,
           let idx = results.firstIndex(where: { $0.windowID == focusedID }),
           idx != 0 {
            let focused = results.remove(at: idx)
            results.insert(focused, at: 0)
        } else if let frontmostPID,
                  let idx = results.firstIndex(where: { $0.pid == frontmostPID && !$0.isMinimized }),
                  idx != 0,
                  results[0].pid != frontmostPID {
            // If frontmost app has a visible window on this Space that wasn't already at index 0,
            // promote its top window to index 0 so single Cmd+Tab always leaves the current app.
            let frontWin = results.remove(at: idx)
            results.insert(frontWin, at: 0)
        }

        return results
    }

    private static func focusedWindowID(for pid: pid_t) -> CGWindowID? {
        let appElement = AXUIElementCreateApplication(pid)
        for attr in [kAXFocusedWindowAttribute as CFString, kAXMainWindowAttribute as CFString] {
            var raw: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, attr, &raw) == .success,
               let raw,
               CFGetTypeID(raw) == AXUIElementGetTypeID() {
                let winElement = unsafeDowncast(raw, to: AXUIElement.self)
                var winID: CGWindowID = 0
                if _AXUIElementGetWindow(winElement, &winID) == .success, winID != 0 {
                    return winID
                }
            }
        }
        return nil
    }

    /// Focuses and raises `window` (unminimizing it via AX if needed and activating its owning app).
    public static func focus(_ window: SwitchableWindow) {
        if let ax = window.axElement {
            if window.isMinimized {
                AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
        }

        if let app = NSRunningApplication(processIdentifier: window.pid), !app.isTerminated {
            app.activate()
        }
    }

    // MARK: - Accessibility & Screen Helpers

    private struct AXWindowMeta {
        let element: AXUIElement
        let title: String
        let subrole: String
        let isMinimized: Bool

        var isSwitchable: Bool {
            subrole == (kAXStandardWindowSubrole as String)
                || subrole == (kAXDialogSubrole as String)
                || subrole.isEmpty
        }
    }

    private static func fetchAXWindows(for pid: pid_t) -> [CGWindowID: AXWindowMeta] {
        let appElement = AXUIElementCreateApplication(pid)
        var rawWindows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &rawWindows) == .success,
              let axWindows = rawWindows as? [AXUIElement] else {
            return [:]
        }

        var map: [CGWindowID: AXWindowMeta] = [:]
        for win in axWindows {
            var winID: CGWindowID = 0
            guard _AXUIElementGetWindow(win, &winID) == .success, winID != 0 else { continue }

            let title = copyStringAttribute(win, attribute: kAXTitleAttribute as CFString) ?? ""
            let subrole = copyStringAttribute(win, attribute: kAXSubroleAttribute as CFString) ?? ""
            let minimized = copyBoolAttribute(win, attribute: kAXMinimizedAttribute as CFString) ?? false

            map[winID] = AXWindowMeta(
                element: win,
                title: title,
                subrole: subrole,
                isMinimized: minimized
            )
        }
        return map
    }

    private static func copyStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    private static func copyBoolAttribute(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    static func activeScreen() -> NSScreen? {
        // Prefer the screen containing the currently focused window (excluding our own floating panels).
        if let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            for info in rawList {
                guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                      layer == 0,
                      pid != ownPID,
                      let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                      let cgBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                      cgBounds.width >= 50, cgBounds.height >= 50 else {
                    continue
                }
                let center = CGPoint(x: cgBounds.midX, y: primaryHeight - cgBounds.midY)
                if let match = NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) }) {
                    return match
                }
                break
            }
        }

        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private static func cgRect(for screen: NSScreen) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let frame = screen.frame
        return CGRect(
            x: frame.origin.x,
            y: primaryHeight - frame.maxY,
            width: frame.width,
            height: frame.height
        )
    }
}
