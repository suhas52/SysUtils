import AppKit
import Foundation

/// Built-in registry of macOS System Settings deep links (and SysUtilities' own Settings)
/// searchable directly inside the App Launcher.
public struct SystemSettingsPane: Sendable, Equatable, Hashable {
    public let paneKey: String
    public let title: String
    public let subtitle: String
    public let symbolName: String
    public let urlString: String
    public let aliases: [String]

    public var url: URL? { URL(string: urlString) }

    public init(
        paneKey: String,
        title: String,
        subtitle: String = "System Settings",
        symbolName: String,
        urlString: String,
        aliases: [String] = []
    ) {
        self.paneKey = paneKey
        self.title = title
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.urlString = urlString
        self.aliases = aliases
    }

    @MainActor
    public func iconImage(pointSize: CGFloat = 20) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        return NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(config) ?? NSImage()
    }

    public static let sysUtilitiesSettings = SystemSettingsPane(
        paneKey: "syspref.sysutilities.settings",
        title: "SysUtilities Settings",
        subtitle: "Permissions, Hyper Key, Window Switcher, MiddleClick & Shortcuts",
        symbolName: "gearshape.fill",
        urlString: "sysutilities://settings",
        aliases: ["settings", "preferences", "permissions", "hyper", "middleclick", "shortcuts"]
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
            aliases: ["wifi", "wi-fi", "wireless", "internet"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.bluetooth",
            title: "Bluetooth Settings",
            subtitle: "System Settings · Connectivity",
            symbolName: "antenna.radiowaves.left.and.right",
            urlString: "x-apple.systempreferences:com.apple.BluetoothSettings",
            aliases: ["bluetooth", "bt", "airpods", "headphones"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.network",
            title: "Network Settings",
            subtitle: "System Settings",
            symbolName: "network",
            urlString: "x-apple.systempreferences:com.apple.Network-Settings.extension",
            aliases: ["network", "ethernet", "dns", "proxy", "firewall"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.vpn",
            title: "VPN Settings",
            subtitle: "System Settings",
            symbolName: "lock.shield",
            urlString: "x-apple.systempreferences:com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension",
            aliases: ["vpn", "tunnel", "wireguard"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.battery",
            title: "Battery Settings",
            subtitle: "System Settings · Power",
            symbolName: "battery.100percent",
            urlString: "x-apple.systempreferences:com.apple.Battery-Settings.extension",
            aliases: ["battery", "power", "energy", "low power mode", "charging"]
        ),

        // Core General & OS
        SystemSettingsPane(
            paneKey: "syspref.general",
            title: "General Settings",
            subtitle: "System Settings",
            symbolName: "gear",
            urlString: "x-apple.systempreferences:com.apple.systempreferences.GeneralSettings",
            aliases: ["general"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.about",
            title: "About This Mac",
            subtitle: "System Settings · General",
            symbolName: "laptopcomputer",
            urlString: "x-apple.systempreferences:com.apple.SystemProfiler.AboutExtension",
            aliases: ["about", "specs", "serial", "mac", "hardware", "chip", "memory"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.softwareupdate",
            title: "Software Update",
            subtitle: "System Settings · General",
            symbolName: "arrow.triangle.2.circlepath.circle",
            urlString: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension",
            aliases: ["software update", "update", "macos", "upgrade", "beta"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.storage",
            title: "Storage Settings",
            subtitle: "System Settings · General",
            symbolName: "internaldrive",
            urlString: "x-apple.systempreferences:com.apple.settings.Storage",
            aliases: ["storage", "disk", "space", "ssd", "cleanup"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.airdrop",
            title: "AirDrop & Handoff Settings",
            subtitle: "System Settings · General",
            symbolName: "airplayaudio",
            urlString: "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension",
            aliases: ["airdrop", "handoff", "universal clipboard", "continuity"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.loginitems",
            title: "Login Items & Extensions",
            subtitle: "System Settings · General",
            symbolName: "person.badge.key",
            urlString: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            aliases: ["login items", "startup", "background items", "extensions"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.datetime",
            title: "Date & Time Settings",
            subtitle: "System Settings · General",
            symbolName: "clock",
            urlString: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension",
            aliases: ["date", "time", "timezone", "clock"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.language",
            title: "Language & Region Settings",
            subtitle: "System Settings · General",
            symbolName: "globe",
            urlString: "x-apple.systempreferences:com.apple.Localization-Settings.extension",
            aliases: ["language", "region", "locale", "japanese", "english"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.sharing",
            title: "Sharing Settings",
            subtitle: "System Settings · General",
            symbolName: "folder.badge.person.crop",
            urlString: "x-apple.systempreferences:com.apple.Sharing-Settings.extension",
            aliases: ["sharing", "ssh", "remote login", "screen sharing", "airplay"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.timemachine",
            title: "Time Machine Settings",
            subtitle: "System Settings · General",
            symbolName: "clock.arrow.circlepath",
            urlString: "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension",
            aliases: ["time machine", "backup", "snapshots"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.startupdisk",
            title: "Startup Disk Settings",
            subtitle: "System Settings · General",
            symbolName: "externaldrive.badge.checkmark",
            urlString: "x-apple.systempreferences:com.apple.Startup-Disk-Settings.extension",
            aliases: ["startup disk", "boot"]
        ),

        // Display, Audio, Input & Workspace
        SystemSettingsPane(
            paneKey: "syspref.displays",
            title: "Displays Settings",
            subtitle: "System Settings",
            symbolName: "display",
            urlString: "x-apple.systempreferences:com.apple.Displays-Settings.extension",
            aliases: ["displays", "monitor", "resolution", "brightness", "night shift", "refresh rate", "hz"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.sound",
            title: "Sound Settings",
            subtitle: "System Settings",
            symbolName: "speaker.wave.3",
            urlString: "x-apple.systempreferences:com.apple.Sound-Settings.extension",
            aliases: ["sound", "audio", "volume", "output", "input", "speakers", "microphone"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.appearance",
            title: "Appearance Settings",
            subtitle: "System Settings",
            symbolName: "paintbrush",
            urlString: "x-apple.systempreferences:com.apple.Appearance-Settings.extension",
            aliases: ["appearance", "dark mode", "light mode", "theme", "accent color", "scrollbar"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.wallpaper",
            title: "Wallpaper Settings",
            subtitle: "System Settings",
            symbolName: "photo",
            urlString: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension",
            aliases: ["wallpaper", "background", "screen saver"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.desktop",
            title: "Desktop & Dock Settings",
            subtitle: "System Settings",
            symbolName: "dock.rectangle",
            urlString: "x-apple.systempreferences:com.apple.Desktop-Settings.extension",
            aliases: ["desktop", "dock", "mission control", "hot corners", "stage manager", "spaces", "tiling"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.controlcenter",
            title: "Control Center Settings",
            subtitle: "System Settings",
            symbolName: "switch.2",
            urlString: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension",
            aliases: ["control center", "menu bar"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.keyboard",
            title: "Keyboard Settings",
            subtitle: "System Settings · Input",
            symbolName: "keyboard",
            urlString: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
            aliases: ["keyboard", "input sources", "shortcuts", "modifier keys", "key repeat", "caps lock"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.trackpad",
            title: "Trackpad Settings",
            subtitle: "System Settings · Input",
            symbolName: "rectangle.and.hand.point.up.left",
            urlString: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension",
            aliases: ["trackpad", "touchpad", "tap to click", "gestures", "scroll"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.mouse",
            title: "Mouse Settings",
            subtitle: "System Settings · Input",
            symbolName: "computermouse",
            urlString: "x-apple.systempreferences:com.apple.Mouse-Settings.extension",
            aliases: ["mouse", "pointer", "tracking speed"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.printers",
            title: "Printers & Scanners",
            subtitle: "System Settings",
            symbolName: "printer",
            urlString: "x-apple.systempreferences:com.apple.Print-Scan-Settings.extension",
            aliases: ["printers", "scanners", "print"]
        ),

        // Notifications, Focus, Accounts & Accessibility
        SystemSettingsPane(
            paneKey: "syspref.notifications",
            title: "Notifications Settings",
            subtitle: "System Settings",
            symbolName: "bell.badge",
            urlString: "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            aliases: ["notifications", "alerts", "badges"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.focus",
            title: "Focus Settings",
            subtitle: "System Settings",
            symbolName: "moon.fill",
            urlString: "x-apple.systempreferences:com.apple.Focus-Settings.extension",
            aliases: ["focus", "do not disturb", "dnd"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.screentime",
            title: "Screen Time Settings",
            subtitle: "System Settings",
            symbolName: "hourglass",
            urlString: "x-apple.systempreferences:com.apple.Screen-Time-Settings.extension",
            aliases: ["screen time", "limits", "downtime"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.lockscreen",
            title: "Lock Screen Settings",
            subtitle: "System Settings",
            symbolName: "lock.display",
            urlString: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension",
            aliases: ["lock screen", "sleep", "screen saver", "password"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.touchid",
            title: "Touch ID & Password",
            subtitle: "System Settings",
            symbolName: "touchid",
            urlString: "x-apple.systempreferences:com.apple.Touch-ID-Settings.extension",
            aliases: ["touch id", "fingerprint", "password"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.users",
            title: "Users & Groups",
            subtitle: "System Settings",
            symbolName: "person.2",
            urlString: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension",
            aliases: ["users", "groups", "accounts", "admin"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.spotlight",
            title: "Spotlight Settings",
            subtitle: "System Settings",
            symbolName: "magnifyingglass",
            urlString: "x-apple.systempreferences:com.apple.Spotlight-Settings.extension",
            aliases: ["spotlight", "search", "indexing"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.siri",
            title: "Apple Intelligence & Siri",
            subtitle: "System Settings",
            symbolName: "sparkles",
            urlString: "x-apple.systempreferences:com.apple.Siri-Settings.extension",
            aliases: ["siri", "apple intelligence", "voice"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.accessibility",
            title: "Accessibility Settings",
            subtitle: "System Settings",
            symbolName: "accessibility",
            urlString: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension",
            aliases: ["accessibility", "voiceover", "zoom", "reduce motion"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.internetaccounts",
            title: "Internet Accounts",
            subtitle: "System Settings",
            symbolName: "at",
            urlString: "x-apple.systempreferences:com.apple.Internet-Accounts-Settings.extension",
            aliases: ["internet accounts", "mail", "google", "icloud"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.appleid",
            title: "Apple Account",
            subtitle: "System Settings",
            symbolName: "person.crop.circle",
            urlString: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings",
            aliases: ["apple id", "apple account", "icloud"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.wallet",
            title: "Wallet & Apple Pay",
            subtitle: "System Settings",
            symbolName: "creditcard",
            urlString: "x-apple.systempreferences:com.apple.WalletSettingsExtension",
            aliases: ["wallet", "apple pay", "cards"]
        ),

        // Privacy & Security + Direct Sub-panes
        SystemSettingsPane(
            paneKey: "syspref.privacy",
            title: "Privacy & Security",
            subtitle: "System Settings",
            symbolName: "hand.raised.fill",
            urlString: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
            aliases: ["privacy", "security", "permissions", "gatekeeper", "filevault"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.accessibility",
            title: "Accessibility Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "figure.stand",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            aliases: ["accessibility permission", "privacy accessibility", "tcc", "control computer"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.screenrecording",
            title: "Screen Recording Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "rectangle.dashed.badge.record",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            aliases: ["screen recording", "screen capture", "ocr permission", "privacy screen"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.camera",
            title: "Camera Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "camera",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera",
            aliases: ["camera permission", "webcam", "privacy camera"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.microphone",
            title: "Microphone Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "mic",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
            aliases: ["microphone permission", "mic permission", "privacy microphone"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.fulldisk",
            title: "Full Disk Access",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "externaldrive.badge.person.crop",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
            aliases: ["full disk access", "fda", "files permission"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.automation",
            title: "Automation Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "gearshape.2",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation",
            aliases: ["automation", "applescript", "events"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.location",
            title: "Location Services",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "location.fill",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices",
            aliases: ["location", "gps", "privacy location"]
        ),
        SystemSettingsPane(
            paneKey: "syspref.privacy.inputmonitoring",
            title: "Input Monitoring Permissions",
            subtitle: "System Settings · Privacy & Security",
            symbolName: "keyboard.badge.eye",
            urlString: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent",
            aliases: ["input monitoring", "keyboard permission", "listen event"]
        ),
    ]

    private static let byKeyMap: [String: SystemSettingsPane] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.paneKey, $0) }
    )

    public static func byKey(_ key: String) -> SystemSettingsPane? {
        byKeyMap[key]
    }
}
