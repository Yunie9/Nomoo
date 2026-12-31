import AppKit
import UserNotifications

// Only values offered by these controls may reach Ghostty's config parser.
struct TerminalOptions {
    let key: String
    let title: String
    let choices: [(name: String, value: String)]

    static let options = [
        Self(key: "adjust-cell-height", title: "Line height", choices: [
            ("Default", ""), ("+5%", "5%"), ("+10%", "10%"), ("+15%", "15%"), ("+20%", "20%"), ("+30%", "30%")]),
        Self(key: "minimum-contrast", title: "Minimum contrast", choices: [
            ("Default", ""), ("3 : 1", "3"), ("4.5 : 1", "4.5"), ("7 : 1", "7")]),
        Self(key: "font-thicken", title: "Stroke weight", choices: [("Regular", ""), ("Thicker", "true")]),
        Self(key: "font-feature", title: "Ligatures", choices: [("Font default", ""), ("Off", "-liga")]),
        Self(key: "cursor-style", title: "Shape", choices: [
            ("Block", ""), ("Bar", "bar"), ("Underline", "underline"), ("Hollow block", "block_hollow")]),
        Self(key: "cursor-style-blink", title: "Blink", choices: [("Automatic", ""), ("On", "true"), ("Off", "false")]),
        Self(key: "cursor-opacity", title: "Opacity", choices: [
            ("100%", ""), ("85%", "0.85"), ("70%", "0.7"), ("50%", "0.5")]),
        Self(key: "mouse-scroll-multiplier", title: "Scroll speed", choices: [
            ("Default", ""), ("0.5×", "precision:0.5,discrete:1.5"), ("1.5×", "precision:1.5,discrete:4.5"),
            ("2×", "precision:2,discrete:6"), ("3×", "precision:3,discrete:9")]),
        Self(key: "scroll-to-bottom", title: "Scroll to bottom", choices: [
            ("On typing", ""), ("On output", "no-keystroke,output"), ("Both", "keystroke,output"), ("Never", "no-keystroke,no-output")]),
        Self(key: "scrollback-limit", title: "History per new terminal", choices: [
            ("10 MB", ""), ("5 MB", "5000000"), ("25 MB", "25000000"), ("50 MB", "50000000"),
            ("100 MB", "100000000"), ("250 MB", "250000000")])
    ]
}

struct NoticePreferences: Codable {
    var banners = true
    var sound = false
    var suppressFocused = true
    var privateTitles = false
}

struct GeneralPreferences: Codable {
    // Older preferences were persisted directly to UserDefaults.
    private var terminalPrivacy: TerminalPrivacy?
    var privacy: TerminalPrivacy {
        get { terminalPrivacy ?? TerminalPrivacy() }
        set { terminalPrivacy = newValue }
    }

    private var notices: NoticePreferences?
    var notifications: NoticePreferences {
        get { notices ?? NoticePreferences() }
        set { notices = newValue }
    }

    enum TitleMode: String, Codable, CaseIterable {
        case automatic = "Program or folder", folder = "Folder", fixed = "Terminal"
    }
    var titleMode = TitleMode.automatic
    static let fontKeys: Set<String> = ["font-family", "font-thicken", "font-feature", "adjust-cell-height"]
    var contentStyle: ContentStyle {
        let values = terminalOptions ?? [:]
        return ContentStyle(family: values["font-family"] ?? "", size: fontSize,
            thick: values["font-thicken"] == "true", ligatures: values["font-feature"] != "-liga",
            height: Int((values["adjust-cell-height"] ?? "").dropLast()) ?? 0, wrap: wrapLines)
    }
    var fontConfig: String {
        ghosttyConfig.components(separatedBy: "\n").filter {
            $0.hasPrefix("font-") || $0.hasPrefix("adjust-cell-height")
        }.joined(separator: "\n")
    }
    private var wrap: Bool?
    var wrapLines: Bool {
        get { wrap ?? true }
        set { wrap = newValue }
    }
    var fontSize = 0
    var terminalOptions: [String: String]?

    var inheritWindowDirectory: Bool { terminalOptions?["window-inherit-working-directory"] != "false" }

    var ghosttyConfig: String {
        let saved = terminalOptions ?? [:]
        var lines = TerminalConfig.defaults.map { key, value in
            let disabled = key == "copy-on-select" ? "none" : "false"
            return "\(key) = \(saved[key] == disabled ? disabled : value)"
        }
        if (9...32).contains(fontSize) { lines.append("font-size = \(fontSize)") }
        if let family = saved["font-family"], !family.isEmpty, family.utf8.count <= 256,
           !family.contains("\""), !family.contains("\\"),
           family.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil {
            for key in ["font-family", "font-family-bold", "font-family-italic", "font-family-bold-italic"] {
                lines.append("\(key) = \"\"")
            }
            lines.append("font-family = \"\(family)\"")
        }
        for option in TerminalOptions.options {
            guard let value = saved[option.key], !value.isEmpty,
                  option.choices.contains(where: { $0.value == value }) else { continue }
            lines.append("\(option.key) = \(value)")
            if option.key == "font-feature" { lines.append("font-feature = -calt") }
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }

    var inheritDirectory = true
    var confirmTerminal = true
    var showHints = true
    var sidebarVisible = true
    private var autoCollapseDesk: Bool?
    private var inlineDeskTab: Bool?
    var autoCollapseSingleVisibleTab: Bool {
        get { autoCollapseDesk ?? true }
        set { autoCollapseDesk = newValue }
    }
    var inlineSingleVisibleTab: Bool {
        get { inlineDeskTab ?? true }
        set { inlineDeskTab = newValue }
    }
    var useExternal = false
    private var graceful: Bool?
    private var forcePrompt: Bool?
    private var seconds: Int?
    var gracefulShutdown: Bool {
        get { graceful ?? true }
        set { graceful = newValue }
    }
    var askBeforeForce: Bool {
        get { forcePrompt ?? true }
        set { forcePrompt = newValue }
    }
    var shutdownSeconds: Int {
        get { min(30, max(1, seconds ?? 5)) }
        set { seconds = newValue }
    }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "generalPreferences"),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
}

