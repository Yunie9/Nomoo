import AppKit
import ImageIO
import UniformTypeIdentifiers
import UserNotifications

@MainActor
final class NomooApplication: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, NSMenuItemValidation {
    private struct StartupSample: Encodable {
        let readyUptimeNanoseconds: UInt64
        let hostPID: pid_t
        let shellPID: pid_t
        let windowVisible: Bool
        let windowActive: Bool
    }

    private static let benchmarkPrompt = "NOMOO_STARTUP_READY>"
    private let engine: TerminalEngine
    private let persistence: WorkspacePersistence
    private var store: WorkspaceStore { persistence.store }
    private var canSave: Bool { persistence.canSave }
    private let termination = ApplicationTermination()
    private var terminating: Bool { termination.inProgress }
    private lazy var checkpoints = WorkspaceCheckpoints(persistence: persistence, windows: { [unowned self] in
        self.windows
    }, report: { [weak self] issue, error in
        self?.reportStorageFailure(issue, error)
    })
    private let configuration: ApplicationConfiguration
    private var general: GeneralPreferences { configuration.general }
    private var historyWindow: WorkspaceHistoryWindow?
    private var settings: AppearanceSettings?
    private let help = ApplicationHelpController()
    private lazy var glass = configuration.value.appearance
    private var glassSave: DispatchWorkItem?
    private var wallpaperFile: URL { configuration.directory.appendingPathComponent("assets/wallpaper.png") }
    private lazy var wallpaper: CGImage? = FileManager.default.fileExists(atPath: wallpaperFile.path)
        ? Self.readWallpaper(wallpaperFile) : nil
    private let socketOverride: String?
    private let testMode: Bool
    private let startupReport: URL?
    private var windows: [WorkspaceWindow] = []
    // Launch Services may deliver open events before session restoration.
    private var pendingOpen: [URL]? = []
    private var appearanceObservation: NSKeyValueObservation?
    private let activity = ActivityCenter()
    private let lifecycle = LifecycleOperations()
    private var activityPanel: ActivityPanel?

    private func showActivity() {
        if let panel = activityPanel {
            if panel.isKeyWindow { panel.close() }
            else { panel.makeKeyAndOrderFront(nil) }
            return
        }
        guard let owner = currentWindow else { return }
        activity.refresh()
        let panel = ActivityPanel(center:activity, owner:owner.window)
        panel.activity.openInTab = { [weak owner, weak panel] in
            owner?.openTool(.activity, activity: panel?.activity) == true
        }
        activityPanel = panel
        panel.didDismiss = { [weak self] in self?.activityPanel = nil }
        panel.present()
    }
    private var tools: [UUID: FileToolsController] = [:]
    private var automation: AutomationServer?
    private var testTermination: DispatchSourceSignal?

