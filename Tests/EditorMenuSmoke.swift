import AppKit
import UserNotifications
import WebKit

@main
@MainActor
final class EditorMenuSmoke: NSObject {
    private var actions = [String]()
    @objc private func invoke(_ item: NSMenuItem) { actions.append(item.identifier!.rawValue) }

    static func main() throws {
        _ = NSApplication.shared
        AppLanguage.current = CommandLine.arguments.contains("--zh") ? .chinese : .english
        let probe = EditorMenuSmoke()
        let frame = NSRect(x:0, y:0, width:640, height:480)
        let window = NSWindow(contentRect:frame,styleMask:[.titled],backing:.buffered,defer:false)
        let container = window.contentView!
        let host = MonacoHost(container:container)
        let fixture = Bundle.main.bundleURL.appendingPathComponent("fixture.swift")
        let pane = DocumentPane(document:try FileDocument(url:fixture), frame:frame, host:host, isMarkdown:false, line:nil)
        container.addSubview(pane)
        pane.setPresented(true)
        let web = host.web!
        window.makeFirstResponder(web)
        let action = #selector(invoke(_:))
        ApplicationMenu.install(target: probe, action: action)
        let bar = NSApp.mainMenu!
        let items = bar.items.compactMap(\.submenu).flatMap(\.items)
        let identifiers = items.compactMap { $0.identifier?.rawValue }
        precondition(Set(identifiers).count == identifiers.count)
        precondition(ApplicationMenu.automatable.isSubset(of: identifiers))
        precondition(NSApp.windowsMenu?.title == localized("Window") && NSApp.helpMenu?.title == localized("Help"))
        precondition(NSApp.servicesMenu != nil)
        func item(_ id: String) -> NSMenuItem { items.first { $0.identifier?.rawValue == id }! }
        for id in ["chooseFile", "save", "closeFocusedItem", "closeWindow"] {
            precondition(item(id).menu?.title == localized("File"))
        }
        precondition(item("hide").action == #selector(NSApplication.hide(_:)) && item("hide").keyEquivalent == "h")
        precondition(item("minimize").action == #selector(NSWindow.performMiniaturize(_:)) && item("minimize").keyEquivalent == "m")
        precondition(item("closeWindow").action == #selector(NSWindow.performClose(_:)))
        precondition(item("closeFocusedItem").keyEquivalent == "w" && item("closeTools").keyEquivalent == "w")
        precondition(item("find").target === probe && item("findNext").keyEquivalent == "g")
        precondition(item("findPrevious").keyEquivalentModifierMask == [.shift, .command])
        precondition(item("userGuide").title == localized("Nomoo User Guide"))
        let info = ApplicationInfo(["CFBundleShortVersionString":"0.3.0", "CFBundleVersion":"9",
                                    "NomooGhosttyVersion":"1.4.0", "NomooBuildChannel":"test",
                                    "NomooProjectURL":"https://github.com/example/project", "PrivatePath":"/private/fixture"])
        precondition(info.diagnostics.contains("0.3.0 (9)") && !info.diagnostics.contains("/private"))
        precondition(info.link(for: "manualUpdate")?.lastPathComponent == "releases")
        precondition(ApplicationInfo(["NomooProjectURL":"file:///tmp/project"]).project == nil)
        precondition(ApplicationInfo([:]).link(for: "feedback") == nil)
        let guide = ApplicationHelp(page: .guide, info: info, useExternal: false) { _ in }
        func guideText(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            for child in view.subviews {
                if let text = guideText(child) { return text }
            }
            return nil
        }
        let text = guideText(guide.contentView!)!
        precondition(text.string.contains(localized("Open in Tab")) && text.string.contains("nomoo README.md:12"))
        let before = text.string
        guide.refresh(useExternal: true)
        precondition(text.string != before && text.string.contains(localized("Open in Tab")))
        let keys: [(String,UInt16,NSEvent.ModifierFlags)] = [
            ("d",2,.command),("d",2,[.shift,.command]),("-",27,.command),("0",29,.command),("+",24,[.command,.shift])
        ]
        let settings = AppearanceSettings(target:probe,choose:action,clear:action,importTheme:action,resetTheme:action)
        func controls(_ view:NSView) -> [NSControl] {
            (view as? NSControl).map { [$0] } ?? view.subviews.flatMap { controls($0) }
        }
        let ui = controls(settings.window.contentView!)
        for file in ["settings.jsonc", "ghostty.conf"] {
            let button = ui.compactMap { $0 as? NSButton }.first { $0.title == file + "…" }
            precondition(button?.toolTip == "~/.config/nomoo-dev/\(file)")
        }
        let reloads = ui.compactMap { $0 as? NSButton }.filter { $0.title == localized("Reload Config") }
        precondition(reloads.count == 4 && reloads.allSatisfy { $0.toolTip == $0.title + " (⇧⌘,)" })
        NomooShortcuts.current["reloadSettings"] = "ctrl+alt+cmd+r"
        precondition(reloads.allSatisfy { $0.toolTip == $0.title + " (⌃⌥⌘R)" })
        NomooShortcuts.current = NomooShortcuts.defaults
        precondition(reloads.allSatisfy { $0.toolTip == $0.title + " (⇧⌘,)" })
        var general = GeneralPreferences()
        general.shutdownSeconds = 7
        settings.syncGeneral(general)
        let timeout = ui.first { $0.identifier?.rawValue == "shutdownSeconds" } as! NSPopUpButton
        precondition(timeout.title == localized("%d seconds", 7))
        settings.onGeneral = { general = $0 }
        let other = ui.first { $0.action == timeout.action && $0 !== timeout }!
        other.sendAction(other.action, to: other.target)
        precondition(general.shutdownSeconds == 7)
        print("PASS custom shutdown duration survives unrelated changes")
        let autoCollapse = ui.first { $0.identifier?.rawValue == "autoCollapseSingleVisibleTab" } as! NSButton
        let inlineTab = ui.first { $0.identifier?.rawValue == "inlineSingleVisibleTab" } as! NSButton
        precondition(autoCollapse.state == .on && inlineTab.state == .on)
        let legacy = fixture.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data(#"{"general":{"showHints":false}}"#.utf8).write(to: legacy.appendingPathComponent("settings.json"))
        let oldSettings = try SettingsFile(directory: legacy, legacy: legacy, preferences: GeneralPreferences(), isolated: true)
        let imported = oldSettings.value.preferences(nil)
        precondition(!imported.showHints && imported.autoCollapseSingleVisibleTab && imported.inlineSingleVisibleTab)
        settings.syncGeneral(imported)
        for button in [autoCollapse, inlineTab, autoCollapse, inlineTab] {
            let previous = button.state
            button.performClick(nil)
            precondition(button.state != previous)
            try oldSettings.update { $0.setPreferences(general) }
            let saved = try SettingsFile(directory: legacy).value.preferences(nil)
            precondition(!saved.showHints)
            precondition(saved.autoCollapseSingleVisibleTab == (autoCollapse.state == .on))
            precondition(saved.inlineSingleVisibleTab == (inlineTab.state == .on))
        }
        print("PASS independent Desk preferences, legacy defaults and settings reload")
        let sections = ui.compactMap { $0 as? NSSegmentedControl }
        let top = sections.first { $0.segmentCount == 5 }!
        func checkPage() {
            let content = settings.window.contentView!
            content.layoutSubtreeIfNeeded()
            let visible = ui.filter { !$0.isHiddenOrHasHiddenAncestor }
            for control in visible {
                let rect = content.convert(control.bounds, from:control)
                precondition(content.bounds.insetBy(dx:-1,dy:-1).contains(rect), "Outside editor panel: \(control) \(rect)")
            }
        }
        let access = ui.first { $0.identifier?.rawValue == "notificationAccess" } as! NSTextField
        for (status,name) in [(UNAuthorizationStatus.denied,"Denied by macOS"), (.authorized,"Allowed by macOS"),
                              (.notDetermined,"Not requested"), (.provisional,"Quiet delivery")] {
            settings.showNotificationAccess(status,alerts:.enabled)
            precondition(access.stringValue == localized(name))
            checkPage()
        }
        settings.showNotificationAccess(.authorized,alerts:.disabled)
        precondition(access.stringValue == localized("Alerts disabled"))
        checkPage()
        top.selectedSegment = 4
        top.sendAction(top.action,to:top.target)
        settings.syncEditor(EditorPreferences())
        checkPage()
        let file = fixture.deletingLastPathComponent().appendingPathComponent("monaco.jsonc")
        var model = EditorPreferences()
        settings.onEditorChange = { value in
            try! value.save(file)
            model = try! EditorPreferences.load(file)
            settings.syncEditor(model)
            MonacoHost.configure(model)
        }
        func formatter(in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, !text.isFieldEditor { return text }
            return view.subviews.lazy.compactMap { formatter(in: $0) }.first
        }
        let draft = formatter(in: settings.window.contentView!)!
        draft.string = "swift = swift-format"
        let size = ui.first { $0.identifier?.rawValue == "editor.tabSize" } as! NSPopUpButton
        size.selectItem(withTitle:"2")
        size.sendAction(size.action,to:size.target)
        precondition(model.settings["editor.tabSize"] as? Int == 2)
        precondition(draft.string == "swift = swift-format" && model.formatterCommands.isEmpty)
        let shortcuts = sections.first { $0.segmentCount == 2 }!
        shortcuts.selectedSegment = 1
        shortcuts.sendAction(shortcuts.action,to:shortcuts.target)
        checkPage()
        top.selectedSegment = 3
        top.sendAction(top.action,to:top.target)
        let group = ui.compactMap { $0 as? NSPopUpButton }.first { !$0.isHiddenOrHasHiddenAncestor }!
        for index in 0..<group.numberOfItems {
            group.selectItem(at:index)
            group.sendAction(group.action,to:group.target)
            checkPage()
        }
        let fields = ui.compactMap { ($0 as? NSTextField)?.identifier?.rawValue }
        for id in NomooShortcuts.defaults.keys {
            precondition(fields.filter { $0 == id }.count == 1, "Missing or duplicate shortcut \(id)")
        }
        for id in EditorPreferences.commands {
            let field = NomooShortcuts.defaults[id] == nil ? id : "editor." + id
            precondition(fields.filter { $0 == field }.count == 1, "Missing or duplicate shortcut \(field)")
        }
        let directory = file.deletingLastPathComponent()
        func loadSettings() throws -> SettingsFile {
            try SettingsFile(directory:directory,legacy:directory,preferences:GeneralPreferences(),isolated:true)
        }
        let store = try loadSettings()
        settings.onShortcutChange = { keys in
            try! store.update { $0.shortcuts = keys }
            NomooShortcuts.current = try! loadSettings().value.shortcuts
            model.reservedKeys = NomooShortcuts.reserved(keys)
            settings.syncEditor(model)
        }
        let split = ui.first { $0.identifier?.rawValue == "splitRight" } as! NSTextField
        for value in ["cmd+alt+r","cmd+d"] {
            split.stringValue = value
            split.sendAction(split.action,to:split.target)
            let updated = ApplicationMenu.make(target:probe,action:action)
            let item = updated.items.compactMap(\.submenu).flatMap(\.items).first { $0.identifier?.rawValue == "splitRight" }!
            precondition(item.keyEquivalent == String(value.last!))
        }
        let keyField = ui.first { $0.identifier?.rawValue == "editor.action.copyLinesDownAction" } as! NSTextField
        keyField.stringValue = "ctrl+alt+d"
        keyField.sendAction(keyField.action,to:keyField.target)
        precondition(model.bindings.first?["key"] == "ctrl+alt+d")
        let undo = ui.first { $0.identifier?.rawValue == "editor.undo" } as! NSTextField
        for key in ["ctrl+alt+u", ""] {
            undo.stringValue = key
            undo.sendAction(undo.action, to: undo.target)
            precondition((model.bindings.first { $0["command"] == "undo" }?["key"] ?? "") == key)
            precondition(NomooShortcuts.current["undo"] == "cmd+z")
        }
        precondition(draft.string == "swift = swift-format")
        print("PASS native editor controls, formatter draft and file round trip")
        let rules = ["cmd+d","shift+cmd+d","cmd+-","cmd+0","ctrl+alt+d"].map {
            ["key":$0,"command":"editor.action.copyLinesDownAction"]
        }
        let custom = EditorPreferences(["editor.tabSize":2,"editor.detectIndentation":false],rules)
        precondition(custom.bindings.count == 1 && custom.skipped == 4)
        for profile in [EditorPreferences(),custom,EditorPreferences()] {
            MonacoHost.configure(profile)
            let expected = profile.settings["editor.tabSize"] as! Int
            var observed = 0
            let deadline = Date().addingTimeInterval(6)
            while observed != expected && Date() < deadline {
                if !web.isLoading {
                    web.evaluateJavaScript("globalThis.nomoo?.editor('\(pane.codeID)')?.getModel()?.getOptions().tabSize") { result,_ in
                        observed = result as? Int ?? 0
                    }
                }
                RunLoop.current.run(until:Date().addingTimeInterval(0.02))
            }
            precondition(observed == expected, "Monaco settings did not update")
            probe.actions.removeAll()
            for (key,code,flags) in keys {
                let input = CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true)!
                input.flags = flags.contains(.shift) ? [.maskCommand,.maskShift] : .maskCommand
                let event = NSEvent(cgEvent:input)!
                precondition(!web.performKeyEquivalent(with:event))
                precondition(bar.performKeyEquivalent(with:event), "native menu missed \(key) \(flags.rawValue)")
            }
            precondition(probe.actions == ["splitRight","splitDown","zoomOut","zoomReset","zoomIn"], "actions \(probe.actions)")
        }
        print("PASS WebView and native split/zoom menu dispatch before changes, after changes and after reset")
    }
}