struct GlassPreferences: Codable {
    enum ColorMode: String, Codable, CaseIterable { case system, light, dark }
    var colorMode: ColorMode = .dark
    var opacity = 20.0
    var transparency = 30.0
    var windowBlur = 24.0
    var blur = 0.0
    var tint = 0x292929
    var strength = 20.0
    var customTint = 0x292929

    static func color(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255,
                green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    var overlay: NSColor { Self.color(tint).withAlphaComponent(min(1, max(0, strength / 100))) }

    init() {}

    private enum CodingKeys: String, CodingKey { case colorMode, opacity, transparency, windowBlur, blur, tint, strength, customTint }

    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        colorMode = try saved.decodeIfPresent(ColorMode.self, forKey: .colorMode) ?? colorMode
        tint = try saved.decodeIfPresent(Int.self, forKey: .tint) ?? tint
        customTint = try saved.decodeIfPresent(Int.self, forKey: .customTint) ?? customTint
        strength = try saved.decodeIfPresent(Double.self, forKey: .strength) ?? strength
        opacity = try saved.decodeIfPresent(Double.self, forKey: .opacity) ?? opacity
        blur = try saved.decodeIfPresent(Double.self, forKey: .blur) ?? blur
        transparency = try saved.decodeIfPresent(Double.self, forKey: .transparency) ?? transparency
        windowBlur = try saved.decodeIfPresent(Double.self, forKey: .windowBlur) ?? windowBlur
    }
}