    init(engine: TerminalEngine, stateFile: URL, socketOverride: String? = nil, testMode: Bool = false,
         startupReport: URL? = nil, terminalFile: TerminalConfig? = nil, settingsFile: SettingsFile? = nil, configFailure: String? = nil) {
        self.engine = engine
        persistence = WorkspacePersistence(store: WorkspaceStore(url: stateFile))
        let directory = testMode ? stateFile.deletingLastPathComponent() : TerminalConfig.directory
        configuration = ApplicationConfiguration(directory: directory, engine: engine, settings: settingsFile,
                                                 terminal: terminalFile, startupFailure: configFailure)
        NomooShortcuts.current = configuration.value.shortcuts
        MonacoHost.configure(configuration.editor)
        self.socketOverride = socketOverride
        self.testMode = testMode
        self.startupReport = testMode ? startupReport : nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        previewGlass()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, self.glass.colorMode == .system else { return }
                self.previewGlass()
            }
        }
        activity.windows = { [weak self] in self?.windows ?? [] }
        activity.preferences = { [weak self] in self?.general.notifications ?? NoticePreferences() }
        activity.testMode = testMode
        ExternalFileOpen.savedApps = configuration.value.preferredApps
        ExternalFileOpen.saveApps = { [weak self] paths in
            guard let self else { return false }
            do { try self.configuration.writeSettings { $0.preferredApps = paths }; return true }
            catch { self.reportConfigError(error); return false }
        }
        installMenu()
        if testMode {
            signal(SIGUSR1, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            testTermination = source
        }
        UNUserNotificationCenter.current().delegate = self
        var automationError: Error?
        do {
            automation = try AutomationServer(socketPath: socketOverride, handler: { [weak self] request, caller in
                await self?.handle(request, caller: caller) ?? AutomationReply(success: false, message: "Nomoo is closing.")
            })
        } catch { automationError = error }

        var issue = StorageIssue.readOnly
        do {
            for state in try persistence.open() {
                createWindow(state: state.startingNewSessions())
            }
        } catch { issue = .restore }
        NSApp.servicesProvider = self
        let initialFiles = pendingOpen ?? []
        pendingOpen = nil
        if !initialFiles.isEmpty { application(NSApp, open: initialFiles) }
        if windows.isEmpty { newWindow() }
        if let reason = persistence.readOnlyReason { checkpoints.failed(issue, reason) }
        else if let error = persistence.maintenanceError { checkpoints.failed(.cleanup, error) }
        if let configFailure = configuration.startupIssue { showNotice(localized("Could not apply settings"), details: configFailure) }
        if let automationError { showNotice(localized("Local automation unavailable"), details: automationError.localizedDescription) }
        NSApp.activate(ignoringOtherApps: true)
        if let startupReport, automation != nil, let window = currentWindow, windows.count == 1 {
            captureStartup(window, to: startupReport, before: .now() + .seconds(8))
        }
    }

    private func captureStartup(_ window: WorkspaceWindow, to report: URL, before deadline: DispatchTime) {
        guard DispatchTime.now() < deadline, !terminating else { return }
        guard let terminal = window.activeTerminal, let pid = terminal.foregroundPID,
              terminal.snapshot()?.contains(Self.benchmarkPrompt) == true else {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self, weak window] in
                if let window { self?.captureStartup(window, to: report, before: deadline) }
            }
            return
        }
        let sample = StartupSample(readyUptimeNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                   hostPID: getpid(), shellPID: pid,
                                   windowVisible: window.window.occlusionState.contains(.visible),
                                   windowActive: NSApp.isActive && window.window.isKeyWindow)
        do { try JSONEncoder().encode(sample).write(to: report, options: .withoutOverwriting) }
        catch { fputs("Nomoo: Startup benchmark report failed: \(error.localizedDescription)\n", stderr) }
    }

    private var core: NomooCore {
        NomooCore(windows: windows, allowTerminalCLI: general.privacy.allowTerminalCLI)
    }

    private var currentWindow: WorkspaceWindow? {
        windows.first { $0.window.isKeyWindow } ?? windows.first { $0.window.isMainWindow } ?? windows.last
    }

    @discardableResult
    private func createWindow(state: WindowState) -> WorkspaceWindow {
        let shell = startupReport != nil
            ? "/usr/bin/env -u HISTFILE 'PS1=\(Self.benchmarkPrompt) ' /bin/zsh -f -i"
            : (testMode ? "/bin/zsh -f -i" : nil)
        let controller = WorkspaceWindow(state: state, engine: engine, socketPath: automation?.socketPath,
                                         shellCommand: shell, historyStore: canSave ? store : nil)
        controller.general = general
        controller.setBackgroundImage(wallpaper)
        controller.previewGlass(opacity: glass.opacity, transparency: glass.transparency, windowBlur: glass.windowBlur, blur: glass.blur, tint: glass.overlay)
        let fileTools = FileToolsController()
        controller.activityCenter = activity
        controller.fileBrowser = fileTools
        fileTools.openInTab = { [weak controller] directory, picker, reveal in
            controller?.openTool(.files, directory: directory, picker: picker, reveal: reveal) == true
        }
        fileTools.contentStyle = general.contentStyle
        fileTools.openReference = { [weak self, weak controller] url, line, shift in
            guard let self, let controller else { return }
            controller.openReference?(url, line, controller.window, shift != (url.isFileURL && self.general.useExternal))
        }
        tools[state.id] = fileTools
        controller.allowClose = { [weak fileTools] in fileTools?.closeIfClean() ?? true }
        controller.openReference = { [weak self, weak controller] url, line, _, externally in
            guard let self else { return }
            if url.isFileURL && !externally {
                controller?.openLocalReference(url, line: line)
            } else if let args = self.configuration.commands?.arguments(for: url, line: line) {
                self.runOpenCommand(args)
            } else if url.isFileURL, let application = ExternalFileOpen.application(for: url) {
                Task { @MainActor in
                    do { try await ExternalFileOpen.send(file: url, line: line, to: application) }
                    catch { NomooAlert.reporting(error).runModal() }
                }
            } else if !NSWorkspace.shared.open(url) {
                self.showNotice(localized("Cannot open reference"), details: url.absoluteString)
            }
        }
        controller.discardHistory = { [weak self] id in self?.persistence.discard([id]) }
        controller.checkpointArchive = { [weak self, weak controller] workspace, done in
            guard let self, let controller else { done(.failure(CocoaError(.fileWriteNoPermission))); return }
            self.checkpoints.checkpointArchive(workspace, in: controller, completion: done)
        }
        controller.layoutCommitInProgress = { [weak self] in self?.persistence.committingLayout == true }
        controller.persistArchive = { [weak self] before, next, workspace, done in
            guard let self else { done(.failure(CocoaError(.fileWriteNoPermission))); return }
            self.checkpoints.archive(workspace, before: before, next: next) { [weak self] result in
                done(result)
                if case .success = result { self?.refreshHistory() }
            }
        }
        controller.didCommitLayout = { [weak self] in self?.activity.refresh() }
        controller.titleUpdated = { [weak self] in self?.activity.scheduleRefresh() }
        controller.showHistory = { [weak self] in self?.showHistory() }
        controller.showSettings = { [weak self] in self?.showSettings() }
        controller.markRead = { [weak self] id in self?.activity.userEntered(id) }
        controller.sendNotice = { [weak self, weak controller] id in
            guard let self, let controller else { return }
            self.composeNotice(for:id, in:controller)
        }
        controller.showActivity = { [weak self] in self?.showActivity() }
        controller.showCommands = { [weak self, weak controller] in
            guard let controller else { return }
            self?.showCommands(in:controller)
        }
        controller.showShortcutSettings = { [weak self] in self?.showShortcutSettings() }
        controller.statusChanged = { [weak self] id in self?.activity.statusChanged(id) }
        controller.didEnter = { [weak self] id in self?.activity.userEntered(id) }
        controller.didChange = { [weak self] in
            self?.checkpoints.scheduleSave()
            self?.activity.scheduleRefresh()
        }
        controller.checkpointWindow = { [weak self, weak controller] final, done in
            guard let self, let controller, !self.terminating else { done(false); return }
            self.checkpoints.checkpointWindow(controller, final: final) { result in
                if case .failure(let error) = result {
                    done(false)
                    self.reportWindowCloseError(error, owner: controller, final: final)
                } else { done(true) }
            }
        }
        controller.commitWindowClose = { [weak self, weak controller] interactive, review, done in
            guard let self, let controller, !self.terminating else { done(false); return }
            self.checkpoints.closeWindow(controller, review: { approve in
                review { ready in
                    approve(ready && !self.terminating && self.tools[controller.state.id]?.closeIfClean() != false)
                }
            }) { result in
                switch result {
                case .success: done(true)
                case .failure(let error):
                    done(false)
                    if (error as? CocoaError)?.code != .userCancelled {
                        self.reportWindowCloseError(error, owner: controller, final: true, interactive: interactive)
                    }
                }
            }
        }
        controller.didClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            controller.dispose()
            self.windows.removeAll { $0 === controller }
            self.activity.refresh()
            self.tools.removeValue(forKey: controller.state.id)
            self.refreshHistory()
        }
        windows.append(controller)
        activity.refresh()
        controller.show()
        return controller
    }

    private func reportWindowCloseError(_ error: Error, owner: WorkspaceWindow, final: Bool,
                                        interactive: Bool = true) {
        fputs("Nomoo: window close canceled. \(error.localizedDescription)\n", stderr)
        if interactive, !testMode {
            let alert = NomooAlert()
            alert.messageText = localized("Could not save all sessions")
            let detail = final
                ? localized("The window remains open. Tasks that stopped cannot be resumed. Try closing again after fixing the storage issue.")
                : localized("The window remains open. Check available space and folder permissions, then try again.")
            alert.informativeText = "\(detail)\n\n\(error.localizedDescription)"
            alert.addCancelButton("Keep Open")
            alert.beginSheetModal(for: owner.window)
        }
    }

    private func reportStorageFailure(_ issue: StorageIssue, _ error: Error) {
        fputs("Nomoo: \(issue.title). \(error.localizedDescription)\n", stderr)
        guard !testMode, let owner = currentWindow else { return }
        issue.alert(for: error, file: store.url).beginSheetModal(for: owner.window)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !persistence.committingLayout else { return .terminateCancel }
        let closing = windows
        return termination.request(sender, windows: closing, panels: Array(tools.values),
                                   checkpoints: checkpoints, general: general, canSave: canSave,
                                   testMode: testMode) { [weak self] in
            self?.windows.elementsEqual(closing, by: { $0 === $1 }) == true
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if glassSave != nil { saveGlass() }
        automation?.stop()
        windows.forEach { $0.dispose() }
        TerminalPaste.shared.clear()
        checkpoints.pause()
    }

    func applicationDidBecomeActive(_ notification: Notification) { engine.setApplicationFocused(true) }
    func applicationDidResignActive(_ notification: Notification) { engine.setApplicationFocused(false) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if windows.isEmpty { newWindow() }
        return true
    }

    private var keyWorkspace: WorkspaceWindow? {
        windows.first { $0.window.isKeyWindow && $0.window.attachedSheet == nil }
    }

    private var keyTools: FileToolsController? { tools.values.first(where: \.isKeyPanel) }

    private var visibleTools: FileToolsController? {
        if let panel = keyTools { return panel }
        guard let owner = keyWorkspace, let panel = tools[owner.state.id], panel.isVisible else { return nil }
        return panel
    }

    // Menu clicks and key equivalents both follow the active responder.
    // The terminal search field itself belongs to its surface, even while editing.
    private func findAction(_ id: String) -> (() -> Void)? {
        guard let action = ApplicationMenu.findActions[id],
              (NSApp.keyWindow?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true else { return nil }
        if let owner = keyWorkspace, owner.canFindInTerminal(id) {
            return { owner.findInTerminal(id) }
        }
        if id == "find", !(NSApp.keyWindow?.firstResponder is NSTextView) {
            if let panel = keyTools, panel.canHandleShortcut(id) { return { panel.handleShortcut(id) } }
            if let owner = keyWorkspace, owner.canPerformCommand(id) { return { owner.performCommand(id) } }
        }
        let selector = #selector(NSTextView.performTextFinderAction(_:))
        let sender = NSMenuItem(title: "", action: selector, keyEquivalent: "")
        sender.tag = action.rawValue
        guard let target = NSApp.target(forAction: selector, to: nil, from: sender),
              (target as? NSMenuItemValidation)?.validateMenuItem(sender) != false else { return nil }
        return { NSApp.sendAction(selector, to: target, from: sender) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let id = item.identifier?.rawValue, item.target === self else { return true }
        guard !terminating, NSApp.modalWindow == nil, NSApp.keyWindow?.sheetParent == nil,
              NSApp.keyWindow?.attachedSheet == nil else { return false }
        if ApplicationMenu.findActions[id] != nil { return findAction(id) != nil }
        if ApplicationHelpController.commands.contains(id) { return true }
        if NomooShortcuts.documentIDs.contains(id), let panel = keyTools {
            return panel.canHandleShortcut(id)
        }
        switch id {
        case "newWindow", "showSettings", "shortcutSettings", "reloadSettings", "showHistory": return true
        case "showActivity": return !windows.isEmpty
        case "jumpToUnread": return activity.records.contains(where: \.unread)
        case "closeTools": return visibleTools != nil
        case "closeFocusedItem":
            return activityPanel?.isKeyWindow == true || historyWindow?.isKeyWindow == true ||
                settings?.window.isKeyWindow == true || help.window?.isKeyWindow == true || keyTools != nil ||
                keyWorkspace?.canPerformCommand(id) == true
        default: return keyWorkspace?.canPerformCommand(id) == true
        }
    }

    @objc private func performMenuCommand(_ item: NSMenuItem) {
        guard let id = item.identifier?.rawValue, validateMenuItem(item) else { return }
        if ApplicationMenu.findActions[id] != nil { findAction(id)?(); return }
        if ApplicationHelpController.commands.contains(id) {
            help.perform(id, directory: configuration.directory, useExternal: general.useExternal) { [weak self] in
                self?.showShortcutSettings()
            }
            return
        }
        switch id {
        case "newWindow": newWindow()
        case "showSettings": showSettings()
        case "shortcutSettings": showShortcutSettings()
        case "reloadSettings": reloadSettings()
        case "showHistory": showHistory()
        case "showActivity": showActivity()
        case "jumpToUnread": jumpToUnread()
        case "closeFocusedItem": closeFocusedItem()
        case "closeTools": _ = visibleTools?.closeIfAllowed()
        case "editTab": editTab()
        case "showFiles": showFiles()
        case "chooseFile": chooseFile()
        default:
            if let panel = keyTools { panel.handleShortcut(id) }
            else { keyWorkspace?.performCommand(id) }
        }
    }

    private func showShortcutSettings() {
        showSettings()
        settings?.showShortcuts()
    }

    private func showCommands(in owner: WorkspaceWindow) {
        guard owner === keyWorkspace, let bar = NSApp.mainMenu else { return }
        var items = [CommandPicker.Item]()
        var commands = [String:NSMenuItem]()
        for menu in bar.items.compactMap(\.submenu) {
            for item in menu.items {
                guard let id = item.identifier?.rawValue, id != "commands", id != "quickFile",
                      let title = NomooShortcuts.titles[id], item.target === self,
                      validateMenuItem(item) else { continue }
                let ids = id == "quickFileKey" ? [id, "quickFile"] : [id]
                let keys = ids.compactMap { NomooShortcuts.current[$0] }.filter { !$0.isEmpty }
                items.append(.init(id:id, title:localized(title), section:menu.title,
                                   shortcut:keys.map(NomooShortcuts.display).joined(separator:" / ")))
                commands[id] = item
            }
        }
        CommandPicker(items:items).show(in:owner.window) { [weak self, weak owner] id in
            guard let self, let owner, let id, let item = commands[id], let action = item.action,
                  owner === self.keyWorkspace, self.validateMenuItem(item) else { return }
            NSApp.sendAction(action, to:self, from:item)
        }
    }

    private func installMenu() {
        ApplicationMenu.install(target: self, action: #selector(performMenuCommand(_:)))
        help.window?.refresh(useExternal: general.useExternal)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !terminating else { return }
        if pendingOpen != nil { pendingOpen?.append(contentsOf: urls); return }
        var files = urls.filter(\.isLocalFileLocation).map(\.standardizedFileURL)
        guard let first = files.first else { return }
        if windows.isEmpty {
            if WorkspaceState.usableDirectory(first) {
                newWindow(root: files.removeFirst())
            } else { newWindow() }
        }
        guard let owner = currentWindow, owner.acceptsAutomation else { NSSound.beep(); return }
        owner.window.makeKeyAndOrderFront(nil)
        guard !files.isEmpty else { return }
        owner.closeFilePanel { [weak self, weak owner] allowed in
            guard let self, allowed, !self.terminating, let owner, owner.acceptsAutomation else { return }
            for url in files {
                let opened: Bool
                if WorkspaceState.usableDirectory(url) {
                    opened = self.openFolder(url, in: owner)
                } else {
                    opened = owner.newTab(file: url) != nil
                }
                if !opened {
                    self.showNotice(localized("Cannot open reference"), details: url.lastPathComponent)
                    break
                }
            }
        }
    }

    private func openFolder(_ url: URL, in owner: WorkspaceWindow) -> Bool {
        if let existing = owner.state.workspaces.first(where: { $0.rootDirectory == url }) {
            return owner.focusDesk(existing.selectedDesk)
        }
        return owner.newWorkspace(directory: url, root: url) != nil
    }

    private func newWindow(root: URL? = nil) {
        guard !terminating else { return }
        let directory = general.inheritWindowDirectory ? currentWindow?.currentDirectory : nil
        var workspace = WorkspaceState(directory: root ?? directory ?? FileManager.default.homeDirectoryForCurrentUser)
        workspace.rootDirectory = root
        var state = WindowState(workspace: workspace)
        state.sidebarVisible = general.sidebarVisible
        createWindow(state: state)
        checkpoints.scheduleSave()
    }

    private func showSettings() {
        if settings == nil { settings = makeSettings() }
        settings?.window.present(from: NSApp.keyWindow)
    }

    private func makeSettings() -> AppearanceSettings {
        let panel = AppearanceSettings(target: self, choose: #selector(chooseWallpaper),
                                       clear: #selector(removeWallpaper), importTheme: #selector(importAppearance),
                                       resetTheme: #selector(resetAppearance))
        panel.onChange = { [weak self] value in
            guard let self else { return }
            self.glass = value
            self.previewGlass()
            self.glassSave?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.saveGlass() }
            self.glassSave = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
        panel.onLanguage = { [weak self] language in self?.changeLanguage(language) }
        panel.onOpenCommands = { [weak self] in self?.editOpenCommands() }
        panel.onShortcutChange = { [weak self] keys in
            guard let self else { return }
            do { try self.saveKeys(keys) }
            catch {
                self.settings?.syncEditor(self.configuration.editor)
                self.reportConfigError(error)
            }
        }
        panel.onEditorChange = { [weak self] in self?.saveEditor($0) }
        panel.onResetEditor = { [weak self] in
            self?.saveEditor(EditorPreferences(keys: NomooShortcuts.current), reset: true)
        }
        panel.onEditBindings = { [weak self] in
            guard let self else { return }
            editConfig(configuration.bindingsURL)
        }
        panel.onEditSettings = { [weak self] in
            guard let self else { return }
            if self.glassSave != nil { self.saveGlass() }
            self.editConfig(self.configuration.directory.appendingPathComponent("settings.jsonc"))
        }
        panel.onEditConfig = { [weak self] in
            guard let self else { return }
            self.editConfig(self.configuration.terminalURL)
        }
        panel.onRevealConfig = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.activateFileViewerSelecting([self.configuration.terminalURL])
        }
        panel.onReloadConfig = { [weak self] in self?.reloadSettings() }
        panel.onGeneral = { [weak self] value in self?.applyPreferences(value) }
        panel.onClearSavedOutput = { [weak self] done in
            guard let self, !self.terminating, !self.windows.contains(where: \.savingClosingOutput) else {
                return done(.failure(CocoaError(.fileWriteUnknown)))
            }
            self.persistence.clearSavedOutput(completion: done)
        }
        panel.syncGeneral(general)
        panel.sync(glass, hasImage: wallpaper != nil)
        panel.syncEditor(configuration.editor)
        return panel
    }

    func keybinding(_ request: KeybindingRequest) -> AutomationReply {
        if ["set","reset"].contains(request.action), settings?.hasPendingEditorInput == true {
            var reply = AutomationReply(success:false, message:"Finish editing Settings first.")
            reply.code = "CONFLICT"
            return reply
        }
        return KeybindingControl(keys:NomooShortcuts.current, editor:configuration.editor)
            .perform(request, saveKeys: saveKeys, saveEditor: { try persistEditor($0) })
    }

    private func saveKeys(_ keys: [String:String]) throws {
        try configuration.saveKeys(keys)
        let affectsEditor = keys.contains { $0.key.hasPrefix("nomoo.") && NomooShortcuts.current[$0.key] != $0.value }
        syncBindings(refreshEditor: affectsEditor)
    }

    private func syncBindings(refreshEditor: Bool = true) {
        NomooShortcuts.current = configuration.value.shortcuts
        installMenu()
        settings?.syncEditor(configuration.editor)
        if refreshEditor { MonacoHost.configure(configuration.editor) }
    }

    private func persistEditor(_ next: EditorPreferences, reset: Bool = false) throws {
        try configuration.saveEditor(next)
        settings?.syncEditor(configuration.editor, reset: reset)
        MonacoHost.configure(configuration.editor)
    }

    private func saveEditor(_ next: EditorPreferences, reset: Bool = false) {
        do { try persistEditor(next, reset: reset) }
        catch {
            settings?.syncEditor(configuration.editor)
            reportConfigError(error)
        }
    }

    private func editConfig(_ file: URL) {
        guard let editor = NSWorkspace.shared.urlForApplication(toOpen: UTType.plainText) else {
            showNotice(localized("Cannot open terminal config"), details: file.path)
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: .init()) { _, error in
            if let error { DispatchQueue.main.async { NomooAlert.reporting(error).runModal() } }
        }
    }

    private func reloadSettings() {
        guard settings?.finishEditingForReload() != false else { return }
        do {
            if glassSave != nil { try commitGlass() }
            try configuration.reload()
            let value = configuration.value
            let language = AppLanguage(rawValue: value.language) ?? .system
            let changed = AppLanguage.current != language
            AppLanguage.current = language
            glass = value.appearance
            wallpaper = FileManager.default.fileExists(atPath: wallpaperFile.path) ? Self.readWallpaper(wallpaperFile) : nil
            ExternalFileOpen.savedApps = value.preferredApps
            windows.forEach { $0.setBackgroundImage(wallpaper) }
            previewGlass()
            syncPreferences()
            settings?.sync(glass, hasImage: wallpaper != nil)
            syncBindings()
            if changed { refreshLanguage() }
        } catch { reportConfigError(error) }
    }

    private func reportConfigError(_ error: Error? = nil) {
        settings?.syncGeneral(general)
        showNotice(localized("Could not apply settings"),
                   details: error?.localizedDescription ?? engine.configError ?? configuration.terminalErrorHint,
                   standalone: true)
    }

    private func syncPreferences() {
        tools.values.forEach { $0.contentStyle = general.contentStyle }
        windows.forEach { $0.general = general }
        settings?.syncGeneral(general)
    }

    private func applyPreferences(_ value: GeneralPreferences) {
        do {
            let changedOpening = value.useExternal != general.useExternal
            try configuration.savePreferences(value)
            syncPreferences()
            if changedOpening { help.window?.refresh(useExternal: general.useExternal) }
        } catch { reportConfigError(error) }
    }

    private func changeLanguage(_ language: AppLanguage) {
        guard language != AppLanguage.current else { return }
        do { try configuration.writeSettings { $0.language = language.rawValue } }
        catch { reportConfigError(error); return }
        AppLanguage.current = language
        installMenu()
        MonacoHost.configure(configuration.editor)
        refreshLanguage()
    }

    private func refreshLanguage() {
        windows.forEach { $0.refreshLanguage() }
        tools.values.forEach { $0.refreshLanguage() }
        activityPanel?.refreshLanguage()
        refreshHistory()
        guard let previous = settings else { return }
        let replacement = makeSettings()
        replacement.restorePage(from: previous)
        replacement.window.replace(previous.window)
        settings = replacement
    }

    private func editOpenCommands() {
        let alert = NomooAlert()
        alert.messageText = localized("External Open Commands")
        let click = general.useExternal ? localized("⌘ Click") : localized("⇧⌘ Click")
        alert.informativeText = [
            localized("%@ uses these rules, then your preferred app. Web links use URL rules or the default browser.", click),
            localized("One rule per line. Remove # to enable a rule."),
            localized("Use {target} for a file or URL and {line} for the line number. Quote arguments containing spaces. No shell expansion.")
        ].joined(separator: "\n")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: 160))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let editor = NSTextView(frame: scroll.contentView.bounds)
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.textContainerInset = NSSize(width: 6, height: 8)
        editor.string = configuration.value.commandText
        scroll.documentView = editor
        alert.accessoryView = scroll
        alert.window.initialFirstResponder = editor
        alert.addButton(withTitle: localized("Save"))
        alert.addCancelButton("Cancel")
        while alert.runModal() == .alertFirstButtonReturn {
            do {
                guard canSave else { throw CocoaError(.fileWriteNoPermission) }
                try configuration.writeSettings { $0.openCommands = editor.string.components(separatedBy: "\n") }
                return
            } catch OpenCommands.Invalid.rule(let line) {
                alert.messageText = localized("Invalid or duplicate rule on line %d", line)
            } catch {
                alert.messageText = error.localizedDescription
            }
        }
    }

    private func runOpenCommand(_ args: [String]) {
        guard let name = args.first else { return }
        let process = Process()
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let candidates = name.hasPrefix("/") ? [name] : paths.filter { $0.hasPrefix("/") }.map { $0 + "/" + name }
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            showNotice(localized("Command not found"), details: name)
            return
        }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(args.dropFirst())
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { [weak self] task in
            let status = task.terminationStatus
            if status != 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.showNotice(localized("Open command failed"), details: localized("%@ exited with status %d.", name, status))
                }
            }
        }
        do { try process.run() }
        catch { showNotice(localized("Cannot run command"), details: error.localizedDescription) }
    }

    @objc private func displayOptionsChanged() { previewGlass() }

    private func previewGlass() {
        let light = glass.colorMode == .light || (glass.colorMode == .system &&
            NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
        let accessibility = NSWorkspace.shared
        WindowGlass.display = .init(light: light,
            contrast: accessibility.accessibilityDisplayShouldIncreaseContrast,
            reduced: accessibility.accessibilityDisplayShouldReduceTransparency)
        engine.useLightAppearance(light)
        WindowGlass.sync(image:wallpaper, opacity:glass.opacity, transparency:glass.transparency,
                         windowBlur:glass.windowBlur, blur:glass.blur, tint:glass.overlay)
        for window in windows {
            window.previewGlass(opacity: glass.opacity, transparency: glass.transparency, windowBlur: glass.windowBlur, blur: glass.blur, tint: glass.overlay)
        }
    }

    private func commitGlass() throws {
        glassSave?.cancel()
        glassSave = nil
        do {
            try configuration.writeSettings { $0.appearance = glass }
        } catch {
            glass = configuration.value.appearance
            previewGlass()
            settings?.sync(glass, hasImage: wallpaper != nil)
            throw error
        }
    }

    private func saveGlass() {
        do { try commitGlass() }
        catch { showNotice(localized("Could not save appearance"), details: error.localizedDescription) }
    }

    private var appearanceHost: NSWindow? {
        if let panel = settings?.window, panel.isKeyWindow { return panel }
        return currentWindow?.window
    }

    private static func readWallpaper(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @objc private func chooseWallpaper() {
        guard let window = appearanceHost else { return }
        let chooser = NSOpenPanel()
        chooser.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        chooser.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let self, let url = chooser.url else { return }
            guard let image = Self.readWallpaper(url) else {
                self.showNotice(localized("Could not read image"), details: url.lastPathComponent)
                return
            }
            self.applyWallpaper(image)
        }
    }

    @objc private func removeWallpaper() { applyWallpaper(nil) }

    private func applyWallpaper(_ image: CGImage?) {
        do {
            guard canSave else { throw CocoaError(.fileWriteNoPermission) }
            if let image {
                guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                    else { throw CocoaError(.fileWriteUnknown) }
                try FileManager.default.createDirectory(at: wallpaperFile.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try data.write(to: wallpaperFile, options: .atomic)
            } else if FileManager.default.fileExists(atPath: wallpaperFile.path) {
                try FileManager.default.removeItem(at: wallpaperFile)
            }
            wallpaper = image
            for window in windows { window.setBackgroundImage(image) }
            previewGlass()
            settings?.sync(glass, hasImage: image != nil)
        } catch {
            showNotice(localized("Could not update background image"), details: error.localizedDescription)
        }
    }

    @objc private func importAppearance() {
        guard let window = appearanceHost else { return }
        let chooser = NSOpenPanel()
        chooser.canChooseDirectories = false
        chooser.canChooseFiles = true
        chooser.message = localized("Choose a Ghostty configuration or theme file. Nomoo imports supported fonts and colors.")
        chooser.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let self, let source = chooser.url else { return }
            self.changeAppearance(source)
        }
    }

    @objc private func resetAppearance() { changeAppearance(nil) }

    private func changeAppearance(_ source: URL?) {
        do {
            try configuration.changeTheme(source)
            syncPreferences()
        } catch { reportConfigError(error) }
    }

    private func editTab() {
        guard let window = currentWindow,
              let pane = window.state.workspaces.flatMap(\.desks).flatMap(\.layout.contents).first(where: { $0.id == window.focusedPaneID }) else { return }
        let alert = NomooAlert()
        alert.messageText = localized("Tab Title and Status")
        let title = NSTextField(string: pane.title ?? "")
        title.placeholderString = pane.file?.lastPathComponent ?? localized("Automatic")
        let status = NSTextField(string: pane.status ?? "")
        status.placeholderString = localized("Status")
        let stack = NSStackView(views: [title, status])
        stack.orientation = .vertical
        stack.frame.size = NSSize(width: 280, height: 56)
        title.widthAnchor.constraint(equalToConstant: 280).isActive = true
        status.widthAnchor.constraint(equalTo: title.widthAnchor).isActive = true
        alert.accessoryView = stack
        alert.addButton(withTitle: localized("Save"))
        alert.addCancelButton("Cancel")
        alert.beginSheetModal(for: window.window) { [weak window] response in
            guard response == .alertFirstButtonReturn else { return }
            _ = window?.updateItem(pane.id, title: title.stringValue, status: status.stringValue)
        }
    }

    private func showHistory() {
        if historyWindow == nil {
            let panel = WorkspaceHistoryWindow()
            panel.reopen = { [weak self] id in self?.reopenWorkspace(id) }
            panel.deleteArchive = { [weak self] id in self?.deleteWorkspace(id) }
            historyWindow = panel
        }
        historyWindow?.present(from: NSApp.keyWindow)
        refreshHistory()
    }

    private func closedWorkspaces() throws -> [WorkspaceState] {
        let active = Set(windows.flatMap { $0.state.workspaces.map(\.id) })
        return try store.loadClosed().filter { !active.contains($0.id) }
    }

    private func historyEntries() throws -> [WorkspaceHistoryEntry] {
        try closedWorkspaces().map { saved in
            let owner = windows.first { $0.archived[saved.id] != nil }
            let workspace = owner?.archived[saved.id] ?? saved
            return WorkspaceHistoryEntry(workspace: workspace, inMemory: owner != nil,
                running: owner?.hasRunningSessions(in: workspace) ?? false)
        }
    }

    private func refreshHistory() {
        guard let panel = historyWindow, panel.isVisible else { return }
        panel.display(Result { try historyEntries() }, canSave: canSave)
    }

    private func historicalWorkspace(_ id: UUID) throws -> WorkspaceState? {
        guard canSave else { return nil }
        return try closedWorkspaces().first { $0.id == id }
    }

    private func deleteWorkspace(_ id: UUID) {
        defer { refreshHistory() }
        do {
            guard let item = try historicalWorkspace(id) else { return }
            let alert = NomooAlert()
            alert.messageText = localized("Permanently delete “%@”?", item.name)
            alert.informativeText = localized("All desks, tabs and saved terminal output will be removed. Running sessions will end. Files on disk will be kept.")
            alert.addCancelButton("Cancel")
            alert.addButton(withTitle: localized("Delete")).hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            guard let saved = try historicalWorkspace(id), !persistence.committingLayout,
                  !windows.contains(where: \.shutdownPending) else { return }
            let owner = windows.first { $0.archived[id] != nil }
            let target = owner?.archived[id] ?? saved
            let remove = { [weak self] in
                self?.eraseArchived(target, owner: owner) { result in
                    if case .failure(let error) = result { NomooAlert.reporting(error).runModal() }
                }
            }
            guard let owner else { remove(); return }
            let ids = target.desks.flatMap { $0.layout.contents.map(\.id) }
            owner.stopForRemoval(ids, interactive: true, checkpoint: { [self] done in
                checkpoints.checkpointBeforeStop(deleting: id) { result in
                    done(result)
                    if case .failure(let error) = result { NomooAlert.reporting(error).runModal() }
                }
            }) { approved in
                if approved { remove() }
            }
        } catch { NomooAlert.reporting(error).runModal() }
    }

    private func eraseArchived(_ workspace: WorkspaceState, owner: WorkspaceWindow?,
                               completion: @escaping WorkspaceCheckpoints.WriteCompletion) {
        guard !terminating, !persistence.committingLayout,
              !windows.contains(where: { $0.state.workspaces.contains { $0.id == workspace.id } }) else {
            completion(.failure(CocoaError(.userCancelled)))
            return
        }
        checkpoints.delete(workspace.id) { [self] result in
            if case .success = result { owner?.destroyArchive(workspace.id) }
            refreshHistory()
            completion(result)
        }
    }

    private func reopenWorkspace(_ id: UUID) {
        Task { @MainActor in
            defer { refreshHistory() }
            do {
                guard let workspace = try historicalWorkspace(id) else { return }
                _ = try await restoreWorkspace(workspace, focus: true)
                historyWindow?.closeWithoutRestoringFocus()
            } catch {
                let alert = NomooAlert.reporting(error)
                alert.messageText = localized("Could not restore workspace")
                if let panel = historyWindow, panel.isVisible { _ = await alert.beginSheetModal(for: panel) }
            }
        }
    }

    private func restoreWorkspace(_ workspace: WorkspaceState, focus: Bool) async throws -> WorkspaceWindow {
        guard !terminating, !persistence.committingLayout, !windows.contains(where: \.shutdownPending) else {
            throw NomooCore.Failure("BUSY", "Finish the pending workspace operation first.")
        }
        let live = windows.first { $0.archived[workspace.id] != nil }
        let restored = live?.archived[workspace.id] ?? WindowState(workspace: workspace).startingNewSessions().workspaces[0]
        let window = live ?? currentWindow
        let previous = window?.state.selectedWorkspace
        let next: WindowState
        if let window {
            guard let layout = window.layoutForReopen(restored, background: !focus) else {
                throw NomooCore.Failure("CONFLICT", "Workspace cannot be restored in the current window.")
            }
            next = layout
        } else {
            guard focus else { throw NomooCore.Failure("NO_CONTEXT", "Use --focus to create a window.") }
            next = WindowState(workspace: restored)
        }
        // Apply inside the completion before deferred autosave takes a snapshot.
        return try await withCheckedThrowingContinuation { continuation in
            checkpoints.reopen(workspace.id, in: next) { [self] result in
                continuation.resume(with: result.map {
                    guard let window else { return createWindow(state: next) }
                    let activate = focus && window.state.selectedWorkspace == previous &&
                        window.acceptsAutomation && tools[window.state.id]?.canCloseWithoutPrompt() != false
                    window.applyReopen(restored, background: !activate)
                    if activate { window.window.makeKeyAndOrderFront(nil) }
                    return window
                })
            }
        }
    }

    private func closeFocusedItem() {
        guard NSApp.modalWindow == nil, NSApp.keyWindow?.attachedSheet == nil,
              NSApp.keyWindow?.sheetParent == nil else { return }
        if let panel = help.window, panel.isKeyWindow {
            panel.close()
            return
        }
        if let panel = activityPanel, panel.isKeyWindow {
            panel.close()
            return
        }
        if let history = historyWindow, history.isKeyWindow {
            history.performClose(nil)
            return
        }
        if let panel = settings?.window, panel.isKeyWindow {
            panel.close()
            return
        }
        if let fileTools = keyTools {
            fileTools.closeIfAllowed()
        } else {
            windows.first { $0.window.isKeyWindow }?.closePane()
        }
    }
    private func composeNotice(for id: UUID, in owner: WorkspaceWindow) {
        guard owner.window.attachedSheet == nil else { return }
        let objects = activity.objects()
        let tabID = CoreKind.tab.id(id)
        guard let tab = objects.first(where: { $0.id == tabID }) else { return }
        let alert = NomooAlert()
        alert.messageText = localized("Send notification…")
        alert.informativeText = activity.source(tab, in: objects)
        let kind = NSPopUpButton()
        let kinds = ["waiting","done","failed"]
        kind.addItems(withTitles:kinds.map { localized($0.capitalized) })
        let title = NSTextField(string:tab.title ?? "")
        title.placeholderString = localized("Title")
        let body = NSTextField()
        body.placeholderString = localized("Message (optional)")
        let silent = NSButton(checkboxWithTitle:localized("In-app only"),target:nil,action:nil)
        let fields = NSStackView(views:[kind,title,body,silent])
        fields.orientation = .vertical
        fields.alignment = .leading
        for field in [title,body] { field.widthAnchor.constraint(equalToConstant:300).isActive = true }
        fields.frame.size = fields.fittingSize
        alert.accessoryView = fields
        alert.window.initialFirstResponder = title
        alert.addButton(withTitle:localized("Send"))
        alert.addCancelButton("Cancel")
        alert.beginSheetModal(for:owner.window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            var request = NoticeRequest("notify")
            request.tab = tab.id
            request.title = title.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            request.body = body.stringValue.isEmpty ? nil : body.stringValue
            request.kind = kinds[kind.indexOfSelectedItem]
            request.silent = silent.state == .on
            do { try request.validate() }
            catch {
                self.showNotice(localized("Invalid notification"),details:localized("Use a title of 1–240 characters and a message up to 1024 UTF-8 bytes."))
                return
            }
            let reply = self.activity.perform(request)
            if !reply.success { self.showNotice(localized("Source unavailable"),details:tab.title ?? "") }
        }
    }

    private func jumpToUnread() {
        activity.refresh()
        if !activity.jump() { NSSound.beep() }
        else { activityPanel?.dismiss(restore:false) }
    }

    private func showFiles() {
        guard let window = currentWindow else { return }
        window.showJump(recent:false,browsing:true)
    }

    private func chooseFile() {
        guard let window = currentWindow else { return }
        let chooser = NSOpenPanel()
        chooser.directoryURL = window.currentDirectory
        chooser.beginSheetModal(for: window.window) { [weak window] result in
            if result == .OK, let url = chooser.url, let window {
                _ = window.newTab(file: url)
            }
        }
    }

    private func showNotice(_ title: String, details: String, standalone: Bool = false) {
        let alert = NomooAlert()
        alert.messageText = title
        alert.informativeText = details
        if let window = currentWindow {
            alert.beginSheetModal(for: window.window)
        } else if standalone {
            DispatchQueue.main.async { alert.runModal() }
        } else {
            fputs("Nomoo: \(title). \(details)\n", stderr)
        }
    }

    private func handle(_ request: AutomationRequest, caller: AutomationServer.Client) async -> AutomationReply {
        func busy() -> AutomationReply {
            var reply = AutomationReply(success: false, message: "Nomoo is closing or waiting for a dialog.")
            reply.code = "BUSY"
            return reply
        }
        guard !terminating else { return busy() }
        if let q = request.terminal, request.action == .terminal { return core.terminal(q) }
        if let q = request.layout, request.action == .layout { return core.layout(q) }
        if let q = request.keybinding, request.action == .keybinding { return keybinding(q) }
        if let q = request.control, request.action == .control { return await control(q, caller: caller) }
        if let q = request.activity, request.action == .activity {
            let reply = activity.perform(q)
            if reply.success && q.action == "focus" { activityPanel?.dismiss(restore:false) }
            return reply
        }
        if request.action == .core {
            guard let query = request.core else { return AutomationReply(success: false, message: "Missing query.") }
            return core.perform(query)
        }
        if [.deskFocus, .groupFocus].contains(request.action), let id = request.target {
            var query = CoreRequest("focus")
            query.kind = .desk
            query.reference = CoreKind.desk.id(id)
            return core.perform(query)
        }
        if request.action == .itemSet, let id = request.target {
            let updated = windows.contains { $0.acceptsAutomation && $0.updateItem(id, title: request.title, status: request.itemStatus) }
            return AutomationReply(success: updated, message: updated ? nil : "Unknown tab or workspace.")
        }
        if let target = request.target {
            guard let owner = windows.first(where: { $0.hasTab(target) }) else {
                return AutomationReply(success: false, message: "Terminal pane is no longer available.")
            }
            if request.action != .notify {
                guard owner.acceptsAutomation else { return busy() }
                guard owner.prepareTab(target) else {
                    return AutomationReply(success: false, message: "Unable to load the requested Tab.")
                }
            }
        } else if request.action != .workspaceList, currentWindow?.acceptsAutomation == false {
            return busy()
        }
        switch request.action {
        case .activity, .core, .deskFocus, .groupFocus, .itemSet, .terminal, .layout, .control, .keybinding:
            return AutomationReply(success: false, message: "Missing target.")
        case .deskNew, .groupNew, .layoutNew, .tabNew, .tabMove, .tabMerge:
            guard let window = request.target.flatMap({ id in windows.first { $0.containsPane(id) } }) ?? currentWindow else {
                return AutomationReply(success: false, message: "No window.")
            }
            if request.action == .tabMove || request.action == .tabMerge, let source = request.target, let target = request.beside {
                let moved = window.move(source, beside: target, axis: request.direction == .down ? .stacked : .sideBySide, merge: request.action == .tabMerge)
                return AutomationReply(success: moved, message: moved ? nil : "Choose two different tabs in the active workspace.")
            }
            if let target = request.target, !window.focusPane(target) {
                return AutomationReply(success: false, message: "Unknown tab.")
            }
            let id = [.deskNew, .groupNew, .layoutNew].contains(request.action) ? window.newDesk() : window.newTab()
            var reply = AutomationReply(success: id != nil, paneID: id)
            if id != nil {
                reply.groupID = window.state.workspaces.first { $0.id == window.state.selectedWorkspace }?.selectedDesk
                reply.deskID = reply.groupID
                reply.layoutID = reply.groupID
            }
            return reply
        case .workspaceList:
            let items = windows.flatMap { window in
                window.state.workspaces.map { workspace in
                    let focus = workspace.desks.first { $0.id == workspace.selectedDesk }?.focus
                    let liveFocus = focus.flatMap { window.containsPane($0) ? $0 : nil }
                    var item = AutomationWorkspace(id: workspace.id, name: workspace.name, directory: workspace.directory.path,
                                               windowID: window.state.id, paneID: liveFocus)
                    item.status = workspace.status ?? "idle"
                    item.desks = workspace.desks.enumerated().map { index, group in
                        AutomationDesk(id: group.id, title: window.deskTitle(group, index: index),
                                        status: group.status ?? "idle", selected: group.id == workspace.selectedDesk,
                                        tabIDs: group.layout.contents.map(\.id))
                    }
                    item.groups = item.desks
                    var tabs: [AutomationTab] = []
                    for (index, layout) in workspace.desks.enumerated() {
                        for pane in layout.layout.panes {
                            for content in pane.tabs {
                                var tab = AutomationTab(id: content.id, title: window.displayTitle(content), status: content.status ?? "idle",
                                                        kind: content.kind, groupID: layout.id)
                                tab.deskID = layout.id
                                tab.layoutID = layout.id
                                tab.paneID = pane.id
                                tab.layoutTitle = window.deskTitle(layout, index: index)
                                tab.layoutStatus = layout.status ?? "idle"
                                tab.selected = pane.selected == content.id
                                tabs.append(tab)
                            }
                        }
                    }
                    item.tabs = tabs
                    return item
                }
            }
            return AutomationReply(success: true, workspaces: items)
        case .openPath:
            guard let path = request.path,
                  let reference = FileReference.resolvePath(path, relativeTo: URL(fileURLWithPath: "/")) else {
                var reply = AutomationReply(success: false, message: "File or directory not found: \(request.path ?? "")")
                reply.code = "INVALID_ARGUMENT"
                return reply
            }
            let url = reference.url
            let directory = url.hasDirectoryPath
            if directory {
                guard reference.line == nil else {
                    return AutomationReply(success: false, message: "A line number requires a file.")
                }
                guard WorkspaceState.usableDirectory(url) else {
                    return AutomationReply(success: false, message: "Unable to access this directory.")
                }
            }
            if windows.isEmpty { newWindow(root: directory ? url : nil) }
            let owner: WorkspaceWindow?
            if let target = request.target { owner = windows.first { $0.containsPane(target) } }
            else { owner = currentWindow }
            guard let owner, owner.acceptsAutomation else { return busy() }
            let reply: AutomationReply
            if directory {
                guard tools[owner.state.id]?.hasUnsavedEdits != true else {
                    return AutomationReply(success: false, message: "Save or discard the open file edits before switching workspaces.")
                }
                let opened = openFolder(url, in: owner)
                reply = AutomationReply(success: opened, message: opened ? nil : "Unable to open workspace.")
            } else {
                let pane = request.target ?? owner.focusedPaneID
                reply = handlePaneAction(.init(action: .fileOpen, target: pane, path: url.path, line: reference.line),
                                         window: owner, pane: pane)
            }
            if reply.success {
                owner.window.makeKeyAndOrderFront(nil)
                NSApp.activate()
            }
            return reply
        case .workspaceNew:
            let path = request.cwd ?? currentWindow?.currentDirectory.path ?? FileManager.default.homeDirectoryForCurrentUser.path
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return AutomationReply(success: false, message: "Workspace directory does not exist.")
            }
            let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            let window = request.target.flatMap { id in windows.first { $0.containsPane(id) } } ?? currentWindow
            let workspace: WorkspaceState
            if let window {
                if tools[window.state.id]?.hasUnsavedEdits == true {
                    return AutomationReply(success: false, message: "Save or discard the open file edits before creating a workspace.")
                }
                guard let created = window.newWorkspace(directory: directory, name: request.name) else {
                    return AutomationReply(success: false, message: "Unable to start workspace terminal.")
                }
                workspace = created
            } else {
                workspace = WorkspaceState(directory: directory, name: request.name)
                let created = createWindow(state: WindowState(workspace: workspace))
                guard created.activeTerminal != nil else {
                    return AutomationReply(success: false, message: "Unable to start workspace terminal.")
                }
                checkpoints.scheduleSave()
            }
            return AutomationReply(success: true, paneID: workspace.desks.first?.focus, workspaceID: workspace.id)
        case .paneSplit, .notify, .fileOpen:
            guard let pane = request.target,
                  let window = windows.first(where: { $0.containsPane(pane) }) else {
                return AutomationReply(success: false, message: "Specify a live pane with --target or NOMOO_PANE_ID.")
            }
            return handlePaneAction(request, window: window, pane: pane)
        }
    }

    private func handlePaneAction(_ request: AutomationRequest, window: WorkspaceWindow, pane: UUID) -> AutomationReply {
        switch request.action {
        case .paneSplit:
            guard let direction = request.direction else {
                return AutomationReply(success: false, message: "Specify a split direction.")
            }
            switch window.splitTerminal(direction == .right ? .sideBySide : .stacked, target: pane) {
            case .success(let id): return AutomationReply(success: true, paneID: id)
            case .failure(let reason): return AutomationReply(success: false, message: reason.rawValue)
            }
        case .notify:
            guard let title = request.title, let status = request.status else {
                return AutomationReply(success: false, message: "Notification needs a title and status.")
            }
            var notice = NoticeRequest("notify")
            notice.tab = pane.uuidString
            notice.title = title
            notice.kind = status.rawValue
            let result = activity.perform(notice)
            return AutomationReply(success: result.success, message:result.message, paneID: pane)
        case .fileOpen:
            guard let path = request.path, path.hasPrefix("/"), FileManager.default.fileExists(atPath: path),
                  let tool = tools[window.state.id] else {
                return AutomationReply(success: false, message: "File does not exist or a full path is required.")
            }
            guard !tool.hasUnsavedEdits else {
                return AutomationReply(success: false, message: "Save or discard the open file edits before opening another file.")
            }
            guard window.focusPane(pane) else {
                return AutomationReply(success: false, message: "Unable to select the target terminal pane.")
            }
            let opened = window.newTab(file: URL(fileURLWithPath: path), line: request.line)
            let shown = opened != nil
            return AutomationReply(success: shown, message: shown ? nil : "Unable to open file.", paneID: opened)
        default:
            return AutomationReply(success: false, message: "Unsupported pane action.")
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps:true)
            if self.activity.jump(id) { self.activityPanel?.dismiss(restore:false) }
            else { self.openNotificationTarget(nil) }
            completionHandler()
        }
    }

    func openNotificationTarget(_ pane: UUID?) {
        NSApp.activate(ignoringOtherApps: true)
        if let pane, core.focusTab(pane) { return }
        showNotice(localized("Terminal pane closed"), details: localized("The notification’s original terminal is no longer available."),
                   standalone: true)
    }
}

