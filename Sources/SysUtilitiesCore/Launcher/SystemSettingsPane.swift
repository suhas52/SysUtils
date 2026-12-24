import AppKit
import Foundation
import UniformTypeIdentifiers

/// Built-in registry of macOS System Settings deep links (and SysUtilities' own Settings)
/// searchable directly inside the App Launcher.
public struct SystemSettingsPane: Sendable, Equatable, Hashable {
    public enum IconSource: Sendable, Equatable, Hashable {
        case sysUtilitiesBadge
        case utType(String, fallbackExtensionPath: String? = nil)
        case extensionBundle(String)
        case icnsFile(String, fallbackUTType: String? = nil)
        case sfSymbol
    }

    public let paneKey: String
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let urlString: String
    public let aliases: [String]
    public let iconSource: IconSource

    public var url: URL? { URL(string: urlString) }

    public init(
        paneKey: String,
        title: String,
        subtitle: String = "System Settings",
        symbolName: String,
        urlString: String,
        aliases: [String] = [],
        iconSource: IconSource = .sfSymbol
    ) {
        self.paneKey = paneKey
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.urlString = urlString
        self.aliases = aliases
        self.iconSource = iconSource
    }

    @MainActor
    private static var iconCache: [String: NSImage] = [:]

    @MainActor
    public func iconImage(pointSize: CGFloat = 20) -> NSImage {
        let cacheKey = "\(paneKey)#\(Int(pointSize))"
        if let cached = Self.iconCache[cacheKey] {
            return cached
        }

        let resolved: NSImage
        switch iconSource {
        case .sysUtilitiesBadge:
            resolved = Self.renderBadgeIcon(
                symbolName: symbolName,
                accessibilityDescription: title,
                backgroundColor: .controlAccentColor,
                size: NSSize(width: 28, height: 28)
            )

        case .utType(let identifier, let fallbackPath):
            if let ut = UTType(identifier), ut.isDeclared {
                let img = NSWorkspace.shared.icon(for: ut)
                img.size = NSSize(width: 28, height: 28)
                resolved = img
            } else if let fallbackPath, FileManager.default.fileExists(atPath: fallbackPath) {
                let img = NSWorkspace.shared.icon(forFile: fallbackPath)
                img.size = NSSize(width: 28, height: 28)
                resolved = img
            } else {
                resolved = fallbackSymbolImage(pointSize: pointSize)
            }

        case .extensionBundle(let path):
            if FileManager.default.fileExists(atPath: path) {
                let img = NSWorkspace.shared.icon(forFile: path)
                img.size = NSSize(width: 28, height: 28)
                resolved = img
            } else {
                resolved = fallbackSymbolImage(pointSize: pointSize)
            }

        case .icnsFile(let path, let fallbackUT):
            if FileManager.default.fileExists(atPath: path),
               let img = NSImage(contentsOfFile: path) {
                img.size = NSSize(width: 28, height: 28)
                resolved = img
            } else if let fallbackUT, let ut = UTType(fallbackUT), ut.isDeclared {
                let img = NSWorkspace.shared.icon(for: ut)
                img.size = NSSize(width: 28, height: 28)
                resolved = img
            } else {
                resolved = fallbackSymbolImage(pointSize: pointSize)
            }

        case .sfSymbol:
            resolved = fallbackSymbolImage(pointSize: pointSize)
        }

        Self.iconCache[cacheKey] = resolved
        return resolved
    }