@MainActor
final class AppearanceSettings: NSObject, NSTextFieldDelegate {
    let window = AuxiliaryWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 680),
                          styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    private let stack = NSStackView()
    private let general = NSStackView()
    private let terminal = NSStackView()
    private let families = NSPopUpButton()
    private var terminalControls = [String: NSPopUpButton]()
    private let editor = NSStackView()
    private let editorOptions = NSStackView()
    var onShortcutChange: (([String:String]) -> Void)?
    private let shortcutGroup = NSPopUpButton()
    private var keyPages = [NSStackView]()
    private var keyFields: [(id: String, editor: Bool, field: NSTextField)] = []
    private let editorFormatting = NSStackView()
    private let formatterRules = NSTextView()
    private lazy var editorTabs = NSSegmentedControl(labels: [localized("Editing preferences"), localized("Formatting")],
        trackingMode: .selectOne, target: self, action: #selector(editorSection(_:)))
    private var editorControls = [String:NSControl]()
    private var editorValue = EditorPreferences()
    var onEditorChange: ((EditorPreferences) -> Void)?
    var onResetEditor: (() -> Void)?
    var onEditBindings: (() -> Void)?
    private let shortcuts = NSStackView()
    private let sections = NSSegmentedControl(labels: [localized("General"), localized("Appearance"), localized("Terminal"), localized("Shortcuts"), localized("Editor")],
                                               trackingMode: .selectOne, target: nil, action: nil)
    private let language = NSPopUpButton()
    var onLanguage: ((AppLanguage) -> Void)?
    var onEditSettings: (() -> Void)?
    var onEditConfig: (() -> Void)?
    var onRevealConfig: (() -> Void)?
    var onReloadConfig: (() -> Void)?
    private var terminalChecks: [NSButton] = []
    private let titles = NSPopUpButton()
    private let fonts = NSPopUpButton()
    private let timeout = NSPopUpButton()
    private static let durations = [3, 5, 10, 15, 30]
    private let flags: [(String, WritableKeyPath<GeneralPreferences, Bool>)] = [
        (localized("Start new tabs, desks and splits in the current folder"), \.inheritDirectory),
        (localized("Confirm before closing a terminal tab"), \.confirmTerminal),
        (localized("Show sidebar in new windows"), \.sidebarVisible),
        (localized("Show sidebar shortcuts when holding modifiers"), \.showHints),
        (localized("Auto-collapse desks with one always-visible tab"), \.autoCollapseSingleVisibleTab),
        (localized("Show the only always-visible tab inline in a collapsed desk"), \.inlineSingleVisibleTab),
        (localized("Open files externally on ⌘ Click (⇧⌘ Click opens inline)"), \.useExternal),
        (localized("Gracefully stop terminal jobs"), \.gracefulShutdown),
        (localized("Ask before force closing"), \.askBeforeForce)
    ]
    private var checks: [NSButton] = []
    private let noticeFlags: [(String, WritableKeyPath<NoticePreferences,Bool>)] = [
        ("System banners", \.banners), ("Sound", \.sound),
        ("Suppress focused Tab", \.suppressFocused), ("Hide titles", \.privateTitles)
    ]
    private var noticeChecks: [NSButton] = []
    private let terminalCLI = NSButton(checkboxWithTitle: localized("Allow CLI access to terminals"), target: nil, action: nil)
    private let saveOutput = NSButton(checkboxWithTitle: localized("Save and restore terminal output"), target: nil, action: nil)
    var onClearSavedOutput: ((@escaping @MainActor @Sendable (Result<Void, Error>) -> Void) -> Void)?
    private let noticeAccess = NSTextField(labelWithString:"")
    private var noticeQuery: Task<Void,Never>?
    private var preferences = GeneralPreferences()
    var onGeneral: ((GeneralPreferences) -> Void)?
    private let opacity = NSSlider()
    private let transparency = NSSlider()
    private let windowBlur = NSSlider()
    private let blur = NSSlider()
    private let remove = NSButton()
    private let presets = [(localized("Graphite"), 0x292929), (localized("Obsidian"), 0x17181A),
                           (localized("Midnight"), 0x101827), (localized("Forest"), 0x10201B)]
    private let preset = NSPopUpButton()
    private let well = NSColorWell()
    private let hex = NSTextField()
    private let strength = NSSlider()
    private var tint = 0x292929
    private let colorMode = NSPopUpButton()
    private var customTint = 0x292929
    private var priorStrength = 20.0
    private var values: [NSTextField] = []
    var onOpenCommands: (() -> Void)?
    var onChange: ((GlassPreferences) -> Void)?

    init(target: NSObject, choose: Selector, clear: Selector, importTheme: Selector, resetTheme: Selector) {
        super.init()
        WindowGlass.install(in:window)
        NotificationCenter.default.addObserver(self,selector:#selector(refreshShortcutHints),
                                               name:NomooShortcuts.changed,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(refreshNotificationAccess),
                                               name:NSWindow.didBecomeKeyNotification,object:window)
        window.title = localized("Settings")
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("NomooAppearance")
        guard let content = window.contentView else { return }
        sections.target = self
        sections.action = #selector(selectSection)
        sections.selectedSegment = 0
        sections.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sections)
        sections.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 16).isActive = true
        sections.centerXAnchor.constraint(equalTo: content.centerXAnchor).isActive = true
        for page in [stack, general, terminal, shortcuts, editor] {
            page.orientation = .vertical
            page.alignment = .leading
            page.spacing = 14
            page.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(page)
            NSLayoutConstraint.activate([
                page.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                page.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
                page.topAnchor.constraint(equalTo: sections.bottomAnchor, constant: 22)
            ])
        }
        selectSection()
        func row(_ views: [NSView]) {
            let group = NSStackView(views: views)
            group.spacing = 8
            stack.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        func heading(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            return label
        }
        func separator() {
            let line = NSBox()
            line.boxType = .separator
            stack.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        func slider(_ slider: NSSlider, _ name: String, max: Double) {
            let label = NSTextField(labelWithString: name)
            label.widthAnchor.constraint(equalToConstant: 125).isActive = true
            slider.setAccessibilityLabel(name)
            slider.maxValue = max
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(changed)
            let value = NSTextField(labelWithString: "")
            value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            value.alignment = .right
            value.widthAnchor.constraint(equalToConstant: 54).isActive = true
            values.append(value)
            row([label, slider, value])
        }
        colorMode.identifier = .init("colorMode")
        colorMode.setAccessibilityLabel(localized("Appearance"))
        colorMode.addItems(withTitles: [localized("Follow System"), localized("Light"), localized("Dark")])
        colorMode.target = self
        colorMode.action = #selector(changed)
        row([heading(localized("Window glass")), colorMode, NSButton(title: localized("Reset Glass"), target: self, action: #selector(reset))])
        slider(transparency, localized("Transparency"), max: 100)
        slider(windowBlur, localized("Window blur"), max: 64)
        separator()
        preset.identifier = .init("tintPreset")
        preset.addItems(withTitles: presets.map { $0.0 } + [localized("Clear"), localized("Custom")])
        preset.target = self
        preset.action = #selector(selectTint)
        preset.setAccessibilityLabel(localized("Tint preset"))
        well.target = self
        well.action = #selector(pickColor)
        well.isContinuous = true
        well.setAccessibilityLabel(localized("Tint color"))
        well.widthAnchor.constraint(equalToConstant: 44).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        hex.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        hex.widthAnchor.constraint(equalToConstant: 88).isActive = true
        hex.setAccessibilityLabel(localized("Tint HEX"))
        hex.delegate = self
        row([heading(localized("Tint")), preset, well, hex])
        slider(strength, localized("Tint strength"), max: 100)
        separator()
        remove.setButtonType(.momentaryPushIn)
        remove.title = localized("Remove")
        remove.bezelStyle = .rounded
        remove.target = target
        remove.action = clear
        row([heading(localized("Background image")), remove, NSButton(title: localized("Choose…"), target: target, action: choose)])
        slider(opacity, localized("Image opacity"), max: 100)
        slider(blur, localized("Image blur"), max: 48)
        separator()
        row([heading(localized("Terminal theme")), NSButton(title: localized("Restore"), target: target, action: resetTheme),
             NSButton(title: localized("Import…"), target: target, action: importTheme)])
        func pair(_ page: NSStackView, _ label: String, _ control: NSView) {
            control.setAccessibilityLabel(label)
            if page === terminal || page === stack {
                control.widthAnchor.constraint(equalToConstant: 196).isActive = true
                control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let line = NSStackView(views: [NSTextField(labelWithString: label), NSView(), control])
            page.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true
        }
        setupEditor()
        general.spacing = 4
        stack.spacing = 5
        language.identifier = NSUserInterfaceItemIdentifier("interfaceLanguage")
        language.addItems(withTitles: [localized("Follow System"), "English", "简体中文"])
        language.selectItem(at: AppLanguage.allCases.firstIndex(of: AppLanguage.current) ?? 0)
        language.target = self
        language.action = #selector(changeLanguage)
        pair(general, localized("Language"), language)
        general.addArrangedSubview(heading(localized("Terminal")))
        titles.addItems(withTitles: GeneralPreferences.TitleMode.allCases.map { localized($0.rawValue) })
        fonts.addItems(withTitles: [localized("Theme default")] + (9...32).map { "\($0) pt" })
        for popup in [titles, fonts] { popup.target = self; popup.action = #selector(changeGeneral) }
        pair(general, localized("Automatic titles"), titles)
        terminal.spacing = 4
        func terminalSection(_ name: String) {
            if let previous = terminal.arrangedSubviews.last { terminal.setCustomSpacing(11, after: previous) }
            terminal.addArrangedSubview(heading(name))
        }
        separator()
        row([heading(localized("Content font")), NSButton(title: localized("Restore"), target: self, action: #selector(resetFont))])
        families.addItem(withTitle: localized("Theme default"))
        families.setAccessibilityLabel(localized("Font family"))
        fonts.setAccessibilityLabel(localized("Font size"))
        families.target = self
        families.action = #selector(changeTerminal(_:))
        pair(stack, localized("Font family"), families)
        pair(stack, localized("Font size"), fonts)
        for option in TerminalOptions.options {
            if option.key == "cursor-style" { terminalSection(localized("Cursor")) }
            if option.key == "mouse-scroll-multiplier" { terminalSection(localized("Scrolling")) }
            let popup = NSPopUpButton()
            popup.identifier = NSUserInterfaceItemIdentifier(option.key)
            popup.addItems(withTitles: option.choices.map { localized($0.name) })
            popup.target = self
            popup.action = #selector(changeTerminal(_:))
            popup.setAccessibilityLabel(localized(option.title))
            terminalControls[option.key] = popup
            pair(GeneralPreferences.fontKeys.contains(option.key) ? stack : terminal, localized(option.title), popup)
        }
        terminalSection(localized("Input and windows"))
        for (index, label) in ["Use Option as Alt", "Start new windows in the current folder",
                               "Copy selected text to the clipboard"].enumerated() {
            let check = NSButton(checkboxWithTitle: localized(label), target: self, action: #selector(changeTerminal(_:)))
            check.identifier = NSUserInterfaceItemIdentifier(TerminalConfig.defaults[index].0)
            check.toolTip = TerminalConfig.defaults[index].0
            terminalChecks.append(check)
            terminal.addArrangedSubview(check)
        }
        let edit = NSButton(title: "ghostty.conf…", target: self, action: #selector(editConfig))
        edit.toolTip = TerminalConfig.displayPath("ghostty.conf")
        let reveal = NSButton(image: NSImage(systemSymbolName: "folder", accessibilityDescription: localized("Show Config in Finder"))!,
                              target: self, action: #selector(revealConfig))
        reveal.toolTip = localized("Show Config in Finder")
        let footer = NSStackView(views: [edit, reveal,
            reloadButton(), NSView(),
            NSButton(title: localized("Reset Terminal"), target: self, action: #selector(resetTerminal))])
        if let previous = terminal.arrangedSubviews.last { terminal.setCustomSpacing(12, after: previous) }
        terminal.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: terminal.widthAnchor).isActive = true
        for (title, flag) in flags {
            if flag == \GeneralPreferences.sidebarVisible { general.addArrangedSubview(heading(localized("Navigation"))) }
            if flag == \GeneralPreferences.useExternal { general.addArrangedSubview(heading(localized("Files"))) }
            if flag == \GeneralPreferences.gracefulShutdown {
                general.addArrangedSubview(NSButton(title: localized("Open Commands…"), target: self, action: #selector(configureCommands)))
                general.addArrangedSubview(heading(localized("Shutdown")))
            }
            let check = NSButton(checkboxWithTitle: title, target: self, action: #selector(changeGeneral))
            let autoCollapse = flag == \GeneralPreferences.autoCollapseSingleVisibleTab
            if autoCollapse || flag == \GeneralPreferences.inlineSingleVisibleTab {
                check.identifier = .init(autoCollapse ? "autoCollapseSingleVisibleTab" : "inlineSingleVisibleTab")
                check.toolTip = localized("Each Desk keeps its last focused tab, tabs with a status, and tabs with unread notifications visible.")
            }
            checks.append(check)
            general.addArrangedSubview(check)
        }
        timeout.identifier = .init("shutdownSeconds")
        syncTimeout(preferences.shutdownSeconds)
        timeout.target = self
        timeout.action = #selector(changeGeneral)
        pair(general, localized("Shutdown timeout"), timeout)
        noticeAccess.font = .systemFont(ofSize:12)
        noticeAccess.textColor = .secondaryLabelColor
        noticeAccess.identifier = .init("notificationAccess")
        noticeAccess.lineBreakMode = .byTruncatingTail
        let system = NSButton(title:localized("System Settings…"),target:self,action:#selector(openNotificationSettings))
        system.controlSize = .small
        system.toolTip = localized("Open Notifications in System Settings")
        system.setAccessibilityLabel(system.toolTip)
        let notices = NSStackView(views:[heading(localized("Notifications")),NSView(),noticeAccess,system])
        general.addArrangedSubview(notices)
        notices.widthAnchor.constraint(equalTo:general.widthAnchor).isActive = true
        for (name, _) in noticeFlags {
            noticeChecks.append(NSButton(checkboxWithTitle: localized(name), target:self, action:#selector(changeGeneral)))
        }
        for i in [0,2] {
            let row = NSStackView(views:[noticeChecks[i],noticeChecks[i+1]])
            noticeChecks[i].widthAnchor.constraint(equalToConstant:230).isActive = true
            general.addArrangedSubview(row)
        }
        general.addArrangedSubview(heading(localized("Privacy")))
        terminalCLI.identifier = .init("allowTerminalCLI")
        terminalCLI.toolTip = localized("Local programs running as you can read terminal output, send input and start commands with nomoo terminal.")
        saveOutput.identifier = .init("saveTerminalOutput")
        saveOutput.toolTip = localized("Save up to 1 MiB per terminal as plain text on this Mac when archiving a workspace or quitting. Turning this off keeps existing snapshots.")
        for check in [terminalCLI, saveOutput] {
            check.target = self
            check.action = #selector(changeGeneral)
        }
        general.addArrangedSubview(terminalCLI)
        let clear = NSButton(title: localized("Clear Saved Output…"), target: self, action: #selector(clearSavedOutput(_:)))
        clear.controlSize = .small
        let history = NSStackView(views: [saveOutput, NSView(), clear])
        general.addArrangedSubview(history)
        history.widthAnchor.constraint(equalTo: general.widthAnchor).isActive = true
        let privacy = NSTextField(wrappingLabelWithString: localized("With terminal CLI enabled, apps running as you can read output and run commands. Turning off output saving keeps existing snapshots. Shell history is separate."))
        privacy.font = .systemFont(ofSize: 11)
        privacy.textColor = .secondaryLabelColor
        general.addArrangedSubview(privacy)
        privacy.widthAnchor.constraint(equalTo: general.widthAnchor).isActive = true
        general.setCustomSpacing(8, after: privacy)

        let settingsButton = NSButton(title: "settings.jsonc…", target: self, action: #selector(editSettings))
        settingsButton.toolTip = TerminalConfig.displayPath("settings.jsonc")
        let actions = NSStackView(views: [settingsButton,
            reloadButton(), NSView(),
            NSButton(title: localized("Reset General"), target: self, action: #selector(resetGeneral))])
        general.addArrangedSubview(actions)
        actions.widthAnchor.constraint(equalTo: general.widthAnchor).isActive = true
    }

    @objc private func changeLanguage() {
        let index = language.indexOfSelectedItem
        guard AppLanguage.allCases.indices.contains(index) else { return }
        onLanguage?(AppLanguage.allCases[index])
    }

    // Query only when the settings UI needs it, including on return from System Settings.
    @objc private func refreshNotificationAccess() {
        guard sections.selectedSegment == 0, window.isKeyWindow,
              Bundle.main.bundleURL.pathExtension == "app" else { return }
        noticeQuery?.cancel()
        noticeQuery = Task { [weak self] in
            let value = await UNUserNotificationCenter.current().notificationSettings()
            guard !Task.isCancelled else { return }
            self?.showNotificationAccess(value.authorizationStatus, alerts:value.alertSetting)
        }
    }

    func showNotificationAccess(_ status:UNAuthorizationStatus, alerts:UNNotificationSetting) {
        let title: String
        switch status {
        case .denied: title = "Denied by macOS"
        case .authorized: title = alerts == .disabled ? "Alerts disabled" : "Allowed by macOS"
        case .provisional: title = "Quiet delivery"
        case .notDetermined: title = "Not requested"
        @unknown default: title = "Unknown"
        }
        noticeAccess.stringValue = localized(title)
        noticeAccess.toolTip = localized(status == .notDetermined
            ? "macOS asks for permission on the first eligible notification."
            : "In-app notifications work independently of macOS permission.")
    }

    @objc private func openNotificationSettings() {
        let path = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        if let id = Bundle.main.bundleIdentifier, let url = URL(string:path + "?id=" + id),
           NSWorkspace.shared.open(url) { return }
        if let url = URL(string:path) { NSWorkspace.shared.open(url) }
    }

    func showShortcuts() {
        sections.selectedSegment = 3
        selectSection()
        window.makeFirstResponder(shortcutGroup)
    }

    @objc private func selectSection() {
        refreshNotificationAccess()
        if sections.selectedSegment == 1 { loadFonts() }
        for (index, page) in [general, stack, terminal, shortcuts, editor].enumerated() {
            page.isHidden = sections.selectedSegment != index
        }
    }

    private func syncTimeout(_ seconds: Int) {
        // Keep valid file-only durations when changing unrelated controls.
        let values = Self.durations.contains(seconds) ? Self.durations : (Self.durations + [seconds]).sorted()
        if timeout.itemArray.map(\.tag) != values {
            timeout.removeAllItems()
            for value in values {
                timeout.addItem(withTitle: localized("%d seconds", value))
                timeout.lastItem?.tag = value
            }
        }
        timeout.selectItem(withTag: seconds)
    }

    func syncGeneral(_ value: GeneralPreferences) {
        preferences = value
        language.selectItem(at: AppLanguage.allCases.firstIndex(of: AppLanguage.current) ?? 0)
        for (i,check) in noticeChecks.enumerated() { check.state = value.notifications[keyPath:noticeFlags[i].1] ? .on : .off }
        syncTerminal()
        terminalCLI.state = value.privacy.allowTerminalCLI ? .on : .off
        saveOutput.state = value.privacy.saveTerminalOutput ? .on : .off
        syncTimeout(value.shutdownSeconds)
        titles.selectItem(withTitle: localized(value.titleMode.rawValue))
        fonts.selectItem(at: (9...32).contains(value.fontSize) ? value.fontSize - 8 : 0)
        for (index, check) in checks.enumerated() {
            check.state = value[keyPath: flags[index].1] ? .on : .off
        }
    }

    @objc private func clearSavedOutput(_ sender: NSButton) {
        guard sender.isEnabled, let clear = onClearSavedOutput else { return }
        let alert = NomooAlert()
        alert.messageText = localized("Clear saved terminal output?")
        alert.informativeText = localized("This removes saved output for open and archived workspaces. Live terminals and shell command history are unaffected. If enabled, output can be saved again when archiving or quitting.")
        alert.addCancelButton("Cancel")
        alert.addButton(withTitle: localized("Clear Saved Output")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak sender] response in
            guard let sender, response == .alertSecondButtonReturn else { return }
            sender.isEnabled = false
            clear { [weak sender] result in
                sender?.isEnabled = true
                guard case .failure(let error) = result,
                      let owner = sender?.window?.isVisible == true ? sender?.window : NSApp.mainWindow else { return }
                NomooAlert.reporting(error).beginSheetModal(for: owner)
            }
        }
    }

    @objc private func changeGeneral() {
        preferences.privacy.allowTerminalCLI = terminalCLI.state == .on
        preferences.privacy.saveTerminalOutput = saveOutput.state == .on
        for (i,check) in noticeChecks.enumerated() { preferences.notifications[keyPath:noticeFlags[i].1] = check.state == .on }
        preferences.shutdownSeconds = timeout.selectedTag()
        preferences.titleMode = GeneralPreferences.TitleMode.allCases[titles.indexOfSelectedItem]
        preferences.fontSize = fonts.indexOfSelectedItem == 0 ? 0 : fonts.indexOfSelectedItem + 8
        for (index, check) in checks.enumerated() {
            preferences[keyPath: flags[index].1] = check.state == .on
        }
        onGeneral?(preferences)
    }

    private func loadFonts() {
        guard families.numberOfItems == 1 else { return }
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        let installed = Set(names.compactMap { NSFont(name: $0, size: 13)?.familyName })
        families.addItems(withTitles: installed.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        syncTerminal()
    }

    private func syncTerminal() {
        let saved = preferences.terminalOptions ?? [:]
        for (check, entry) in zip(terminalChecks, TerminalConfig.defaults) {
            let value = saved[entry.0] ?? entry.1
            check.allowsMixedState = ![entry.1, "false", "none"].contains(value)
            check.state = check.allowsMixedState ? .mixed : (value == entry.1 ? .on : .off)
        }
        families.selectItem(at: 0)
        if let family = saved["font-family"] { families.selectItem(withTitle: family) }
        for option in TerminalOptions.options {
            let index = option.choices.firstIndex { $0.value == saved[option.key] } ?? 0
            terminalControls[option.key]?.selectItem(at: index)
        }
    }

    @objc private func editConfig() { onEditConfig?() }
    @objc private func revealConfig() { onRevealConfig?() }
    private var reloadButtons: [NSButton] = []

    private func reloadButton() -> NSButton {
        let button = NSButton(title:localized("Reload Config"), target:self, action:#selector(reloadConfig))
        reloadButtons.append(button)
        button.toolTip = NomooShortcuts.tooltip(button.title, "reloadSettings")
        return button
    }

    @objc private func refreshShortcutHints() {
        for button in reloadButtons {
            button.toolTip = NomooShortcuts.tooltip(button.title, "reloadSettings")
        }
    }

    @objc private func reloadConfig() { onReloadConfig?() }

    @objc private func changeTerminal(_ sender: NSControl) {
        var values = preferences.terminalOptions ?? [:]
        if sender === families {
            values["font-family"] = families.indexOfSelectedItem > 0 ? families.titleOfSelectedItem : nil
        } else if let key = sender.identifier?.rawValue {
            if let popup = sender as? NSPopUpButton, let option = TerminalOptions.options.first(where: { $0.key == key }) {
                let index = popup.indexOfSelectedItem
                values[key] = index > 0 ? option.choices[index].value : nil
            } else if let check = sender as? NSButton {
                check.allowsMixedState = false
                values[key] = check.state == .on ? nil : (key == "copy-on-select" ? "none" : "false")
            }
        }
        preferences.terminalOptions = values.isEmpty ? nil : values
        onGeneral?(preferences)
    }

    private func setupEditor() {
        editor.spacing = 12
        editorTabs.selectedSegment = 0
        editor.addArrangedSubview(editorTabs)
        for group in [editorOptions,editorFormatting] {
            group.orientation = .vertical
            group.alignment = .leading
            group.spacing = 8
            editor.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo:editor.widthAnchor).isActive = true
        }
        editorFormatting.isHidden = true
        let formatHint = NSTextField(wrappingLabelWithString:localized("Built in for JSON, HTML, CSS, SCSS and Less."))
        let commandsHint = NSTextField(wrappingLabelWithString:localized("One command per line. Commands override built-ins. Use trusted tools that read stdin and write stdout. {target} is the file path."))
        let examples = NSTextField(labelWithString:"go = gofmt\njs,ts = prettier --stdin-filepath {target}\npy = ruff format -")
        examples.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        examples.textColor = .secondaryLabelColor
        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        formatterRules.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.055).cgColor
        scroll.layer?.cornerRadius = 8
        scroll.hasVerticalScroller = true
        scroll.heightAnchor.constraint(equalToConstant:200).isActive = true
        formatterRules.isRichText = false
        formatterRules.isAutomaticQuoteSubstitutionEnabled = false
        formatterRules.isAutomaticDashSubstitutionEnabled = false
        formatterRules.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        formatterRules.textContainerInset = NSSize(width:6,height:6)
        formatterRules.autoresizingMask = [.width]
        formatterRules.setAccessibilityLabel(localized("External formatters"))
        scroll.documentView = formatterRules
        for view in [formatHint,commandsHint,examples,scroll] as [NSView] {
            editorFormatting.addArrangedSubview(view)
            view.widthAnchor.constraint(equalToConstant:420).isActive = true
        }
        editorFormatting.addArrangedSubview(NSButton(title:localized("Save formatting commands"),target:self,action:#selector(saveFormatters)))
        func row(_ stack: NSStackView, _ name: String, _ control: NSControl) {
            control.setAccessibilityLabel(localized(name))
            let line = NSStackView(views:[NSTextField(labelWithString:localized(name)),NSView(),control])
            stack.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
            control.widthAnchor.constraint(equalToConstant:188).isActive = true
        }
        func popup(_ key:String, _ name:String, _ values:[String], _ labels:[String]) {
            let menu = NSPopUpButton()
            menu.addItems(withTitles:labels.map { localized($0) })
            for (item,value) in zip(menu.itemArray,values) { item.representedObject = value }
            menu.target = self
            menu.action = #selector(changeEditor(_:))
            menu.identifier = .init(key)
            editorControls[key] = menu
            row(editorOptions,name,menu)
        }
        popup("editor.tabSize","Tab width",(1...16).map(String.init),(1...16).map(String.init))
        popup("editor.wordWrap","Word wrap",["","on","off","bounded","wordWrapColumn"],
              ["Default","On","Off","Window or column","At column"])
        popup("editor.lineNumbers","Line numbers",["on","off","relative","interval"],["On","Off","Relative","Every tenth line"])
        popup("editor.renderWhitespace","Show whitespace",["none","selection","boundary","all"],
              ["Never","Selection","Boundaries","Always"])
        for (key,title) in [("editor.autoClosingBrackets","Auto-close brackets"),("editor.autoClosingQuotes","Auto-close quotes")] {
            popup(key,title,["languageDefined","always","beforeWhitespace","never"],
                  ["By language","Always","Before whitespace","Never"])
        }
        for (key,title) in [("editor.insertSpaces","Insert spaces for Tab"),
                            ("editor.detectIndentation","Detect indentation from file"),
                            ("editor.folding","Code folding"),
                            ("editor.smoothScrolling","Smooth scrolling"),
                            ("editor.scrollBeyondLastLine","Scroll beyond last line"),
                            ("editor.dragAndDrop","Drag and drop text"),
                            ("editor.copyWithSyntaxHighlighting","Copy with syntax highlighting")] {
            let button = NSButton(checkboxWithTitle:localized(title),target:self,action:#selector(changeEditor(_:)))
            button.identifier = .init(key)
            editorOptions.addArrangedSubview(button)
            editorControls[key] = button
        }
        shortcuts.spacing = 10
        shortcutGroup.target = self
        shortcutGroup.action = #selector(selectKeyPage)
        shortcuts.addArrangedSubview(shortcutGroup)
        let hint = NSTextField(wrappingLabelWithString:localized("Use ctrl+alt+d or cmd+k cmd+c (editor only). Clear to unbind or restore the editor default."))
        hint.font = .systemFont(ofSize:12)
        hint.textColor = .secondaryLabelColor
        hint.widthAnchor.constraint(equalToConstant:420).isActive = true
        shortcuts.addArrangedSubview(hint)
        let editorGroups = EditorPreferences.editorGroups
        let labels = EditorPreferences.commandTitles
        func page(_ title:String, _ ids:[String], editor: Bool = false) {
            shortcutGroup.addItem(withTitle:localized(title))
            let group = NSStackView()
            group.orientation = .vertical
            group.spacing = 7
            shortcuts.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo:shortcuts.widthAnchor).isActive = true
            keyPages.append(group)
            for id in ids {
                let field = NSTextField()
                field.placeholderString = editor ? localized("Default") : localized("Unassigned")
                field.font = .monospacedSystemFont(ofSize:12,weight:.regular)
                field.identifier = .init(editor && NomooShortcuts.defaults[id] != nil ? "editor." + id : id)
                field.target = self
                field.action = #selector(changeShortcut(_:))
                field.cell?.sendsActionOnEndEditing = true
                keyFields.append((id, editor, field))
                let title = id == "quickFile" ? "Quick Open File (alternate)" : NomooShortcuts.titles[id] ?? labels[id] ?? id.replacingOccurrences(of:"editor.action.",with:"")
                row(group,title,field)
            }
        }
        for (title,actions) in NomooShortcuts.groups { page(title, actions.map { $0.0 }) }
        for (title,items) in editorGroups { page(title,items.map { $0.0 }, editor: true) }
        shortcutGroup.selectItem(at:0)
        selectKeyPage()
        let files = NSStackView(views:[
            NSButton(title:"keybindings.jsonc…",target:self,action:#selector(editBindings)),
            reloadButton()])
        shortcuts.addArrangedSubview(files)
        let actions = NSStackView(views:[
            NSButton(title:"settings.jsonc…",target:self,action:#selector(editSettings)),
            reloadButton(),
            NSView(), NSButton(title:localized("Reset Editor…"),target:self,action:#selector(resetEditor))])
        editor.addArrangedSubview(actions)
        actions.widthAnchor.constraint(equalTo:editor.widthAnchor).isActive = true
    }

    @objc private func selectKeyPage() {
        for (index,group) in keyPages.enumerated() { group.isHidden = index != shortcutGroup.indexOfSelectedItem }
    }

    @objc private func changeShortcut(_ field:NSTextField) {
        guard let entry = keyFields.first(where: { $0.field === field }) else { return }
        let id = entry.id
        let keys = NomooShortcuts.current
        var next = editorValue
        if !entry.editor, let old = keys[id] {
            guard old != field.stringValue else { return }
            if let valid = NomooShortcuts.assigning(field.stringValue, to:id, keys:keys, editor:next) {
                field.stringValue = valid[id] ?? ""
                onShortcutChange?(valid)
                return
            }
            field.stringValue = old
        } else {
            let old = next.bindings.last { $0["command"] == id }?["key"] ?? ""
            guard old != field.stringValue else { return }
            if next.assign(field.stringValue,to:id) { onEditorChange?(next); return }
            field.stringValue = old
        }
        let alert = NomooAlert()
        alert.messageText = localized("Shortcut invalid, reserved or already assigned")
        alert.beginSheetModal(for:window)
    }

    @objc private func editorSection(_ tabs:NSSegmentedControl) {
        editorOptions.isHidden = tabs.selectedSegment != 0
        editorFormatting.isHidden = tabs.selectedSegment != 1
    }

    @objc private func saveFormatters() {
        var next = editorValue
        do {
            let lines = formatterRules.string.components(separatedBy:.newlines)
            try next.setFormatters(formatterRules.string.isEmpty ? [] : lines)
            onEditorChange?(next)
        } catch OpenCommands.Invalid.rule(let line) {
            let alert = NomooAlert()
            alert.messageText = localized("Invalid or duplicate rule on line %d",line)
            alert.beginSheetModal(for:window)
        } catch { NomooAlert.reporting(error).runModal() }
    }

    private var hasFormatterDraft: Bool {
        formatterRules.string != editorValue.formatterCommands.joined(separator:"\n")
    }

    var hasPendingEditorInput: Bool {
        window.isVisible && (window.firstResponder is NSTextView || hasFormatterDraft)
    }

    func finishEditingForReload() -> Bool {
        guard window.attachedSheet == nil else { return false }
        if (window.firstResponder as? NSTextView)?.isFieldEditor == true {
            guard window.makeFirstResponder(nil) else { return false }
        }
        return window.attachedSheet == nil
    }

    func restorePage(from previous: AppearanceSettings) {
        sections.selectedSegment = previous.sections.selectedSegment
        selectSection()
        shortcutGroup.selectItem(at: previous.shortcutGroup.indexOfSelectedItem)
        selectKeyPage()
        editorTabs.selectedSegment = previous.editorTabs.selectedSegment
        editorSection(editorTabs)
        if previous.hasFormatterDraft { formatterRules.string = previous.formatterRules.string }
    }

    func syncEditor(_ value:EditorPreferences, reset: Bool = false) {
        let text = value.formatterCommands.joined(separator:"\n")
        if (reset || !hasFormatterDraft) && formatterRules.string != text {
            formatterRules.string = text
        }
        editorValue = value
        let overrides = value.bindings.reduce(into: [String:String]()) { keys, binding in
            if let id = binding["command"] { keys[id] = binding["key"] }
        }
        for (id,editor,field) in keyFields {
            field.stringValue = (editor ? overrides[id] : NomooShortcuts.current[id]) ?? ""
            let keys = NomooShortcuts.display(field.stringValue)
            field.toolTip = keys.isEmpty ? field.placeholderString : keys
        }
        for (key,control) in editorControls {
            let option = value.settings[key]
            if let popup = control as? NSPopUpButton {
                let choice = option.map { String(describing:$0) } ?? ""
                popup.selectItem(at:popup.itemArray.firstIndex { $0.representedObject as? String == choice } ?? 0)
            } else if let check = control as? NSButton {
                check.state = option as? Bool == true ? .on : .off
            }
        }
    }

    @objc private func changeEditor(_ sender:NSControl) {
        guard let key = sender.identifier?.rawValue else { return }
        var next = editorValue
        if let popup = sender as? NSPopUpButton, let value = popup.selectedItem?.representedObject as? String {
            if key == "editor.tabSize" { next.settings[key] = Int(value) }
            else { next.settings[key] = value.isEmpty ? nil : value }
        } else if let button = sender as? NSButton {
            next.settings[key] = button.state == .on
        }
        onEditorChange?(next)
    }

    @objc private func editBindings() { onEditBindings?() }
    @objc private func resetEditor() {
        let alert = NomooAlert()
        alert.messageText = localized("Reset editor settings?")
        alert.informativeText = localized("This resets editing preferences and removes custom editor shortcuts and external formatting commands, including unsaved changes.")
        alert.addCancelButton("Cancel")
        alert.addButton(withTitle:localized("Reset")).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            self?.onResetEditor?()
        }
    }

    @objc private func editSettings() { onEditSettings?() }
    @objc func resetFont() {
        preferences.fontSize = 0
        preferences.terminalOptions = preferences.terminalOptions?.filter { !GeneralPreferences.fontKeys.contains($0.key) }
        syncGeneral(preferences)
        onGeneral?(preferences)
    }

    @objc private func resetTerminal() {
        preferences.terminalOptions = preferences.terminalOptions?.filter { GeneralPreferences.fontKeys.contains($0.key) }
        syncGeneral(preferences)
        onGeneral?(preferences)
    }

    @objc private func resetGeneral() {
        var defaults = GeneralPreferences()
        defaults.privacy = preferences.privacy
        defaults.wrapLines = preferences.wrapLines
        defaults.fontSize = preferences.fontSize
        defaults.terminalOptions = preferences.terminalOptions
        syncGeneral(defaults)
        onGeneral?(preferences)
    }

    @objc private func configureCommands() { onOpenCommands?() }

    func sync(_ preferences: GlassPreferences, hasImage: Bool) {
        colorMode.selectItem(at: GlassPreferences.ColorMode.allCases.firstIndex(of: preferences.colorMode)!)
        tint = preferences.tint
        customTint = preferences.customTint
        strength.doubleValue = preferences.strength
        refreshTint()
        transparency.doubleValue = preferences.transparency
        windowBlur.doubleValue = preferences.windowBlur
        opacity.doubleValue = preferences.opacity
        blur.doubleValue = preferences.blur
        remove.isEnabled = hasImage
        opacity.isEnabled = hasImage
        blur.isEnabled = hasImage
        updateLabels()
    }

    private func updatePreset() {
        if strength.doubleValue > 0 { priorStrength = strength.doubleValue }
        let name = presets.first { $0.1 == tint }?.0 ?? localized("Custom")
        preset.selectItem(withTitle: strength.doubleValue == 0 ? localized("Clear") : name)
    }

    private func refreshTint() {
        updatePreset()
        well.color = GlassPreferences.color(tint)
        hex.stringValue = String(format: "#%06X", tint)
        hex.textColor = .labelColor
    }

    @objc private func selectTint() {
        let index = preset.indexOfSelectedItem
        if index == presets.count {
            strength.doubleValue = 0
        } else {
            tint = presets.indices.contains(index) ? presets[index].1 : customTint
            if strength.doubleValue == 0 { strength.doubleValue = priorStrength }
        }
        refreshTint()
        changed()
        if index == presets.count + 1 {
            preset.selectItem(withTitle: localized("Custom"))
            window.makeFirstResponder(hex)
        }
    }

    private func applyCustom(_ rgb: Int) {
        tint = rgb
        customTint = rgb
        if strength.doubleValue == 0 { strength.doubleValue = priorStrength }
        changed()
    }

    @objc private func pickColor() {
        guard let color = well.color.usingColorSpace(.sRGB) else { return }
        func byte(_ component: CGFloat) -> Int { Int((component * 255).rounded()) }
        applyCustom(byte(color.redComponent) << 16 | byte(color.greenComponent) << 8 | byte(color.blueComponent))
        hex.stringValue = String(format: "#%06X", tint)
        hex.textColor = .labelColor
    }

    func controlTextDidChange(_ notification: Notification) {
        let text = hex.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = text.hasPrefix("#") ? text.dropFirst() : text[...]
        guard digits.count == 6, digits.allSatisfy({ $0.isHexDigit }), let rgb = Int(digits, radix: 16) else {
            hex.textColor = .systemRed
            return
        }
        hex.textColor = .labelColor
        well.color = GlassPreferences.color(rgb)
        applyCustom(rgb)
    }

    func controlTextDidEndEditing(_ notification: Notification) { refreshTint() }

    private func updateLabels() {
        values[0].stringValue = "\(transparency.integerValue)%"
        values[1].stringValue = "\(windowBlur.integerValue)"
        values[2].stringValue = "\(strength.integerValue)%"
        values[3].stringValue = "\(opacity.integerValue)%"
        values[4].stringValue = "\(blur.integerValue) pt"
    }

    private var selectedMode: GlassPreferences.ColorMode {
        let index = colorMode.indexOfSelectedItem
        let modes = GlassPreferences.ColorMode.allCases
        return modes.indices.contains(index) ? modes[index] : .dark
    }

    @objc private func changed() {
        updateLabels()
        updatePreset()
        var preferences = GlassPreferences()
        preferences.colorMode = selectedMode
        preferences.tint = tint
        preferences.customTint = customTint
        preferences.strength = strength.doubleValue
        preferences.transparency = transparency.doubleValue
        preferences.windowBlur = Double(windowBlur.integerValue)
        preferences.opacity = opacity.doubleValue
        preferences.blur = blur.doubleValue
        onChange?(preferences)
    }

    @objc private func reset() {
        var reset = GlassPreferences()
        reset.colorMode = selectedMode
        sync(reset, hasImage: remove.isEnabled)
        changed()
    }
}
