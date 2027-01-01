import AppKit

/// All fields copied to the pasteboard come from the build or the OS version.
/// Do not include the application path, environment, config, sessions or URLs.
struct ApplicationInfo {
    let version: String
    let build: String
    let channel: String
    let ghostty: String
    let project: URL?

    init(_ info: [String: Any] = Bundle.main.infoDictionary ?? [:]) {
        func field(_ key: String) -> String {
            guard let value = info[key] as? String, !value.isEmpty,
                  value.count <= 80, value.allSatisfy({ $0.isLetter || $0.isNumber || ".-_+".contains($0) })
            else { return "—" }
            return value
        }
        version = field("CFBundleShortVersionString")
        build = field("CFBundleVersion")
        channel = field("NomooBuildChannel")
        ghostty = field("NomooGhosttyVersion")
        if let text = info["NomooProjectURL"] as? String, let url = URL(string: text),
           url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil,
           url.query == nil, url.fragment == nil {
            project = url
        } else { project = nil }
    }

    func link(for action: String) -> URL? {
        guard let project, project.host?.lowercased() == "github.com",
              project.pathComponents.count == 3 else { return project }
        switch action {
        case "feedback": return project.appendingPathComponent("issues/new/choose")
        case "manualUpdate": return project.appendingPathComponent("releases")
        default: return project
        }
    }

    var diagnostics: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return """
        Nomoo \(version) (\(build)) · \(channel)
        Ghostty \(ghostty)
        macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion) · \(arch)
        """
    }
}

@MainActor
final class ApplicationHelp: AuxiliaryWindow {
    enum Page { case about, guide }
    let page: Page
    private let info: ApplicationInfo
    private let performAction: (String) -> Void
    private let body = NSStackView()
    private let actions = NSStackView()
    private let guide = NSTextView()

