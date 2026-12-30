import AppKit
import UniformTypeIdentifiers

enum ExternalFileOpen {
    static func address(file: URL, line: Int?, bundleID: String?) -> URL {
        let scheme: String
        switch bundleID {
        case "com.microsoft.VSCode": scheme = "vscode"
        case "com.microsoft.VSCodeInsiders": scheme = "vscode-insiders"
        default: return file
        }
        guard let line, line > 0 else { return file }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "file"
        components.path = file.path + ":\(line):1"
        return components.url ?? file
    }

    @MainActor
    static func send(file: URL, line: Int?, to application: URL) async throws {
        let url = address(file: file, line: line, bundleID: Bundle(url: application)?.bundleIdentifier)
        let configuration = NSWorkspace.OpenConfiguration()
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration)
    }
}

extension ExternalFileOpen {
    fileprivate static let preferenceChanged = Notification.Name("NomooOpenWithChanged")
    // A selection can spend time waiting on an editor or Launch Services.
    // The callback owns its token, so cancelling a save leaves no pending work.
    @MainActor private static let choices = NSMapTable<NSString, NSObject>.strongToWeakObjects()

    @MainActor static func beginChoice(_ app: URL, for file: URL, defaults: UserDefaults = .standard)
        -> @MainActor () -> Void {
        let name = key(file) as NSString
        let token = NSObject()
        choices.setObject(token, forKey: name)
        return {
            guard choices.object(forKey: name) === token else { return }
            remember(app, for: file, defaults: defaults)
        }
    }

    fileprivate static func key(_ file: URL) -> String {
        let ext = file.pathExtension.lowercased()
        return "openWith." + (ext.isEmpty ? "name." + file.lastPathComponent : "ext." + ext)
    }

    @MainActor static var savedApps: [String: String]? {
        didSet {
            // A settings reload can change the preference without opening the picker.
            guard oldValue != savedApps else { return }
            guard let oldValue, let savedApps else {
                choices.removeAllObjects()
                NotificationCenter.default.post(name: preferenceChanged, object: nil)
                return
            }
            for key in Set(oldValue.keys).union(savedApps.keys) where oldValue[key] != savedApps[key] {
                choices.removeObject(forKey: key as NSString)
                NotificationCenter.default.post(name: preferenceChanged, object: key)
            }
        }
    }
    @MainActor static var saveApps: (([String: String]) -> Bool)?

    @MainActor static func remember(_ app: URL?, for file: URL, defaults: UserDefaults = .standard) {
        choices.removeObject(forKey: key(file) as NSString)
        if defaults === UserDefaults.standard, var apps = savedApps {
            apps[key(file)] = app?.path
            guard saveApps?(apps) == true else { return }
            savedApps = apps
            return
        } else if let app {
            defaults.set(app.path, forKey: key(file))
        } else {
            defaults.removeObject(forKey: key(file))
        }
        if defaults === UserDefaults.standard {
            NotificationCenter.default.post(name: preferenceChanged, object: key(file))
        }
    }

    @MainActor fileprivate static func preferredPath(for file: URL, defaults: UserDefaults = .standard) -> String? {
        if defaults === UserDefaults.standard, let savedApps { return savedApps[key(file)] }
        return defaults.string(forKey: key(file))
    }

    fileprivate static func existingApp(_ path: String?) -> URL? {
        guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    @MainActor static func preferred(for file: URL, defaults: UserDefaults = .standard) -> URL? {
        existingApp(preferredPath(for: file, defaults: defaults))
    }

    @MainActor static func application(for file: URL) -> URL? {
        application(for: file, preferredPath: preferredPath(for: file))
    }

    fileprivate static func application(for file: URL, preferredPath: String?) -> URL? {
        existingApp(preferredPath) ?? NSWorkspace.shared.urlForApplication(toOpen: file)
    }

    @MainActor static func confirm(_ file: URL, dirty: Bool, save: (@escaping (Bool) -> Void) -> Void,
                                   open: @escaping () -> Void) {
        guard dirty else { open(); return }
        let alert = NomooAlert()
        alert.messageText = localized("Save changes to “%@” before opening?", file.lastPathComponent)
        alert.informativeText = localized("Opening the disk version keeps your unsaved edits in Nomoo.")
        alert.addButton(withTitle: localized("Save and Open"))
        alert.addCancelButton("Cancel")
        alert.addButton(withTitle: localized("Open Disk Version"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: save { if $0 { open() } }
        case .alertThirdButtonReturn: open()
        default: return
        }
    }
}

@MainActor
final class FileOpenControl: NSView {
    private static let iconQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "dev.nomoo.file-icons"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var lookup: BlockOperation?
    private var resolved = false
    private var applicationName: String?
    private let primary = NSButton(frame: NSRect(x: 0, y: 0, width: 28, height: 24))
    private let arrow = NSButton(frame: NSRect(x: 28, y: 0, width: 20, height: 24))
    private var primaryTitle = ""
    var file: URL? {
        didSet { if oldValue != file { invalidateIcon() } }
    }
    var prepare: ((@escaping (URL, Int?) -> Void) -> Void)?
    override var intrinsicContentSize: NSSize { NSSize(width: 48, height: 24) }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 48, height: 24))
        primary.target = self
        primary.action = #selector(openPreferred)
        primary.isBordered = false
        primary.imagePosition = .imageOnly
        addSubview(primary)