    @MainActor
    private func fallbackSymbolImage(pointSize: CGFloat) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: .secondaryLabelColor))
        return NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(config) ?? NSImage()
    }

    @MainActor
    private static func renderBadgeIcon(
        symbolName: String,
        accessibilityDescription: String,
        backgroundColor: NSColor,
        size: NSSize
    ) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            let inset = rect.insetBy(dx: 2, dy: 2)
            let path = NSBezierPath(roundedRect: inset, xRadius: 6, yRadius: 6)
            backgroundColor.setFill()
            path.fill()

            let symConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            if let sym = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)?
                .withSymbolConfiguration(symConfig) {
                let symSize = sym.size
                let drawRect = NSRect(
                    x: rect.midX - symSize.width / 2.0,
                    y: rect.midY - symSize.height / 2.0,
                    width: symSize.width,
                    height: symSize.height
                )
                sym.draw(in: drawRect)
            }
            return true
        }
    }

    public static let sysUtilitiesSettings = SystemSettingsPane(
        paneKey: "syspref.sysutilities.settings",
        title: "SysUtilities Settings",
        subtitle: "SysUtilities",
        symbolName: "gearshape.fill",
        urlString: "sysutilities://settings",
        aliases: ["settings", "preferences", "permissions", "hyper", "middleclick", "shortcuts"],
        iconSource: .sysUtilitiesBadge
    )

    public static let all: [SystemSettingsPane] = [
        .sysUtilitiesSettings,
        // Connectivity & Power
        SystemSettingsPane(
            paneKey: "syspref.wifi",
            title: "Wi-Fi Settings",
            subtitle: "System Settings · Network",
            symbolName: "wifi",
            urlString: "x-apple.systempreferences:com.apple.wifi-settings-extension",
            aliases: ["wifi", "wi-fi", "wireless", "internet"],
            iconSource: .utType("com.apple.graphic-icon.wifi", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/Wi-Fi.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.bluetooth",
            title: "Bluetooth Settings",
            subtitle: "System Settings · Connectivity",
            symbolName: "antenna.radiowaves.left.and.right",
            urlString: "x-apple.systempreferences:com.apple.BluetoothSettings",
            aliases: ["bluetooth", "bt", "airpods", "headphones"],
            iconSource: .utType("com.apple.graphic-icon.bluetooth", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/Bluetooth.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.network",
            title: "Network Settings",
            subtitle: "System Settings",
            symbolName: "network",
            urlString: "x-apple.systempreferences:com.apple.Network-Settings.extension",
            aliases: ["network", "ethernet", "dns", "proxy", "firewall"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/Network.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.vpn",
            title: "VPN Settings",
            subtitle: "System Settings",
            symbolName: "lock.shield",
            urlString: "x-apple.systempreferences:com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension",
            aliases: ["vpn", "tunnel", "wireguard"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/VPN.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.battery",
            title: "Battery Settings",
            subtitle: "System Settings · Power",
            symbolName: "battery.100percent",
            urlString: "x-apple.systempreferences:com.apple.Battery-Settings.extension",
            aliases: ["battery", "power", "energy", "low power mode", "charging"],
            iconSource: .utType("com.apple.graphic-icon.battery")
        ),

        // Core General & OS
        SystemSettingsPane(
            paneKey: "syspref.general",
            title: "General Settings",
            subtitle: "System Settings",
            symbolName: "gear",
            urlString: "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings",
            aliases: ["general"],
            iconSource: .utType("com.apple.graphic-icon.gear", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/GeneralSettings.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.about",
            title: "About This Mac",
            subtitle: "System Settings · General",
            symbolName: "laptopcomputer",
            urlString: "x-apple.systempreferences:com.apple.SystemProfiler.AboutExtension",
            aliases: ["about", "specs", "serial", "mac", "hardware", "chip", "memory"],
            iconSource: .utType("com.apple.graphic-icon.about-current-device", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/AboutExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.softwareupdate",
            title: "Software Update",
            subtitle: "System Settings · General",
            symbolName: "arrow.triangle.2.circlepath.circle",
            urlString: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension",
            aliases: ["software update", "update", "macos", "upgrade", "beta"],
            iconSource: .utType("com.apple.graphic-icon.software-update", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/SoftwareUpdateSettingsExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.storage",
            title: "Storage Settings",
            subtitle: "System Settings · General",
            symbolName: "internaldrive",
            urlString: "x-apple.systempreferences:com.apple.settings.Storage",
            aliases: ["storage", "disk", "space", "ssd", "cleanup"],
            iconSource: .utType("com.apple.graphic-icon.internal-drive", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/Storage.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.airdrop",
            title: "AirDrop & Handoff Settings",
            subtitle: "System Settings · General",
            symbolName: "airplayaudio",
            urlString: "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension",
            aliases: ["airdrop", "handoff", "universal clipboard", "continuity"],
            iconSource: .utType("com.apple.graphic-icon.airdrop", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/AirDropHandoffExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.loginitems",
            title: "Login Items & Extensions",
            subtitle: "System Settings · General",
            symbolName: "person.badge.key",
            urlString: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            aliases: ["login items", "startup", "background items", "extensions"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/LoginItems.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.datetime",
            title: "Date & Time Settings",
            subtitle: "System Settings · General",
            symbolName: "clock",
            urlString: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension",
            aliases: ["date", "time", "timezone", "clock"],
            iconSource: .utType("com.apple.graphic-icon.date-and-time", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/DateAndTime Extension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.language",
            title: "Language & Region Settings",
            subtitle: "System Settings · General",
            symbolName: "globe",
            urlString: "x-apple.systempreferences:com.apple.Localization-Settings.extension",
            aliases: ["language", "region", "locale", "japanese", "english"],
            iconSource: .utType("com.apple.graphic-icon.language", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/Localization.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.sharing",
            title: "Sharing Settings",
            subtitle: "System Settings · General",
            symbolName: "folder.badge.person.crop",
            urlString: "x-apple.systempreferences:com.apple.Sharing-Settings.extension",
            aliases: ["sharing", "ssh", "remote login", "screen sharing", "airplay"],
            iconSource: .utType("com.apple.graphic-icon.file-sharing", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/Sharing.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.timemachine",
            title: "Time Machine Settings",
            subtitle: "System Settings · General",
            symbolName: "clock.arrow.circlepath",
            urlString: "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension",
            aliases: ["time machine", "backup", "snapshots"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/TimeMachineSettings.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.startupdisk",
            title: "Startup Disk Settings",
            subtitle: "System Settings · General",
            symbolName: "externaldrive.badge.checkmark",
            urlString: "x-apple.systempreferences:com.apple.Startup-Disk-Settings.extension",
            aliases: ["startup disk", "boot"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/StartupDisk.appex")
        ),

        // Display, Audio, Input & Workspace
        SystemSettingsPane(
            paneKey: "syspref.displays",
            title: "Displays Settings",
            subtitle: "System Settings",
            symbolName: "display",
            urlString: "x-apple.systempreferences:com.apple.Displays-Settings.extension",
            aliases: ["displays", "monitor", "resolution", "brightness", "night shift", "refresh rate", "hz"],
            iconSource: .utType("com.apple.graphic-icon.display", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/DisplaysExt.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.sound",
            title: "Sound Settings",
            subtitle: "System Settings",
            symbolName: "speaker.wave.3",
            urlString: "x-apple.systempreferences:com.apple.Sound-Settings.extension",
            aliases: ["sound", "audio", "volume", "output", "input", "speakers", "microphone"],
            iconSource: .utType("com.apple.graphic-icon.sound", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/Sound.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.appearance",
            title: "Appearance Settings",
            subtitle: "System Settings",
            symbolName: "paintbrush",
            urlString: "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
            aliases: ["appearance", "dark mode", "light mode", "theme", "accent color", "scrollbar"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/Appearance.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.wallpaper",
            title: "Wallpaper Settings",
            subtitle: "System Settings",
            symbolName: "photo",
            urlString: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension",
            aliases: ["wallpaper", "background", "screen saver"],
            iconSource: .utType("com.apple.graphic-icon.wallpaper", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/Wallpaper.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.desktop",
            title: "Desktop & Dock Settings",
            subtitle: "System Settings",
            symbolName: "dock.rectangle",
            urlString: "x-apple.systempreferences:com.apple.Desktop-Settings.extension",
            aliases: ["desktop", "dock", "mission control", "hot corners", "stage manager", "spaces", "tiling"],
            iconSource: .utType("com.apple.graphic-icon.desktop", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/DesktopSettings.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.controlcenter",
            title: "Control Center Settings",
            subtitle: "System Settings",
            symbolName: "switch.2",
            urlString: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension",
            aliases: ["control center", "menu bar"],
            iconSource: .utType("com.apple.graphic-icon.control-center", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/ControlCenterSettings.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.keyboard",
            title: "Keyboard Settings",
            subtitle: "System Settings · Input",
            symbolName: "keyboard",
            urlString: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
            aliases: ["keyboard", "input sources", "shortcuts", "modifier keys", "key repeat", "caps lock"],
            iconSource: .utType("com.apple.graphic-icon.keyboard", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/KeyboardSettings.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.trackpad",
            title: "Trackpad Settings",
            subtitle: "System Settings · Input",
            symbolName: "rectangle.and.hand.point.up.left",
            urlString: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension",
            aliases: ["trackpad", "touchpad", "tap to click", "gestures", "scroll"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/TrackpadExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.mouse",
            title: "Mouse Settings",
            subtitle: "System Settings · Input",
            symbolName: "computermouse",
            urlString: "x-apple.systempreferences:com.apple.Mouse-Settings.extension",
            aliases: ["mouse", "pointer", "tracking speed"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/MouseExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.printers",
            title: "Printers & Scanners",
            subtitle: "System Settings",
            symbolName: "printer",
            urlString: "x-apple.systempreferences:com.apple.Print-Scan-Settings.extension",
            aliases: ["printers", "scanners", "print"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/PrinterScannerSettings.appex")
        ),

        // Notifications, Focus, Accounts & Accessibility
        SystemSettingsPane(
            paneKey: "syspref.notifications",
            title: "Notifications Settings",
            subtitle: "System Settings",
            symbolName: "bell.badge",
            urlString: "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            aliases: ["notifications", "alerts", "badges"],
            iconSource: .utType("com.apple.graphic-icon.notifications", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/NotificationsSettings.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.focus",
            title: "Focus Settings",
            subtitle: "System Settings",
            symbolName: "moon.fill",
            urlString: "x-apple.systempreferences:com.apple.Focus-Settings.extension",
            aliases: ["focus", "do not disturb", "dnd"],
            iconSource: .utType("com.apple.graphic-icon.focus", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/FocusSettingsExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.screentime",
            title: "Screen Time Settings",
            subtitle: "System Settings",
            symbolName: "hourglass",
            urlString: "x-apple.systempreferences:com.apple.Screen-Time-Settings.extension",
            aliases: ["screen time", "limits", "downtime"],
            iconSource: .utType("com.apple.graphic-icon.screen-time", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/ScreenTimePreferencesExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.lockscreen",
            title: "Lock Screen Settings",
            subtitle: "System Settings",
            symbolName: "lock.display",
            urlString: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension",
            aliases: ["lock screen", "sleep", "screen saver", "password"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/LockScreen.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.touchid",
            title: "Touch ID & Password",
            subtitle: "System Settings",
            symbolName: "touchid",
            urlString: "x-apple.systempreferences:com.apple.Touch-ID-Settings.extension",
            aliases: ["touch id", "fingerprint", "password"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/Touch ID & Password.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.users",
            title: "Users & Groups",
            subtitle: "System Settings",
            symbolName: "person.2",
            urlString: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension",
            aliases: ["users", "groups", "accounts", "admin"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/UsersGroups.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.spotlight",
            title: "Spotlight Settings",
            subtitle: "System Settings",
            symbolName: "magnifyingglass",
            urlString: "x-apple.systempreferences:com.apple.Spotlight-Settings.extension",
            aliases: ["spotlight", "search", "indexing"],
            iconSource: .icnsFile("/System/Library/ExtensionKit/Extensions/SpotlightPreferenceExtension.appex/Contents/Resources/AppIcon.icns", fallbackUTType: "com.apple.graphic-icon.search")
        ),
        SystemSettingsPane(
            paneKey: "syspref.siri",
            title: "Apple Intelligence & Siri",
            subtitle: "System Settings",
            symbolName: "sparkles",
            urlString: "x-apple.systempreferences:com.apple.Siri-Settings.extension",
            aliases: ["siri", "apple intelligence", "voice"],
            iconSource: .utType("com.apple.graphic-icon.intelligence", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/SiriPreferenceExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.accessibility",
            title: "Accessibility Settings",
            subtitle: "System Settings",
            symbolName: "accessibility",
            urlString: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension",
            aliases: ["accessibility", "voiceover", "zoom", "reduce motion"],
            iconSource: .utType("com.apple.graphic-icon.accessibility", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/AccessibilitySettingsExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.internetaccounts",
            title: "Internet Accounts",
            subtitle: "System Settings",
            symbolName: "at",
            urlString: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension",
            aliases: ["internet accounts", "mail", "google", "icloud"],
            iconSource: .extensionBundle("/System/Library/ExtensionKit/Extensions/InternetAccountsSettingsExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.appleid",
            title: "Apple Account",
            subtitle: "System Settings",
            symbolName: "person.crop.circle",
            urlString: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings",
            aliases: ["apple id", "apple account", "icloud"],
            iconSource: .utType("com.apple.graphic-icon.account", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/AppleIDSettings.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.wallet",
            title: "Wallet & Apple Pay",
            subtitle: "System Settings",
            symbolName: "creditcard",
            urlString: "x-apple.systempreferences:com.apple.WalletSettingsExtension",
            aliases: ["wallet", "apple pay", "cards"],
            iconSource: .icnsFile("/System/Library/ExtensionKit/Extensions/WalletSettingsExtension.appex/Contents/Resources/AppIcon.icns", fallbackUTType: "com.apple.graphic-icon.wallet")
        ),

        // Privacy & Security + Direct Sub-panes
        SystemSettingsPane(
            paneKey: "syspref.privacy",
            title: "Privacy & Security",
            subtitle: "System Settings",
            symbolName: "hand.raised.fill",
            urlString: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
            aliases: ["privacy", "security", "permissions", "gatekeeper", "filevault"],
            iconSource: .utType("com.apple.graphic-icon.privacy", fallbackExtensionPath: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex")
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.accessibility",
            title: "Accessibility Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "figure.stand",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            aliases: ["accessibility permission", "privacy accessibility", "tcc", "control computer"],
            iconSource: .utType("com.apple.graphic-icon.accessibility")
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.screenrecording",
            title: "Screen Recording Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "rectangle.dashed.badge.record",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            aliases: ["screen recording", "screen capture", "ocr permission", "privacy screen"],
            iconSource: .utType("com.apple.graphic-icon.screen-recording")
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.camera",
            title: "Camera Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "camera",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera",
            aliases: ["camera permission", "webcam", "privacy camera"],
            iconSource: .utType("com.apple.graphic-icon.camera")
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.microphone",
            title: "Microphone Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "mic",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
            aliases: ["microphone permission", "mic permission", "privacy microphone"],
            iconSource: .utType("com.apple.graphic-icon.microphone-access")
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.fulldisk",
            title: "Full Disk Access",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "externaldrive.badge.person.crop",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
            aliases: ["full disk access", "fda", "files permission"],
            iconSource: .utType("com.apple.graphic-icon.internal-drive")
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.automation",
            title: "Automation Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "gearshape.2",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation",
            aliases: ["automation", "applescript", "events"],
            iconSource: .utType("com.apple.graphic-icon.automation")
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.location",
            title: "Location Services",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "location.fill",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices",
            aliases: ["location", "gps", "privacy location"],
            iconSource: .utType("com.apple.graphic-icon.location")
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.inputmonitoring",
            title: "Input Monitoring Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "keyboard.badge.eye",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent",
            aliases: ["input monitoring", "keyboard permission", "listen event"],
            iconSource: .utType("com.apple.graphic-icon.input-monitoring")
        ),
    ]

    private static let byKeyMap: [String: SystemSettingsPane] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.paneKey, $0) }
    )

    public static func byKey(_ key: String) -> SystemSettingsPane? {
        byKeyMap[key]
    }
}