    init(page: Page, info: ApplicationInfo, useExternal: Bool, action: @escaping (String) -> Void) {
        self.page = page
        self.info = info
        self.performAction = action
        let size = page == .about ? NSSize(width: 424, height: 346) : NSSize(width: 556, height: 486)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        isExcludedFromWindowsMenu = true
        WindowGlass.install(in: self)
        guard let content = contentView else { return }
        body.orientation = .vertical
        body.alignment = .centerX
        body.spacing = 10
        body.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(body)
        let safe = content.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            body.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            body.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            body.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -40)
        ])
        if page == .about {
            let icon = NSImageView(image: NSApp.applicationIconImage)
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.widthAnchor.constraint(equalToConstant: 90).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 90).isActive = true
            body.addArrangedSubview(icon)
            func label(_ text: String, heading: Bool = false) {
                let field = NSTextField(labelWithString: text)
                field.font = .systemFont(ofSize: heading ? 22 : 12, weight: heading ? .semibold : .regular)
                field.textColor = heading ? .labelColor : .secondaryLabelColor
                field.isSelectable = true
                body.addArrangedSubview(field)
            }
            label("Nomoo", heading: true)
            label("\(info.version) (\(info.build)) · \(info.channel)")
            label("Ghostty \(info.ghostty) · MIT © Nomoo contributors")
        } else {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            guide.drawsBackground = false
            guide.isEditable = false
            guide.isVerticallyResizable = true
            guide.autoresizingMask = .width
            guide.textContainer?.widthTracksTextView = true
            scroll.documentView = guide
            body.addArrangedSubview(scroll)
            scroll.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
            body.heightAnchor.constraint(equalTo: safe.heightAnchor, constant: -30).isActive = true
        }
        actions.orientation = .horizontal
        actions.spacing = 8
        body.addArrangedSubview(actions)
        refresh(useExternal: useExternal)
        center()
    }

    func refresh(useExternal: Bool) {
        title = localized(page == .about ? "About Nomoo" : "Nomoo User Guide")
        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let ids = page == .about ? ["copyDiagnostics", "manualUpdate"] : ["shortcutSettings", "openConfigFolder"]
        for id in ids {
            guard let title = NomooShortcuts.titles[id] else { continue }
            let button = NSButton(title: localized(title), target: self, action: #selector(invoke(_:)))
            button.identifier = .init(id)
            button.toolTip = NomooShortcuts.tooltip(button.title, id)
            actions.addArrangedSubview(button)
        }
        guard page == .guide else { return }
        let text = NSMutableAttributedString()
        func section(_ title: String, _ description: String, _ commands: [String]) {
            let keys = commands.compactMap { id -> String? in
                guard let title = NomooShortcuts.titles[id], let key = NomooShortcuts.current[id], !key.isEmpty else { return nil }
                return localized(title) + "  " + NomooShortcuts.display(key)
            }
            text.append(NSAttributedString(string: localized(title) + "\n",
                attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor]))
            text.append(NSAttributedString(string: localized(description) + "\n",
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
            text.append(NSAttributedString(string: keys.joined(separator: "     ") + "\n\n",
                attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        section("Workspaces and Desks", "Each Desk keeps its tabs and splits. Click a Workspace or Desk to select it. Double-click to also expand or collapse it. The arrow keeps your current selection.", ["chooseWorkspace", "newDesk"])
        section("Tabs and splits", "Drag a tab to a pane edge to split, to the center to join, or to a Desk in the sidebar to move it. In Files or Activity, choose Open in Tab to keep the tool beside a terminal.", ["newTab", "splitRight", "splitDown"])
        section("Find in the terminal", "Search the active terminal’s output. Press Esc to return to the prompt.", ["find", "findNext", "findPrevious"])
        let fileHint = useExternal
            ? "Command-click a path to open it in the external app. Add Shift to open it in Nomoo. In Files, select to see details and press Return to open."
            : "Command-click a path to open it in Nomoo. Add Shift for the external app. In Files, select to see details and press Return to open."
        section("Open files and links", fileHint, ["quickFileKey", "showFiles"])
        section("CLI and notifications", "Run nomoo . to open the current folder or nomoo README.md:12 to open a file at line 12. Run nomoo help notify for notification commands. Open Activity to review messages.", ["showActivity", "jumpToUnread"])
        section("Local privacy", "By default, programs under your macOS account can read and control terminals via the CLI. Nomoo saves recent output as plain text on archive or quit. In Settings → General → Privacy, turn off either feature or clear saved output. Shell command history is separate.", ["showSettings"])
        section("Close and restore", "Closing a terminal tab ends its session. Close the whole Workspace to archive it. Its terminals keep running while the original window stays open. After quitting Nomoo, restored tabs start fresh shells.", ["closeWorkspace", "showHistory"])
        guide.textStorage?.setAttributedString(text)
    }

    @objc private func invoke(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue { performAction(id) }
    }
}

@MainActor
final class ApplicationHelpController: NSObject, NSWindowDelegate {
    static let commands: Set<String> = [
        "about", "userGuide", "copyDiagnostics", "openConfigFolder", "manualUpdate", "feedback", "projectPage"
    ]
    private let info = ApplicationInfo()
    private(set) var window: ApplicationHelp?

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === window { window = nil }
    }

    func perform(_ id: String, directory: URL, useExternal: Bool, shortcuts: @escaping () -> Void) {
        switch id {
        case "about", "userGuide":
            let page: ApplicationHelp.Page = id == "about" ? .about : .guide
            let source = NSApp.keyWindow
            if window?.page != page {
                let replacement = ApplicationHelp(page: page, info: info, useExternal: useExternal) { [weak self] action in
                    if action == "shortcutSettings" { shortcuts() }
                    else { self?.perform(action, directory: directory, useExternal: useExternal, shortcuts: shortcuts) }
                }
                replacement.delegate = self
                if let previous = window {
                    replacement.replace(previous)
                    previous.closeWithoutRestoringFocus()
                }
                window = replacement
            }
            window?.present(from: source)
        case "copyDiagnostics":
            let board = NSPasteboard.general
            board.clearContents()
            if !board.setString(info.diagnostics, forType: .string) { NSSound.beep() }
        case "openConfigFolder":
            if !NSWorkspace.shared.open(directory) { NSSound.beep() }
        default:
            let link = info.link(for: id)
            if let link, id == "projectPage" {
                if !NSWorkspace.shared.open(link) { NSSound.beep() }
                return
            }
            let alert = NomooAlert()
            alert.messageText = localized(NomooShortcuts.titles[id] ?? "Nomoo")
            var instructions = [String]()
            if id == "manualUpdate" {
                instructions.append(localized("Installed version %@ (%@). Compare it with the latest release and install updates manually.", info.version, info.build))
            } else if id == "feedback" {
                instructions.append(localized("Include the steps to reproduce and what you expected. Copy Diagnostics includes only build and system versions and CPU architecture. Nothing is sent automatically."))
            }
            if link == nil {
                instructions.append(localized("This build has no project link. Contact the person who supplied it for updates or feedback."))
            }
            alert.informativeText = instructions.joined(separator: "\n\n")
            if link != nil {
                alert.addButton(withTitle: localized(id == "manualUpdate" ? "View Releases" : "Open Feedback Page"))
                alert.addCancelButton("Cancel")
            } else {
                alert.addButton(withTitle: localized("OK"))
            }
            let open = { (result: NSApplication.ModalResponse) in
                if result == .alertFirstButtonReturn, let link, !NSWorkspace.shared.open(link) { NSSound.beep() }
            }
            if let owner = NSApp.keyWindow { alert.beginSheetModal(for: owner, completionHandler: open) }
            else { open(alert.runModal()) }
        }
    }
}