// CLI actions are a small allowlist of native, non-modal operations. No key event is synthesized.
private extension NomooApplication {
    func control(_ request: ControlRequest, caller: AutomationServer.Client) async -> AutomationReply {
        do {
            try request.validate()
            let data = try await performControl(request, caller: caller)
            var reply = AutomationReply(success:true)
            reply.payload = try JSONSerialization.data(withJSONObject:data)
            return reply
        } catch {
            let failure = error as? NomooCore.Failure
            var reply = AutomationReply(success:false, message:failure?.message ?? error.localizedDescription)
            reply.code = failure?.code ?? "INVALID_ARGUMENT"
            return reply
        }
    }

    private func canRunAction(_ item: NSMenuItem) -> Bool {
        guard let owner = keyWorkspace, !owner.shutdownPending,
              tools[owner.state.id]?.hasUnsavedEdits != true else { return false }
        return validateMenuItem(item)
    }

    func performControl(_ q: ControlRequest, caller: AutomationServer.Client) async throws -> Any {
        typealias Failure = NomooCore.Failure
        if q.action == "operation.get" { return try lifecycle.get(q.target ?? "") }
        if q.action == "action.list" || q.action == "action.run" {
            let menu = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
            let items = menu.filter { $0.target === self && ApplicationMenu.automatable.contains($0.identifier?.rawValue ?? "") }
            if q.action == "action.list" {
                return items.compactMap { item -> [String:Any]? in
                    guard let id = item.identifier?.rawValue else { return nil }
                    return ["id":id,"title":item.title,"enabled":self.canRunAction(item),
                            "shortcut":NomooShortcuts.display(NomooShortcuts.current[id] ?? "")]
                }
            }
            guard let item = items.first(where: { $0.identifier?.rawValue == q.name }), let action = item.action else {
                throw Failure("UNSUPPORTED","Use nomoo action list for supported foreground actions.")
            }
            let (owner, target) = try core.controlTarget(q, kind:.tab)
            guard owner === keyWorkspace, CoreKind.tab.id(owner.focusedPaneID) == target.id,
                  canRunAction(item) else {
                throw Failure("CONFLICT","A foreground action requires the selected Tab in the key window.")
            }
            guard NSApp.sendAction(action,to:self,from:item) else { throw Failure("CONFLICT","Action unavailable.") }
            return ["id":q.name ?? "","dispatched":true,"target":target.id]
        }
        if q.action == "window.new" {
            guard NSApp.modalWindow == nil else { throw Failure("BUSY","Finish the active dialog first.") }
            newWindow()
            guard let last = windows.last else { throw Failure("CONFLICT","Window unavailable.") }
            return ["id":CoreKind.window.id(last.state.id)]
        }
        if ControlRequest.cycles.contains(q.action) { return try core.cycle(q) }
        if q.action.hasPrefix("window.") {
            let (owner, target) = try core.controlTarget(q,kind:.window)
            guard owner.canPerformCommand(q.action), !owner.shutdownPending else { throw Failure("BUSY","Window unavailable.") }
            if q.action == "window.sidebar" { owner.toggleSidebar() }
            else { owner.window.toggleFullScreen(nil) }
            return ["id":target.id,"sidebarVisible":owner.state.sidebarVisible]
        }
        do { return try await workspaceControl(q, caller: caller) }
        catch let failure as Failure { throw failure }
        catch {
            throw Failure("CONFLICT", "Workspace storage could not be updated. " + error.localizedDescription)
        }
    }

