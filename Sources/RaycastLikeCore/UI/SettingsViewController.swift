import AppKit
import Carbon
import CoreGraphics
import ServiceManagement

/// Flipped document container so vertical `NSStackView` anchors cleanly to the top of `NSScrollView`.
@MainActor
private final class FlippedSettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// System-wide Settings UI for macOS permissions (Accessibility, Screen Recording),
/// Hyper Key & Window Switcher toggles, Launch at Login, built-in command shortcuts,
/// and maintenance actions.
@MainActor
public final class SettingsViewController: NSViewController {
    public struct StateSnapshot: Sendable {
        public let accessibilityGranted: Bool
        public let screenRecordingGranted: Bool
        public let hyperKeyEnabled: Bool
        public let windowSwitcherEnabled: Bool
        public let middleClickEnabled: Bool
        public let instantSpaceSwitcherEnabled: Bool
        public let mouseActionsEnabled: Bool
        public let reverseMouseScrollEnabled: Bool
        public let sottoStatus: NoiseCancellingController.StatusSnapshot
        public let indexedAppCount: Int
        public let yomitanDictionaryCount: Int

        public init(
            accessibilityGranted: Bool,
            screenRecordingGranted: Bool,
            hyperKeyEnabled: Bool,
            windowSwitcherEnabled: Bool,
            middleClickEnabled: Bool,
            instantSpaceSwitcherEnabled: Bool,
            mouseActionsEnabled: Bool,
            reverseMouseScrollEnabled: Bool,
            sottoStatus: NoiseCancellingController.StatusSnapshot,
            indexedAppCount: Int,
            yomitanDictionaryCount: Int
        ) {
            self.accessibilityGranted = accessibilityGranted
            self.screenRecordingGranted = screenRecordingGranted
            self.hyperKeyEnabled = hyperKeyEnabled
            self.windowSwitcherEnabled = windowSwitcherEnabled
            self.middleClickEnabled = middleClickEnabled
            self.instantSpaceSwitcherEnabled = instantSpaceSwitcherEnabled
            self.mouseActionsEnabled = mouseActionsEnabled
            self.reverseMouseScrollEnabled = reverseMouseScrollEnabled
            self.sottoStatus = sottoStatus
            self.indexedAppCount = indexedAppCount
            self.yomitanDictionaryCount = yomitanDictionaryCount
        }
    }

    private let stateProvider: () -> StateSnapshot
    private let shortcutForKey: (String) -> HotkeySpec?
    private let onRequestAccessibility: () -> Void
    private let onRequestScreenRecording: () -> Void
    private let onSetHyperKeyEnabled: (Bool) -> Void
    private let onSetWindowSwitcherEnabled: (Bool) -> Void
    private let onSetMiddleClickEnabled: (Bool) -> Void
    private let onSetInstantSpaceSwitcherEnabled: (Bool) -> Void
    private let onSetMouseActionsEnabled: (Bool) -> Void
    private let onSetReverseMouseScrollEnabled: (Bool) -> Void
    private let onSetSottoEnabled: (Bool) -> Void
    private let onSelectSottoMic: (String) -> Void
    private let onSetSottoStrength: (Int) -> Void
    private let onInstallSottoDriver: () -> Void
    private let onRefreshApps: () -> Int
    private let onOpenYomitanDictionaries: () -> Void
    private let onSaveShortcut: (String, HotkeySpec) -> Void
    private let onRemoveShortcut: (String) -> Void
    private let onRecordingStateChanged: (Bool) -> Void
    private let onDismissRequested: () -> Void

    private let visualEffectView = NSVisualEffectView()
    private let closeButton = NSButton(title: "⎋", target: nil, action: nil)
    private let scrollView = NSScrollView()
    private let documentView = FlippedSettingsDocumentView()
    private let contentStack = NSStackView()
    private let footerLabel = NSTextField(labelWithString: "⌘, Open from Launcher · ⌘K on any app in Launcher sets its shortcut · ⎋ Close")
    private let shortcutRecorderOverlay = ShortcutRecorderOverlay()