        arrow.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: localized("Open With…"))
        arrow.imagePosition = .imageOnly
        arrow.target = self
        arrow.action = #selector(choose)
        arrow.isBordered = false
        addSubview(arrow)
        NotificationCenter.default.addObserver(self, selector: #selector(preferenceChanged(_:)),
                                               name: ExternalFileOpen.preferenceChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshShortcutHints),
                                               name: NomooShortcuts.changed, object: nil)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelLookup() } else { loadIconIfNeeded() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        cancelLookup()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        loadIconIfNeeded()
    }

    @objc private func preferenceChanged(_ notification: Notification) {
        guard let file else { return }
        if let key = notification.object as? String, key != ExternalFileOpen.key(file) { return }
        invalidateIcon()
    }

    func refreshLanguage() {
        if let applicationName {
            primaryTitle = localized("Open with %@", applicationName)
        } else {
            primaryTitle = localized(resolved ? "Choose Application…" : "Open With…")
            primary.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: primaryTitle)
        }
        primary.setAccessibilityLabel(primaryTitle)
        refreshShortcutHints()
    }

    func canHandleShortcut(_ id: String) -> Bool {
        (id == "openExternal" || id == "chooseExternal") && file != nil &&
            window?.attachedSheet == nil && !isHiddenOrHasHiddenAncestor
    }

    func handleShortcut(_ id: String) -> Bool {
        guard canHandleShortcut(id) else { return false }
        switch id {
        case "openExternal": openPreferred()
        case "chooseExternal": choose()
        default: return false
        }
        return true
    }

    @objc private func refreshShortcutHints() {
        primary.toolTip = NomooShortcuts.tooltip(primaryTitle, "openExternal")
        let choice = localized("Open With…")
        arrow.setAccessibilityLabel(choice)
        arrow.toolTip = NomooShortcuts.tooltip(choice, "chooseExternal")
    }

    private func cancelLookup() {
        lookup?.cancel()
        lookup = nil
    }

    private func invalidateIcon() {
        cancelLookup()
        resolved = false
        applicationName = nil
        refreshLanguage()
        loadIconIfNeeded()
    }

    private func loadIconIfNeeded() {
        guard lookup == nil, !resolved, let file, window != nil, !isHiddenOrHasHiddenAncestor else { return }
        let path = ExternalFileOpen.preferredPath(for: file)
        let request = BlockOperation()
        request.addExecutionBlock { [weak self, weak request] in
            guard let request, !request.isCancelled else { return }
            let app = ExternalFileOpen.application(for: file, preferredPath: path)
            guard !request.isCancelled else { return }
            let name = app.map { FileManager.default.displayName(atPath: $0.path) }
            let icon = app.flatMap { NSWorkspace.shared.icon(forFile: $0.path).copy() as? NSImage }
            DispatchQueue.main.async { [weak self] in
                // Launch Services may finish after a file or preference changed.
                guard let self, self.lookup === request else { return }
                self.lookup = nil
                self.resolved = true
                self.applicationName = name
                icon?.size = NSSize(width: 20, height: 20)
                self.primary.image = icon
                self.refreshLanguage()
            }
        }
        lookup = request
        Self.iconQueue.addOperation(request)
    }

    @objc private func openPreferred() {
        guard let file else { return }
        if let app = ExternalFileOpen.application(for: file) {
            open(app, remember: false)
        } else {
            browse()
        }
    }

    @objc private func choose() {
        guard let file else { return }
        let menu = NSMenu()
        let preferred = ExternalFileOpen.preferred(for: file)
        let system = NSWorkspace.shared.urlForApplication(toOpen: file)
        let suffix = file.pathExtension.isEmpty ? file.lastPathComponent : "." + file.pathExtension.lowercased()
        menu.addItem(withTitle: localized("Open %@ files with", suffix), action: nil, keyEquivalent: "")
        let reset = menu.addItem(withTitle: localized("System Default"), action: #selector(resetDefault), keyEquivalent: "")
        reset.target = self
        reset.state = preferred == nil ? .on : .off
        menu.addItem(.separator())
        var seen = Set<String>()
        let apps = [preferred, system].compactMap { $0 } + NSWorkspace.shared.urlsForApplications(toOpen: file)
        for app in apps where seen.insert(app.path).inserted && app != Bundle.main.bundleURL {
            let name = FileManager.default.displayName(atPath: app.path)
            let item = menu.addItem(withTitle: name, action: #selector(selectApp(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app
            item.toolTip = app.path
            item.state = app == preferred ? .on : .off
            item.image = NSWorkspace.shared.icon(forFile: app.path)
            item.image?.size = NSSize(width: 16, height: 16)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: localized("Other…"), action: #selector(browse), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: .zero, in: self)
    }

    @objc private func resetDefault() {
        guard let file else { return }
        ExternalFileOpen.remember(nil, for: file)
        openPreferred()
    }

    @objc private func selectApp(_ item: NSMenuItem) {
        if let app = item.representedObject as? URL { open(app, remember: true) }
    }

    @objc private func browse() {
        guard let window, let file else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.application]
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = localized("Open")
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let app = picker.url, self?.file == file else { return }
            self?.open(app, remember: true)
        }
    }

    private func open(_ app: URL, remember: Bool) {
        guard let file else { return }
        let commitChoice = remember ? ExternalFileOpen.beginChoice(app, for: file) : nil
        prepare? { file, line in
            Task { @MainActor in
                do {
                    try await ExternalFileOpen.send(file: file, line: line, to: app)
                    commitChoice?()
                } catch {
                    NomooAlert.reporting(error).runModal()
                }
            }
        }
    }
}

struct ContentStyle: Equatable {
    var family = ""
    var size = 0
    var thick = false
    var ligatures = true
    var height = 0
    var wrap = true
}