    func workspaceControl(_ q: ControlRequest, caller: AutomationServer.Client) async throws -> Any {
        if q.action == "workspace.history" {
            return try historyEntries().map { entry -> [String: Any] in
                ["id": entry.publicID, "title": entry.workspace.name, "desks": entry.workspace.desks.count,
                 "inMemory": entry.inMemory, "running": entry.running]
            }
        }
        typealias Failure = NomooCore.Failure
        guard canSave, NSApp.modalWindow == nil else { throw Failure("BUSY","Finish the current dialog or check workspace storage.") }
        let owner: WorkspaceWindow?
        let workspace: WorkspaceState
        let id: UUID
        let erasing = q.action == "workspace.delete"
        if erasing || q.action == "workspace.reopen" {
            guard let raw = q.target, let savedID = CoreKind.workspace.decode(raw),
                  let record = try closedWorkspaces().first(where: { $0.id == savedID }) else {
                throw Failure("TARGET_GONE","Use the full ID of a closed workspace.")
            }
            id = savedID
            owner = windows.first { $0.archived[id] != nil }
            workspace = owner?.archived[id] ?? record
            if !erasing {
                if let window = owner ?? currentWindow, !window.acceptsAutomation {
                    throw Failure("BUSY","Window already has a pending operation.")
                }
                if let window = owner ?? currentWindow, q.focus,
                   tools[window.state.id]?.hasUnsavedEdits == true {
                    throw Failure("CONFLICT","Resolve pending edits or dialogs before focusing this workspace.")
                }
                let reusedSessions = owner?.hasRunningSessions(in: workspace) ?? false
                let destination = try await restoreWorkspace(workspace, focus: q.focus)
                refreshHistory()
                return ["id":CoreKind.workspace.id(id),"windowId":CoreKind.window.id(destination.state.id),
                        "reusedSessions":reusedSessions,"focused":q.focus && destination.state.selectedWorkspace == id]
            }
        } else {
            guard let kind = CoreKind(rawValue:String(q.action.prefix(while:{ $0 != "." }))) else {
                throw Failure("INVALID_ARGUMENT","Missing object kind.")
            }
            let (window,item) = try core.controlTarget(q,kind:kind)
            guard let target = kind.decode(item.id), let parent = item.reference(.workspace),
                  let current = window.state.workspaces.first(where:{ CoreKind.workspace.id($0.id) == parent }) else {
                throw Failure("TARGET_GONE","Target no longer exists.")
            }
            owner = window
            workspace = current
            id = target
        }
        guard owner?.shutdownPending != true, owner?.window.attachedSheet == nil else {
            throw Failure("BUSY","Window already has a pending operation.")
        }
        let scope = try RemovalScope(action:q.action,id:id,item:workspace,window:owner)
        if q.dryRun { return q.action == "workspace.close" ? scope.details : lifecycle.preview(scope) }
        guard !persistence.committingLayout, !erasing || !windows.contains(where: \.shutdownPending) else {
            throw Failure("BUSY", "Finish the pending workspace operation first.")
        }
        if let owner, scope.removeWorkspace, owner.state.selectedWorkspace == workspace.id,
           tools[owner.state.id]?.canCloseWithoutPrompt() == false {
            throw Failure("CONFLICT","Save the file tools document before closing.")
        }
        if q.action == "workspace.close" {
            guard let owner else { throw Failure("TARGET_GONE", "Workspace is no longer open.") }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                owner.archiveWorkspace(id, validate: { [self] in
                    guard caller.isCurrent else { throw Failure("TIMEOUT", "Archive request expired.") }
                    guard !terminating, NSApp.modalWindow == nil, owner.window.attachedSheet == nil,
                          owner.state.selectedWorkspace != id || tools[owner.state.id]?.canCloseWithoutPrompt() != false
                    else { throw Failure("CONFLICT", "Window changed while saving the workspace.") }
                }, completion: { continuation.resume(with: $0) })
            }
            return ["id":scope.target,"archived":true]
        }
        return try lifecycle.remove(q, scope: scope, target: id, workspace: workspace, owner: owner,
                                    checkpoints: checkpoints, erase: eraseArchived)
    }
}
