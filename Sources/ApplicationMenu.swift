import AppKit

/// The menu owns order, grouping and native responder actions. Titles and
/// shortcuts come from the same catalog used by Settings and the CLI.
@MainActor
enum ApplicationMenu {
    private static let groups: [(String, [[String]])] = [
        ("Nomoo", [["about", "manualUpdate"], ["newWindow"],
                   ["showSettings", "shortcutSettings", "reloadSettings"], ["services"],
                   ["hide", "hideOthers", "showAll"], ["terminate"]]),
        ("File", [["chooseFile", "showFiles"], ["save", "toggleEditing", "preview", "outline", "panelLine"],
                  ["revealFile", "openExternal", "chooseExternal"], ["closeFocusedItem", "closeTools", "closeWindow"]]),
        ("Edit", [["undo", "redo"], ["cut", "copy", "paste", "selectAll"],
                  ["find", "findNext", "findPrevious"]]),
        ("View", [["toggleFullScreen", "zoomIn", "zoomOut", "zoomReset"]]),
        ("Workspace", [["chooseWorkspace", "newWorkspaceFromFolder", "setRoot"],
                       ["toggleWorkspace", "renameWorkspace", "showHistory", "closeWorkspace"],
                       ["previousWorkspace", "nextWorkspace", "toggleSidebar"],
                       ["showActivity", "jumpToUnread"]]),
        ("Desk", [["newDesk", "renameDesk", "toggleDeskDisclosure", "toggleDesk", "deleteDesk"],
                  ["newTab", "renameTab", "tabStatus", "sendNotice", "editTab"],
                  ["splitRight", "splitDown", "nextPane", "previousPane", "paneLeft",
                   "paneRight", "paneUp", "paneDown"],
                  ["previousDesk", "nextDesk", "previousTab", "nextTab"]]),
        ("Navigate", [["commands", "recentFiles", "quickFileKey", "quickFile"],
                      ["lastLocation", "goBack", "goForward"]]),
        ("Window", [["minimize", "windowZoom"], ["bringAllToFront"]]),
        ("Help", [["userGuide", "openConfigFolder"], ["projectPage", "feedback", "copyDiagnostics"]])
    ]

    private static let responderActions: [String: Selector] = [
        "terminate": #selector(NSApplication.terminate(_:)),
        "hide": #selector(NSApplication.hide(_:)),
        "hideOthers": #selector(NSApplication.hideOtherApplications(_:)),
        "showAll": #selector(NSApplication.unhideAllApplications(_:)),
        "minimize": #selector(NSWindow.performMiniaturize(_:)),
        "windowZoom": #selector(NSWindow.performZoom(_:)),
        "closeWindow": #selector(NSWindow.performClose(_:)),
        "bringAllToFront": #selector(NSApplication.arrangeInFront(_:)),
        "undo": Selector(("undo:")), "redo": Selector(("redo:")),
        "cut": #selector(NSText.cut(_:)), "copy": #selector(NSText.copy(_:)),
        "paste": #selector(NSText.paste(_:)), "selectAll": #selector(NSText.selectAll(_:))
    ]

    // AppKit's fixed shortcuts are reserved in NomooShortcuts.systemKeys.
    private static let systemItems = ["hide": ("Hide Nomoo", "h"), "minimize": ("Minimize", "m")]
    static let findActions: [String: NSTextFinder.Action] = [
        "find": .showFindInterface, "findNext": .nextMatch, "findPrevious": .previousMatch
    ]

    // New menu items are never implicitly exposed through action run.
    static let automatable: Set<String> = [
        "toggleSidebar", "previousWorkspace", "nextWorkspace", "previousDesk", "nextDesk",
        "previousPane", "nextPane", "paneLeft", "paneRight", "paneUp", "paneDown", "previousTab", "nextTab",
        "toggleWorkspace", "toggleDeskDisclosure", "toggleDesk", "newDesk", "newTab", "splitRight", "splitDown", "showActivity",
        "showHistory", "showSettings", "shortcutSettings", "jumpToUnread", "commands", "recentFiles",
        "quickFileKey", "toggleFullScreen"
    ]

    static func make(target: AnyObject, action: Selector) -> NSMenu {
        let bar = NSMenu()
        for (title, sections) in groups {
            let parent = NSMenuItem()
            parent.identifier = .init(title)
            let menu = NSMenu(title: localized(title))
            parent.submenu = menu
            bar.addItem(parent)
            for (index, section) in sections.enumerated() {
                if index > 0 { menu.addItem(.separator()) }
                for id in section {
                    if id == "services" {
                        let services = menu.addItem(withTitle: localized("Services"), action: nil, keyEquivalent: "")
                        services.identifier = .init(id)
                        services.submenu = NSMenu(title: services.title)
                        continue
                    }
                    if id == "quickFile" {
                        guard let key = NomooShortcuts.current[id], !key.isEmpty else { continue }
                        if key == "double-shift" {
                            menu.items.last?.title += "   " + NomooShortcuts.display(key)
                            continue
                        }
                    }
                    let selector = responderActions[id]
                    let system = systemItems[id]
                    let item = menu.addItem(withTitle: localized(system?.0 ?? NomooShortcuts.titles[id]!),
                                            action: selector ?? action, keyEquivalent: system?.1 ?? "")
                    item.identifier = .init(id)
                    if selector == nil { item.target = target }
                    if let find = findActions[id] { item.tag = find.rawValue }
                    if system == nil { NomooShortcuts.apply(id, to: item) }
                }
            }
        }
        return bar
    }

    static func install(target: AnyObject, action: Selector) {
        let bar = make(target: target, action: action)
        NSApp.mainMenu = bar
        NSApp.servicesMenu = bar.items.first?.submenu?.items.first { $0.identifier?.rawValue == "services" }?.submenu
        NSApp.windowsMenu = bar.items.first { $0.identifier?.rawValue == "Window" }?.submenu
        NSApp.helpMenu = bar.items.first { $0.identifier?.rawValue == "Help" }?.submenu
    }
}