    // Live UI Controls updated on refreshState()
    private let accessibilityBadge = NSTextField(labelWithString: "")
    private let accessibilityButton = NSButton(title: "Grant Access…", target: nil, action: nil)
    private let screenRecordingBadge = NSTextField(labelWithString: "")
    private let screenRecordingButton = NSButton(title: "Grant Access…", target: nil, action: nil)

    private let hyperKeySwitch = NSSwitch()
    private let windowSwitcherSwitch = NSSwitch()
    private let middleClickSwitch = NSSwitch()
    private let instantSpaceSwitcherSwitch = NSSwitch()
    private let mouseActionsSwitch = NSSwitch()
    private let reverseMouseScrollSwitch = NSSwitch()
    private let launchAtLoginSwitch = NSSwitch()
    private let launchAtLoginSubtitle = NSTextField(wrappingLabelWithString: "Start RaycastLike automatically when logging in.")

    private let sottoEnableSwitch = NSSwitch()
    private let sottoStatusSubtitle = NSTextField(wrappingLabelWithString: "")
    private let sottoMicPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sottoStrengthSlider = NSSlider(value: 90, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let sottoStrengthLabel = NSTextField(labelWithString: "90%")
    private let sottoDriverBadge = NSTextField(labelWithString: "")
    private let sottoDriverButton = NSButton(title: "Install Driver…", target: nil, action: nil)
    private var displayedMicUIDs: [String] = []

    private let appsSubtitleLabel = NSTextField(labelWithString: "")
    private let yomitanSubtitleLabel = NSTextField(labelWithString: "")
    private var commandShortcutLabels: [String: NSTextField] = [:]

    public init(
        stateProvider: @escaping () -> StateSnapshot,
        shortcutForKey: @escaping (String) -> HotkeySpec?,
        onRequestAccessibility: @escaping () -> Void,
        onRequestScreenRecording: @escaping () -> Void,
        onSetHyperKeyEnabled: @escaping (Bool) -> Void,
        onSetWindowSwitcherEnabled: @escaping (Bool) -> Void,
        onSetMiddleClickEnabled: @escaping (Bool) -> Void,
        onSetInstantSpaceSwitcherEnabled: @escaping (Bool) -> Void,
        onSetMouseActionsEnabled: @escaping (Bool) -> Void,
        onSetReverseMouseScrollEnabled: @escaping (Bool) -> Void,
        onSetSottoEnabled: @escaping (Bool) -> Void,
        onSelectSottoMic: @escaping (String) -> Void,
        onSetSottoStrength: @escaping (Int) -> Void,
        onInstallSottoDriver: @escaping () -> Void,
        onRefreshApps: @escaping () -> Int,
        onOpenYomitanDictionaries: @escaping () -> Void,
        onSaveShortcut: @escaping (String, HotkeySpec) -> Void,
        onRemoveShortcut: @escaping (String) -> Void,
        onRecordingStateChanged: @escaping (Bool) -> Void,
        onDismissRequested: @escaping () -> Void
    ) {
        self.stateProvider = stateProvider
        self.shortcutForKey = shortcutForKey
        self.onRequestAccessibility = onRequestAccessibility
        self.onRequestScreenRecording = onRequestScreenRecording
        self.onSetHyperKeyEnabled = onSetHyperKeyEnabled
        self.onSetWindowSwitcherEnabled = onSetWindowSwitcherEnabled
        self.onSetMiddleClickEnabled = onSetMiddleClickEnabled
        self.onSetInstantSpaceSwitcherEnabled = onSetInstantSpaceSwitcherEnabled
        self.onSetMouseActionsEnabled = onSetMouseActionsEnabled
        self.onSetReverseMouseScrollEnabled = onSetReverseMouseScrollEnabled
        self.onSetSottoEnabled = onSetSottoEnabled
        self.onSelectSottoMic = onSelectSottoMic
        self.onSetSottoStrength = onSetSottoStrength
        self.onInstallSottoDriver = onInstallSottoDriver
        self.onRefreshApps = onRefreshApps
        self.onOpenYomitanDictionaries = onOpenYomitanDictionaries
        self.onSaveShortcut = onSaveShortcut
        self.onRemoveShortcut = onRemoveShortcut
        self.onRecordingStateChanged = onRecordingStateChanged
        self.onDismissRequested = onDismissRequested
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: SettingsPanel.defaultSize))
        self.view = root
        setupLayout(in: root)
        refreshState()
    }

    public func refreshState() {
        guard isViewLoaded else { return }
        let snap = stateProvider()

        configurePermissionBadge(
            accessibilityBadge,
            button: accessibilityButton,
            granted: snap.accessibilityGranted
        )
        configurePermissionBadge(
            screenRecordingBadge,
            button: screenRecordingButton,
            granted: snap.screenRecordingGranted
        )

        hyperKeySwitch.state = snap.hyperKeyEnabled ? .on : .off
        hyperKeySwitch.isEnabled = snap.accessibilityGranted
        windowSwitcherSwitch.state = snap.windowSwitcherEnabled ? .on : .off
        middleClickSwitch.state = snap.middleClickEnabled ? .on : .off
        instantSpaceSwitcherSwitch.state = snap.instantSpaceSwitcherEnabled ? .on : .off
        mouseActionsSwitch.state = snap.mouseActionsEnabled ? .on : .off
        reverseMouseScrollSwitch.state = snap.reverseMouseScrollEnabled ? .on : .off

        let loginEnabled = (SMAppService.mainApp.status == .enabled)
        launchAtLoginSwitch.state = loginEnabled ? .on : .off

        let sotto = snap.sottoStatus
        sottoEnableSwitch.state = sotto.isEnabled ? .on : .off
        sottoEnableSwitch.isEnabled = sotto.dylibAvailable && sotto.bridgeReady
        sottoStatusSubtitle.stringValue = sotto.statusMessage
        sottoStatusSubtitle.textColor = (sotto.isRunning) ? .systemGreen : .secondaryLabelColor

        sottoStrengthSlider.integerValue = sotto.strength
        sottoStrengthLabel.stringValue = "\(sotto.strength)%"

        let newUIDs = sotto.availableMics.map(\.uid)
        if newUIDs != displayedMicUIDs {
            displayedMicUIDs = newUIDs
            sottoMicPopup.removeAllItems()
            if sotto.availableMics.isEmpty {
                sottoMicPopup.addItem(withTitle: "No Physical Microphones")
                sottoMicPopup.isEnabled = false
            } else {
                for mic in sotto.availableMics {
                    sottoMicPopup.addItem(withTitle: mic.name)
                }
                sottoMicPopup.isEnabled = true
            }
        }
        if let idx = displayedMicUIDs.firstIndex(of: sotto.selectedMicUID) {
            sottoMicPopup.selectItem(at: idx)
        }

        if sotto.driverInstalled {
            sottoDriverBadge.stringValue = sotto.bridgeReady ? "● Ready" : "● Installed"
            sottoDriverBadge.textColor = sotto.bridgeReady ? .systemGreen : .systemOrange
            sottoDriverButton.title = "Reinstall Driver…"
        } else {
            sottoDriverBadge.stringValue = "● Not Installed"
            sottoDriverBadge.textColor = .systemOrange
            sottoDriverButton.title = "Install Driver…"
        }

        appsSubtitleLabel.stringValue = "\(snap.indexedAppCount) applications indexed"
        yomitanSubtitleLabel.stringValue = "\(snap.yomitanDictionaryCount) Yomitan dictionaries installed"

        for command in LauncherCommand.all {
            if let badge = commandShortcutLabels[command.commandKey] {
                let spec = shortcutForKey(command.commandKey)
                badge.stringValue = spec?.displayString ?? "Not Set"
                badge.textColor = spec == nil ? .tertiaryLabelColor : .labelColor
            }
        }
    }

    public func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard shortcutRecorderOverlay.isHidden else { return false }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == UInt16(kVK_Escape), flags.isEmpty {
            onDismissRequested()
            return true
        }
        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "w" {
            onDismissRequested()
            return true
        }
        return false
    }

    // MARK: - Layout

    private func setupLayout(in root: NSView) {
        visualEffectView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.material = .hudWindow
        visualEffectView.blendingMode = .behindWindow
        visualEffectView.state = .active
        visualEffectView.wantsLayer = true
        visualEffectView.layer?.cornerRadius = 16
        visualEffectView.layer?.masksToBounds = true
        visualEffectView.layer?.borderWidth = 1
        visualEffectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        root.addSubview(visualEffectView)

        NSLayoutConstraint.activate([
            visualEffectView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            visualEffectView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            visualEffectView.topAnchor.constraint(equalTo: root.topAnchor),
            visualEffectView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        // Header
        let headerView = NSView()
        headerView.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.addSubview(headerView)

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        let symbolCfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        iconView.image = NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: "Settings")?
            .withSymbolConfiguration(symbolCfg)
        iconView.contentTintColor = .controlAccentColor

        let titleLabel = NSTextField(labelWithString: "RaycastLike Settings")
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.bezelStyle = .rounded
        closeButton.controlSize = .small
        closeButton.target = self
        closeButton.action = #selector(closeTapped)

        headerView.addSubview(iconView)
        headerView.addSubview(titleLabel)
        headerView.addSubview(closeButton)

        let headerDivider = NSBox()
        headerDivider.boxType = .separator
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.addSubview(headerDivider)

        // Scrollable Body
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        documentView.translatesAutoresizingMaskIntoConstraints = false

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 16
        contentStack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 20, right: 20)

        documentView.addSubview(contentStack)
        scrollView.documentView = documentView
        visualEffectView.addSubview(scrollView)

        // Footer
        let footerDivider = NSBox()
        footerDivider.boxType = .separator
        footerDivider.translatesAutoresizingMaskIntoConstraints = false
        visualEffectView.addSubview(footerDivider)

        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        footerLabel.font = .systemFont(ofSize: 11)
        footerLabel.textColor = .secondaryLabelColor
        visualEffectView.addSubview(footerLabel)

        buildSections()

        visualEffectView.addSubview(shortcutRecorderOverlay)

        NSLayoutConstraint.activate([
            headerView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            headerView.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 50),

            iconView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 18),
            iconView.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -14),
            closeButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerDivider.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            headerDivider.topAnchor.constraint(equalTo: headerView.bottomAnchor),

            scrollView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),

            footerDivider.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor, constant: -28),

            footerLabel.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor, constant: 16),
            footerLabel.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor, constant: -16),
            footerLabel.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor, constant: -7),

            shortcutRecorderOverlay.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
            shortcutRecorderOverlay.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
            shortcutRecorderOverlay.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
            shortcutRecorderOverlay.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),
        ])
    }

    private func buildSections() {
        // 1. Permissions Section
        addSectionTitle("Permissions")
        let permCard = makeCard([
            makePermissionRow(
                title: "Accessibility",
                subtitle: "Required for ⌘Space Launcher, ⌘Tab Window Switcher, Hyper Key, and global shortcuts.",
                badge: accessibilityBadge,
                button: accessibilityButton,
                action: #selector(grantAccessibilityTapped)
            ),
            makePermissionRow(
                title: "Screen Recording",
                subtitle: "Required for Screen Region OCR, Whole Screen OCR, and OCR + Yomitan Lookup.",
                badge: screenRecordingBadge,
                button: screenRecordingButton,
                action: #selector(grantScreenRecordingTapped)
            ),
        ])
        addCardToStack(permCard)

        // 2. System-Wide Features Section
        addSectionTitle("System-Wide Features")
        hyperKeySwitch.target = self
        hyperKeySwitch.action = #selector(hyperKeySwitchToggled(_:))
        windowSwitcherSwitch.target = self
        windowSwitcherSwitch.action = #selector(windowSwitcherSwitchToggled(_:))
        middleClickSwitch.target = self
        middleClickSwitch.action = #selector(middleClickSwitchToggled(_:))
        instantSpaceSwitcherSwitch.target = self
        instantSpaceSwitcherSwitch.action = #selector(instantSpaceSwitcherToggled(_:))
        mouseActionsSwitch.target = self
        mouseActionsSwitch.action = #selector(mouseActionsToggled(_:))
        reverseMouseScrollSwitch.target = self
        reverseMouseScrollSwitch.action = #selector(reverseMouseScrollToggled(_:))
        launchAtLoginSwitch.target = self
        launchAtLoginSwitch.action = #selector(launchAtLoginSwitchToggled(_:))

        let featuresCard = makeCard([
            makeSwitchRow(
                title: "Hyper Key (Caps Lock → ⌃⌥⌘)",
                subtitle: "Disables Caps Lock toggling and emits Control + Option + Command while held.",
                toggle: hyperKeySwitch
            ),
            makeSwitchRow(
                title: "Window Switcher (⌘Tab)",
                subtitle: "Replaces system ⌘Tab with a Space-scoped per-window icon & title switcher.",
                toggle: windowSwitcherSwitch
            ),
            makeSwitchRow(
                title: "Instant Space Switcher (⌃⌥⌘ + J/K, 1–0)",
                subtitle: "Switches Spaces instantly without animation (Hyper + J/K prev/next, 1–0 jump).",
                toggle: instantSpaceSwitcherSwitch
            ),
            makeSwitchRow(
                title: "Three-Finger Tap Middle Click",
                subtitle: "Translates a quick 3-finger trackpad tap into a middle mouse button click.",
                toggle: middleClickSwitch
            ),
            makeSwitchRow(
                title: "Notch & Mouse Button Actions",
                subtitle: "Notch left/right/middle click (prev/next Space, Mission Control) & ⌘+Middle/Back/Forward.",
                toggle: mouseActionsSwitch
            ),
            makeSwitchRow(
                title: "Reverse Mouse Scroll Wheel",
                subtitle: "Inverts scroll wheel direction for mice while keeping trackpad scrolling natural.",
                toggle: reverseMouseScrollSwitch
            ),
            makeSwitchRow(
                title: "Launch at Login",
                subtitleLabel: launchAtLoginSubtitle,
                toggle: launchAtLoginSwitch
            ),
        ])
        addCardToStack(featuresCard)

        // 3. Noise-Cancelling Microphone (Sotto / DeepFilterNet3)
        addSectionTitle("Noise-Cancelling Microphone (Sotto)")
        sottoEnableSwitch.target = self
        sottoEnableSwitch.action = #selector(sottoEnableToggled(_:))
        sottoMicPopup.target = self
        sottoMicPopup.action = #selector(sottoMicSelected(_:))
        sottoMicPopup.controlSize = .small
        sottoStrengthSlider.target = self
        sottoStrengthSlider.action = #selector(sottoStrengthChanged(_:))
        sottoStrengthSlider.controlSize = .small
        sottoStrengthSlider.widthAnchor.constraint(equalToConstant: 140).isActive = true
        sottoStrengthLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        sottoStrengthLabel.alignment = .right
        sottoStrengthLabel.widthAnchor.constraint(equalToConstant: 38).isActive = true

        let strengthControls = NSStackView(views: [sottoStrengthSlider, sottoStrengthLabel])
        strengthControls.orientation = .horizontal
        strengthControls.spacing = 6
        strengthControls.alignment = .centerY

        sottoDriverBadge.font = .systemFont(ofSize: 11, weight: .semibold)
        sottoDriverBadge.setContentHuggingPriority(.required, for: .horizontal)
        let driverTitle = NSTextField(labelWithString: "SottoAudio HAL Driver")
        driverTitle.font = .systemFont(ofSize: 13.5, weight: .medium)
        let driverTitleRow = NSStackView(views: [driverTitle, sottoDriverBadge])
        driverTitleRow.orientation = .horizontal
        driverTitleRow.spacing = 8
        driverTitleRow.alignment = .firstBaseline
        let driverSub = NSTextField(wrappingLabelWithString: "Installs the virtual \"Sotto Microphone\" system-wide to /Library/Audio/Plug-Ins/HAL.")
        driverSub.font = .systemFont(ofSize: 11.5)
        driverSub.textColor = .secondaryLabelColor
        let driverLeft = NSStackView(views: [driverTitleRow, driverSub])
        driverLeft.orientation = .vertical
        driverLeft.alignment = .leading
        driverLeft.spacing = 3
        sottoDriverButton.bezelStyle = .rounded
        sottoDriverButton.controlSize = .small
        sottoDriverButton.target = self
        sottoDriverButton.action = #selector(installSottoDriverTapped)
        sottoDriverButton.setContentHuggingPriority(.required, for: .horizontal)

        let sottoCard = makeCard([
            makeSwitchRow(
                title: "Enable Noise-Cancelling Mic",
                subtitleLabel: sottoStatusSubtitle,
                toggle: sottoEnableSwitch
            ),
            makeControlRow(
                title: "Input Microphone",
                subtitle: "Physical microphone denoised locally with DeepFilterNet3.",
                control: sottoMicPopup
            ),
            makeControlRow(
                title: "Suppression Strength",
                subtitle: "Higher removes more keyboard, fan, and room noise (default 90%).",
                control: strengthControls
            ),
            wrapRow(left: driverLeft, right: sottoDriverButton),
        ])
        addCardToStack(sottoCard)

        // 4. Built-in Shortcuts Section
        addSectionTitle("Built-in Shortcuts")
        var commandRows: [NSView] = []
        for (index, command) in LauncherCommand.all.enumerated() {
            commandRows.append(makeCommandShortcutRow(command: command, tag: index))
        }
        addCardToStack(makeCard(commandRows))

        // 4. Data & Index Section
        addSectionTitle("Index & Dictionaries")
        let refreshAppsBtn = NSButton(title: "Refresh Apps", target: self, action: #selector(refreshAppsTapped))
        refreshAppsBtn.bezelStyle = .rounded
        refreshAppsBtn.controlSize = .small

        let manageDictsBtn = NSButton(title: "Manage Dictionaries…", target: self, action: #selector(manageDictionariesTapped))
        manageDictsBtn.bezelStyle = .rounded
        manageDictsBtn.controlSize = .small

        let dataCard = makeCard([
            makeActionRow(title: "Applications Index", subtitleLabel: appsSubtitleLabel, button: refreshAppsBtn),
            makeActionRow(title: "Yomitan Dictionaries", subtitleLabel: yomitanSubtitleLabel, button: manageDictsBtn),
        ])
        addCardToStack(dataCard)
    }

    // MARK: - Section & Row Builders

    private func addSectionTitle(_ title: String) {
        let label = NSTextField(labelWithString: title.uppercased())
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        contentStack.addArrangedSubview(label)
    }

    private func addCardToStack(_ card: NSView) {
        contentStack.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -40).isActive = true
    }

    private func makeCard(_ rows: [NSView]) -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.32).cgColor
        card.layer?.cornerRadius = 10
        card.layer?.borderWidth = 0.5
        card.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.4).cgColor

        let stack = NSStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0

        for (index, row) in rows.enumerated() {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if index < rows.count - 1 {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                stack.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        return card
    }

    private func makePermissionRow(
        title: String,
        subtitle: String,
        badge: NSTextField,
        button: NSButton,
        action: Selector
    ) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)

        badge.font = .systemFont(ofSize: 11, weight: .semibold)
        badge.setContentHuggingPriority(.required, for: .horizontal)

        let titleRow = NSStackView(views: [titleLabel, badge])
        titleRow.orientation = .horizontal
        titleRow.spacing = 8
        titleRow.alignment = .firstBaseline

        let subLabel = NSTextField(wrappingLabelWithString: subtitle)
        subLabel.font = .systemFont(ofSize: 11.5)
        subLabel.textColor = .secondaryLabelColor

        let textStack = NSStackView(views: [titleRow, subLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3

        button.bezelStyle = .rounded
        button.controlSize = .small
        button.target = self
        button.action = action
        button.setContentHuggingPriority(.required, for: .horizontal)

        return wrapRow(left: textStack, right: button)
    }

    private func makeSwitchRow(title: String, subtitle: String, toggle: NSSwitch) -> NSView {
        let subLabel = NSTextField(wrappingLabelWithString: subtitle)
        return makeSwitchRow(title: title, subtitleLabel: subLabel, toggle: toggle)
    }

    private func makeSwitchRow(title: String, subtitleLabel: NSTextField, toggle: NSSwitch) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)

        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.textColor = .secondaryLabelColor

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3

        toggle.controlSize = .small
        toggle.setContentHuggingPriority(.required, for: .horizontal)

        return wrapRow(left: textStack, right: toggle)
    }

    private func makeCommandShortcutRow(command: LauncherCommand, tag: Int) -> NSView {
        let iconView = NSImageView()
        let symbolCfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        iconView.image = NSImage(systemSymbolName: command.symbolName, accessibilityDescription: command.title)?
            .withSymbolConfiguration(symbolCfg)
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        let titleLabel = NSTextField(labelWithString: command.title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)

        let leftStack = NSStackView(views: [iconView, titleLabel])
        leftStack.orientation = .horizontal
        leftStack.spacing = 8
        leftStack.alignment = .centerY

        let shortcutBadge = NSTextField(labelWithString: "Not Set")
        shortcutBadge.font = .monospacedSystemFont(ofSize: 11.5, weight: .medium)
        shortcutBadge.alignment = .right
        shortcutBadge.setContentHuggingPriority(.required, for: .horizontal)
        commandShortcutLabels[command.commandKey] = shortcutBadge

        let editBtn = NSButton(title: "Edit", target: self, action: #selector(editCommandShortcutTapped(_:)))
        editBtn.tag = tag
        editBtn.bezelStyle = .rounded
        editBtn.controlSize = .small
        editBtn.setContentHuggingPriority(.required, for: .horizontal)

        let rightStack = NSStackView(views: [shortcutBadge, editBtn])
        rightStack.orientation = .horizontal
        rightStack.spacing = 8
        rightStack.alignment = .centerY

        return wrapRow(left: leftStack, right: rightStack)
    }

    private func makeActionRow(title: String, subtitleLabel: NSTextField, button: NSButton) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)

        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.textColor = .secondaryLabelColor

        let textStack = NSStackView(views: [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        button.setContentHuggingPriority(.required, for: .horizontal)
        return wrapRow(left: textStack, right: button)
    }

    private func makeControlRow(title: String, subtitle: String, control: NSView) -> NSView {
        let subLabel = NSTextField(wrappingLabelWithString: subtitle)
        subLabel.font = .systemFont(ofSize: 11.5)
        subLabel.textColor = .secondaryLabelColor

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .medium)

        let textStack = NSStackView(views: [titleLabel, subLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        control.setContentHuggingPriority(.required, for: .horizontal)
        return wrapRow(left: textStack, right: control)
    }

    private func wrapRow(left: NSView, right: NSView) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let hStack = NSStackView(views: [left, NSView(), right])
        hStack.translatesAutoresizingMaskIntoConstraints = false
        hStack.orientation = .horizontal
        hStack.alignment = .centerY
        hStack.spacing = 12

        container.addSubview(hStack)
        NSLayoutConstraint.activate([
            hStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            hStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            hStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            hStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])
        return container
    }

    private func configurePermissionBadge(_ badge: NSTextField, button: NSButton, granted: Bool) {
        if granted {
            badge.stringValue = "● Granted"
            badge.textColor = .systemGreen
            button.title = "Open Settings"
        } else {
            badge.stringValue = "● Not Granted"
            badge.textColor = .systemOrange
            button.title = "Grant Access…"
        }
    }

    // MARK: - Actions

    @objc private func closeTapped() {
        onDismissRequested()
    }

    @objc private func grantAccessibilityTapped() {
        onRequestAccessibility()
        refreshState()
    }

    @objc private func grantScreenRecordingTapped() {
        onRequestScreenRecording()
        refreshState()
    }

    @objc private func hyperKeySwitchToggled(_ sender: NSSwitch) {
        onSetHyperKeyEnabled(sender.state == .on)
        refreshState()
    }

    @objc private func windowSwitcherSwitchToggled(_ sender: NSSwitch) {
        onSetWindowSwitcherEnabled(sender.state == .on)
        refreshState()
    }

    @objc private func middleClickSwitchToggled(_ sender: NSSwitch) {
        onSetMiddleClickEnabled(sender.state == .on)
        refreshState()
    }

    @objc private func instantSpaceSwitcherToggled(_ sender: NSSwitch) {
        onSetInstantSpaceSwitcherEnabled(sender.state == .on)
        refreshState()
    }

    @objc private func mouseActionsToggled(_ sender: NSSwitch) {
        onSetMouseActionsEnabled(sender.state == .on)
        refreshState()
    }

    @objc private func reverseMouseScrollToggled(_ sender: NSSwitch) {
        onSetReverseMouseScrollEnabled(sender.state == .on)
        refreshState()
    }

    @objc private func sottoEnableToggled(_ sender: NSSwitch) {
        onSetSottoEnabled(sender.state == .on)
        refreshState()
    }

    @objc private func sottoMicSelected(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard idx >= 0, idx < displayedMicUIDs.count else { return }
        onSelectSottoMic(displayedMicUIDs[idx])
        refreshState()
    }

    @objc private func sottoStrengthChanged(_ sender: NSSlider) {
        let val = sender.integerValue
        sottoStrengthLabel.stringValue = "\(val)%"
        onSetSottoStrength(val)
    }

    @objc private func installSottoDriverTapped() {
        onInstallSottoDriver()
        refreshState()
    }

    @objc private func launchAtLoginSwitchToggled(_ sender: NSSwitch) {
        let enable = (sender.state == .on)
        do {
            if enable {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginSubtitle.stringValue = "Start RaycastLike automatically when logging in."
            launchAtLoginSubtitle.textColor = .secondaryLabelColor
        } catch {
            launchAtLoginSwitch.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
            launchAtLoginSubtitle.stringValue = "Launch at Login requires running the packaged RaycastLike.app bundle (\(error.localizedDescription))."
            launchAtLoginSubtitle.textColor = .systemOrange
        }
    }

    @objc private func refreshAppsTapped() {
        let count = onRefreshApps()
        appsSubtitleLabel.stringValue = "\(count) applications indexed"
    }

    @objc private func manageDictionariesTapped() {
        onOpenYomitanDictionaries()
    }

    @objc private func editCommandShortcutTapped(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < LauncherCommand.all.count else { return }
        let command = LauncherCommand.all[idx]

        let commandIcon = NSImage(
            systemSymbolName: command.symbolName,
            accessibilityDescription: command.title
        ) ?? NSImage()

        onRecordingStateChanged(true)
        shortcutRecorderOverlay.present(
            title: command.title,
            icon: commandIcon,
            existingShortcut: shortcutForKey(command.commandKey),
            onSave: { [weak self] spec in
                guard let self else { return }
                self.onRecordingStateChanged(false)
                self.onSaveShortcut(command.commandKey, spec)
                self.refreshState()
            },
            onClear: { [weak self] in
                guard let self else { return }
                self.onRecordingStateChanged(false)
                self.onRemoveShortcut(command.commandKey)
                self.refreshState()
            },
            onCancel: { [weak self] in
                self?.onRecordingStateChanged(false)
            }
        )
    }
}
