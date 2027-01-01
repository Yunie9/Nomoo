import AppKit
import WebKit
import UserNotifications
import Darwin
import GhosttyKit

@main
@MainActor
private final class WorkspaceSmoke: NSObject, NSApplicationDelegate {
    private let root: URL
    private let report: URL
    private let agentFixture: AgentFixture?
    private let grid: Bool
    private let visibility: Bool
    private var engine: TerminalEngine?
    private var controller: WorkspaceWindow?
    private let filesPanel = FileToolsController(includeOtherApps:false)
    private var results: [String] = []
    private weak var terminalUnderTest: TerminalView?
    private var quitRequest: ((NSApplication) -> NSApplication.TerminateReply)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitRequest?(sender) ?? .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if quitRequest != nil { finish(false) }
    }

    init(root: URL, report: URL, agentFixture: AgentFixture?, grid: Bool, visibility: Bool) {
        self.root = root
        self.report = report
        self.agentFixture = agentFixture
        self.grid = grid
        self.visibility = visibility
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let config = Bundle.main.url(forResource: "m0", withExtension: "ghostty"),
              let engine = TerminalEngine(configPath: config.path) else { finish(false) }
        self.engine = engine
        if CommandLine.arguments.last == "--mac-integration" {
            Task { @MainActor in
                do { try await checkMacIntegration(engine, notification); finish(true) }
                catch { results.append("integration_error=\(error)"); finish(false) }
            }
            return
        }
        if CommandLine.arguments.last == "--settings" || CommandLine.arguments.last == "--config-reload" {
            do { try checkSettings(engine, notification) }
            catch { results.append("settings_error=\(error)"); finish(false) }
            return
        }
        let workspace = WorkspaceState(directory: root, name: grid ? "Grid 1" : nil)
        let shell: String
        if CommandLine.arguments.last == "--clear" {
            let store = WorkspaceStore(url: root.appendingPathComponent("clear.json"))
            guard let dir = try? store.prepareZsh(UUID()) else { finish(false) }
            let wrapper = """
            zle -A clear-screen test-original-clear
            function test-clear() { zle test-original-clear }
            zle -N clear-screen test-clear
            """
            do { try wrapper.write(to: root.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8) }
            catch { finish(false) }
            shell = "/usr/bin/env -u NOMOO_ORIGINAL_ZDOTDIR HOME=\(Self.quoteVisibilityShell(root.path)) ZDOTDIR=\(Self.quoteVisibilityShell(dir.path)) /bin/zsh -i"
        } else if visibility {
            guard let executable = Bundle.main.executablePath else { finish(false) }
            shell = "/usr/bin/env \(Self.quoteVisibilityShell(executable)) --visibility-pty"
        } else {
            shell = grid ? "/usr/bin/env -u HISTFILE /bin/zsh -f -i" : "/bin/zsh -f -i"
        }
        let window = WorkspaceWindow(state: WindowState(workspace: workspace), engine: engine,
                                     socketPath: nil, shellCommand: shell)
        controller = window
        window.fileBrowser = filesPanel
        window.show()
        NSApp.activate(ignoringOtherApps: true)
        guard let original = window.activeTerminal else { finish(false) }

        terminalUnderTest = original
        if CommandLine.arguments.last == "--file-io" {
            Task { await checkFileIO(window, original) }
            return
        }
        if CommandLine.arguments.last == "--lifetime" {
            checkLifetime(window, original)
            return
        }
        if CommandLine.arguments.last == "--closing-edits" {
            checkEditsDuringClose(window, original)
            return
        }
        if CommandLine.arguments.last == "--editor-close" {
            Task { await checkEditorClose(window, original) }
            return
        }
        if CommandLine.arguments.last == "--terminal-search" {
            Task { await checkTerminalSearch(window, original) }
            return
        }
        if CommandLine.arguments.last == "--close-recovery" {
            Task { await checkCloseRecovery(window, original) }
            return
        }
        if CommandLine.arguments.last == "--tool-tabs" {
            Task { await checkToolTabs(window, original) }
            return
        }
        if CommandLine.arguments.last == "--split-guards" {
            checkSplitGuards(window, original)
            finish(true)
        }
        if CommandLine.arguments.last == "--buttons" {
            // Reparenting an already loaded Quick Look tab must not put its toolbar
            // under the split header or leave an empty band after merging.
            let frame = NSRect(x: 0, y: 0, width: 320, height: 200)
            let target = SplitTarget(frame: frame)
            let strip = TabStrip(frame: .zero)
            target.addSubview(strip)
            target.strip = strip
            guard let preview = SystemFilePreview(file: self.root.appendingPathComponent("sample.pdf"),
                                                  result: .failure(FileDocument.OpenError.notUTF8), frame: frame)
            else { finish(false) }
            target.addSubview(preview)
            target.layoutSubtreeIfNeeded()
            guard preview.frame.maxY == frame.height - 30 else { finish(false) }
            target.showHeader(false)
            guard preview.frame == frame else { finish(false) }
            results.append("quicklook_header_geometry=true")
            guard let root = window.window.contentView,
                  let list = root.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? SidebarTable }).first
            else { finish(false) }
            let first = window.focusedPaneID
            func click(_ cell:SidebarCell, _ label:String) {
                cell.setHovered(true)
                cell.layoutSubtreeIfNeeded()
                guard let button = cell.actions.first(where: { $0.accessibilityLabel() == label }), !button.isHidden else { self.finish(false) }
                button.performClick(nil)
            }
            func row(_ index:Int) -> SidebarCell {
                window.window.layoutIfNeeded()
                guard let cell = list.view(atColumn:0,row:index,makeIfNecessary:true) as? SidebarCell,
                      cell.statusIcon != nil else { self.finish(false) }
                return cell
            }
            let deskID = window.state.workspaces[0].desks[0].id
            guard window.updateItem(first, title: "Review", status: nil),
                  window.updateItem(deskID, title: "Review", status: nil),
                  row(1).inlineTabID == first, row(1).singleTabTitle == nil,
                  row(1).textField?.stringValue == "Review",
                  row(1).indicatorHelp?.contains(localized("Tab") + " · Review") == true
            else { finish(false) }
            results.append("inline_shared_caption=true")
            let footerButtons = root.subviews.compactMap { $0 as? NSButton }
            guard let activity = footerButtons.first(where:{ $0.title == localized("Activity") }),
                  activity.toolTip == localized("Activity") + " (⇧⌘A)",
                  row(0).actions.contains(where:{ $0.toolTip == localized("New Desk") + " (⇧⌘T)" }),
                  row(1).actions.contains(where:{ $0.toolTip == localized("New Tab") + " (⌘T)" })
            else { finish(false) }
            let originalKeys = NomooShortcuts.current
            guard let changedKeys = try? NomooShortcuts.validated(["showActivity":"ctrl+shift+cmd+down","newTab":""])
            else { finish(false) }
            NomooShortcuts.current = changedKeys
            guard activity.toolTip == localized("Activity") + " (⌃⇧⌘↓)",
                  row(1).actions.contains(where:{ $0.toolTip == localized("New Tab") })
            else { finish(false) }
            NomooShortcuts.current = originalKeys
            results.append("shortcut_hints=footer,sidebar,rebind,unbind")
            var footers = 0
            window.showHistory = { footers += 1 }
            window.showSettings = { footers += 1 }
            window.showActivity = { footers += 1 }
            for case let button as NSButton in root.subviews where !button.isHidden { button.performClick(nil) }
            guard footers == 3 else { finish(false) }
            for index in 0...1 {
                guard let menu = list.actionsForRow?(index),
                      let choices = menu.item(withTitle:localized("Status"))?.submenu,
                      choices.indexOfItem(withTitle:localized("Waiting")) >= 0 else { finish(false) }
                choices.performActionForItem(at:choices.indexOfItem(withTitle:localized("Waiting")))
            }
            let desk = window.state.workspaces[0].desks[0]
            guard list.numberOfRows == 2, window.state.workspaces[0].status == "waiting",
                  desk.status == "waiting", desk.layout.contents[0].status == nil,
                  row(1).singleTabStatusButton == nil,
                  let deskMenu = list.actionsForRow?(1),
                  let tabMenu = deskMenu.items.first(where: { $0.title.hasPrefix(localized("Tab")) })?.submenu,
                  tabMenu.item(withTitle: localized("Rename")) != nil,
                  tabMenu.item(withTitle: localized("Send notification…")) != nil,
                  let status = tabMenu.item(withTitle: localized("Status"))?.submenu,
                  status.indexOfItem(withTitle: localized("Waiting")) >= 0 else { finish(false) }
            status.performActionForItem(at: status.indexOfItem(withTitle: localized("Waiting")))
            guard window.state.workspaces[0].desks[0].layout.contents[0].status == "waiting",
                  row(1).statusIcon?.identifier?.rawValue == desk.id.uuidString,
                  row(1).statusBadge?.identifier?.rawValue == desk.id.uuidString,
                  row(1).singleTabStatusButton?.identifier?.rawValue == first.uuidString else { finish(false) }
            guard row(1).singleTabTitle == nil,
                  window.updateItem(deskID, title: "Desk", status: nil) else { finish(false) }
            click(row(0),localized("New Desk"))
            window.markUnread(first)
            guard window.state.workspaces[0].desks.count == 2, list.numberOfRows == 3,
                  row(1).unreadDot?.isHidden == false, row(1).singleTabStatusButton != nil else { finish(false) }
            guard let sidebar = root as? WorkspaceContentView else { finish(false) }
            let previousWidth = sidebar.preferredWidth
            sidebar.preferredWidth = 180
            sidebar.needsLayout = true
            let merged = row(1)
            merged.setHovered(true)
            window.window.layoutIfNeeded()
            guard let label = sidebar.subviews.first(where: { $0.identifier?.rawValue == "developmentLabel" }) as? NSTextField,
                  label.stringValue == "DEV", !label.isHidden,
                  label.frame.width >= label.fittingSize.width, label.frame.maxX <= 180 - 72,
                  sidebar.hitTest(NSPoint(x: label.frame.midX, y: label.frame.midY)) is WindowDragArea
            else { finish(false) }
            window.toggleSidebar()
            window.window.layoutIfNeeded()
            guard label.isHidden,
                  let strip = sidebar.subviews.compactMap({ $0 as? TabStrip }).first,
                  strip.frame.minX == window.window.tabHeaderLeadingInset + 6,
                  strip.frame.minX < 110 else { finish(false) }
            window.toggleSidebar()
            window.window.layoutIfNeeded()
            guard !label.isHidden else { finish(false) }
            results.append("dev=label,narrow,drag,hide,restore")
            guard let more = merged.moreButton, !more.isHidden, more.action != nil,
                  merged.disclosure?.isHidden == false, merged.regularTabsButton == nil,
                  let deskBadge = merged.statusBadge, let tabBadge = merged.singleTabStatusButton,
                  let subtitle = merged.singleTabTitle, let dot = merged.unreadDot,
                  deskBadge.frame.maxX <= tabBadge.frame.minX, tabBadge.frame.maxX <= subtitle.frame.minX,
                  subtitle.frame.width > 0, subtitle.frame.maxX <= dot.frame.minX,
                  merged.bounds.contains(dot.convert(dot.bounds, to: merged)),
                  list.actionsForRow?(1)?.item(withTitle: localized("New Tab")) != nil
            else { finish(false) }
            merged.setHovered(false)
            sidebar.preferredWidth = 320
            sidebar.needsLayout = true
            click(row(1),localized("New Tab"))
            guard window.state.workspaces[0].desks[0].layout.contents.count == 2,
                  row(1).inlineTabID == nil, row(1).singleTabStatusButton == nil,
                  row(2).statusIcon?.identifier?.rawValue == first.uuidString,
                  window.focusedPaneID != first else { finish(false) }
            self.results.append("single_tab=desk-actions,tab-submenu,status,unread,split-rows")
            self.results.append("mouse=footer,status,newDesk,newTab")
            let center = ActivityCenter()
            center.testMode = true
            center.windows = { [weak window] in window.map { [$0] } ?? [] }
            let statuses = center.statuses()
            guard statuses.map(\.type) == [.workspace, .desk, .tab],
                  let tabStatus = statuses.last, tabStatus.id == CoreKind.tab.id(first),
                  tabStatus.tabKind == "terminal", tabStatus.title == "Review",
                  tabStatus.parentPath == window.state.workspaces[0].name + "  /  Desk",
                  tabStatus.path == tabStatus.parentPath + "  /  Review" else { finish(false) }
            results.append("status_context=workspace,desk,tab")
            window.didEnter = { [weak center] id in center?.userEntered(id) }
            var q = NoticeRequest("notify")
            q.tab = first.uuidString
            q.title = "Review"
            q.kind = "waiting"
            guard center.perform(q).success else { finish(false) }
            func headers(_ view:NSView) -> [SidebarCell] {
                guard !view.isHidden, view !== list else { return [] }
                if let cell = view as? SidebarCell { return [cell] }
                return view.subviews.flatMap { headers($0) }
            }
            window.window.layoutIfNeeded()
            func firstHeader() -> TabHeader? {
                headers(root).compactMap { $0 as? TabHeader }.first { $0.tabID == first }
            }
            guard let header = firstHeader(), header.imageView?.image != nil,
                  header.statusBadge == nil, header.unreadDot == nil,
                  header.toolTip?.contains(localized("Waiting")) == false,
                  row(0).statusBadge != nil, row(1).statusBadge != nil,
                  row(1).statusBadge !== row(1).statusIcon,
                  let badge = row(2).statusBadge, badge === row(2).statusIcon,
                  let unread = row(2).unreadDot, !unread.isHidden, !badge.isHidden,
                  badge.image != nil, badge.contentTintColor == .systemOrange,
                  badge.toolTip?.contains(localized("Waiting")) == true,
                  let title = row(2).textField?.stringValue,
                  !title.contains("waiting"), !title.contains("●") else { finish(false) }
            sidebar.preferredWidth = 180
            sidebar.needsLayout = true
            let narrow = row(2)
            narrow.setHovered(true)
            window.window.layoutIfNeeded()
            guard let icon = narrow.statusIcon, let label = narrow.textField, let dot = narrow.unreadDot,
                  let edit = narrow.tabRenameButton, !edit.isHidden,
                  icon.frame.maxX <= label.frame.minX, label.frame.width > 0,
                  label.frame.maxX <= dot.frame.minX, dot.frame.width >= 6,
                  dot.frame.maxX <= edit.frame.minX else { finish(false) }
            narrow.setHovered(false)
            sidebar.preferredWidth = previousWidth
            sidebar.needsLayout = true
            guard window.updateItem(first, title: nil, status: ""),
                  row(2).statusBadge == nil, row(2).statusIcon?.image != nil,
                  row(2).statusIcon?.contentTintColor == .secondaryLabelColor, row(2).unreadDot != nil,
                  window.updateItem(first, title: nil, status: "waiting"),
                  row(2).statusIcon?.contentTintColor == .systemOrange, row(2).unreadDot != nil
            else { finish(false) }
            results.append("sidebar_compact_status_hover_and_reset=true")
            let size = header.frame.size
            header.setFrameSize(NSSize(width:60,height:size.height))
            header.layoutSubtreeIfNeeded()
            guard let type = header.imageView, !type.isHidden, type.frame.maxX <= header.caption.frame.minX,
                  header.caption.frame.width > 0, header.caption.frame.maxX <= header.bounds.maxX else { finish(false) }
            header.setFrameSize(size)
            self.results.append("indicators=sidebar-only,clean-narrow-header")
            let panel = ActivityPanel(center:center,owner:window.window)
            presentActivity(panel, from: window) {
                guard panel.contentView?.subviews.contains(where: { $0 is WindowGlass }) == true,
                      panel.appearance?.name == .darkAqua else { self.finish(false) }
                guard let content = panel.contentView,
                      let table = content.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? NSTableView }).first
                else { self.finish(false) }
                @MainActor func firstRow() -> SidebarCell {
                    panel.layoutIfNeeded()
                    guard let view = table.view(atColumn:0,row:0,makeIfNecessary:true) as? SidebarCell else { self.finish(false) }
                    return view
                }
                click(firstRow(), localized("Mark as read"))
                guard center.records.first?.readAt != nil, window.focusedPaneID != first, panel.isVisible else { self.finish(false) }
                guard row(2).unreadDot == nil, row(2).statusBadge != nil,
                      let readHeader = firstHeader(), readHeader.statusBadge == nil,
                      readHeader.unreadDot == nil else { self.finish(false) }
                click(firstRow(), localized("Remove notification"))
                guard center.records.isEmpty, let picker = content.subviews.compactMap({ $0 as? NSSegmentedControl }).first,
                      let action = picker.action else { self.finish(false) }
                picker.selectedSegment = 1
                picker.sendAction(action,to:picker.target)
                click(firstRow(), localized("Clear status"))
                guard window.state.workspaces[0].status == nil, window.focusedPaneID != first else { self.finish(false) }
                panel.standardWindowButton(.closeButton)?.performClick(nil)
                guard !panel.isVisible else { self.finish(false) }
                self.results.append("mouse=read,remove,clearStatus,close")
                let second = window.focusedPaneID
                guard window.split(.sideBySide) != nil, window.focusPane(first) else { self.finish(false) }
                window.window.layoutIfNeeded()
                guard let firstTab = firstHeader(), firstTab.statusBadge == nil, firstTab.unreadDot == nil,
                      let strip = firstTab.superview, strip.subviews.count == 2 else { self.finish(false) }
                @MainActor func narrowStrip() {
                    strip.setFrameSize(NSSize(width:215,height:24))
                    strip.layoutSubtreeIfNeeded()
                }
                narrowStrip()
                guard strip.subviews[0].frame.width >= TabStrip.minimumWidth, strip.bounds.contains(strip.subviews[0].frame),
                      let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,
                                          wheel1:0,wheel2:-150,wheel3:0).flatMap({ NSEvent(cgEvent:$0) })
                else { self.finish(false) }
                strip.scrollWheel(with:wheel)
                guard strip.bounds.minX > 0, window.focusedPaneID == first,
                      window.focusPane(first) else { self.finish(false) }
                narrowStrip()
                guard strip.bounds.minX == 0, window.focusPane(second) else { self.finish(false) }
                narrowStrip()
                guard strip.bounds.minX > 0, strip.bounds.contains(strip.subviews[1].frame),
                      window.focusPane(first) else { self.finish(false) }
                narrowStrip()
                guard strip.bounds.minX == 0 else { self.finish(false) }
                self.results.append("tabs=minimumWidth,wheel,revealBothDirections")
                guard let pane = strip.superview as? SplitTarget, let split = pane.superview as? PaneSplitView,
                      let session = window.activeTerminal else { self.finish(false) }
                let longTitle = String(repeating: "代码 Review – ", count: 10) + "End"
                guard window.updateItem(first, title: longTitle, status: nil) else { self.finish(false) }
                window.toggleSidebar()
                window.window.layoutIfNeeded()
                split.setPosition(168, ofDividerAt: 0)
                window.window.layoutIfNeeded()
                self.results.append("narrow=\(pane.bounds.width) strip=\(strip.bounds.width) controls=\(pane.hover.controls.count)")
                guard pane.bounds.width <= 180, strip.bounds.width > 100,
                      pane.actionMenu().items.map(\.title) == window.paneHints.map(\.tip),
                      pane.hover.controls.count == 1, pane.actions.allSatisfy({ $0.isHidden }),
                      strip.frame.maxY <= pane.bounds.height - 36, session.frame.maxY <= strip.frame.minY,
                      firstTab.toolTip == longTitle, firstTab.caption.frame.width > 0 else { self.finish(false) }
                for (command, id) in [("nextTab", second), ("previousTab", first)] {
                    guard window.performCommand(command), window.focusedPaneID == id else { self.finish(false) }
                    window.window.layoutIfNeeded()
                    guard let selected = strip.subviews.compactMap({ $0 as? TabHeader }).first(where: { $0.tabID == id }),
                          strip.bounds.contains(selected.frame), selected.isAccessibilitySelected(),
                          window.window.firstResponder === window.activeTerminal else { self.finish(false) }
                }
                split.setPosition(split.bounds.width / 2, ofDividerAt: 0)
                window.toggleSidebar()
                window.window.layoutIfNeeded()
                guard pane.hover.controls.count == 3, window.activeTerminal === session else { self.finish(false) }
                self.results.append("tabs=compactActions,longTitle,keyboardFocus,restore")
                // Run the menu command while a different pane has focus.
                split.setPosition(168, ofDividerAt: 0)
                window.window.layoutIfNeeded()
                guard window.performCommand("previousTab"), window.focusedPaneID != first,
                      window.focusedPaneID != second else { self.finish(false) }
                let menu = pane.actionMenu()
                menu.performActionForItem(at: 2)
                let third = window.focusedPaneID
                guard let fourth = window.newTab(), let fifth = window.newTab() else { self.finish(false) }
                window.window.layoutIfNeeded()
                guard let group = firstHeader()?.superview, group.subviews.count == 5 else { self.finish(false) }
                for id in [fourth, third, second, first] {
                    guard window.performCommand("previousTab"), window.focusedPaneID == id else { self.finish(false) }
                    window.window.layoutIfNeeded()
                    guard let tab = group.subviews.compactMap({ $0 as? TabHeader }).first(where: { $0.tabID == id }),
                          group.bounds.contains(tab.frame) else { self.finish(false) }
                }
                guard window.focusPane(fifth), window.focusPane(first), window.activeTerminal === session else { self.finish(false) }
                self.results.append("tabs=menuTarget,fiveTabs,reverseNavigation")
                Task {
                    await self.checkAutomaticTitleButtons(window)
                    self.finish(true)
                }
            }
            return
        }
        if CommandLine.arguments.last == "--activity" {
            let source = window.focusedPaneID
            guard window.newDesk() != nil, let other = window.activeTerminal else { finish(false) }
            let center = ActivityCenter()
            center.testMode = true
            center.windows = { [weak window] in window.map { [$0] } ?? [] }
            window.didEnter = { [weak center] id in center?.userEntered(id) }
            var q = NoticeRequest("notify")
            q.tab = source.uuidString
            q.title = "Review"
            q.kind = "waiting"
            guard window.updateItem(source,title:nil,status:"waiting"), center.perform(q).success else { finish(false) }
            let panel = ActivityPanel(center:center,owner:window.window)
            func press(_ code: UInt16) {
                let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                    windowNumber:panel.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",
                    isARepeat:false,keyCode:code)!
                panel.sendEvent(event)
            }
            presentActivity(panel, from: window) {
                guard panel.styleMask.contains(.closable), panel.titleVisibility == .visible,
                      let picker = panel.contentView?.subviews.compactMap({ $0 as? NSSegmentedControl }).first,
                      picker.frame.maxY <= panel.contentLayoutRect.maxY,
                      picker.toolTip == localized("Switch view") + " (⇥)",
                      panel.contentView?.subviews.contains(where: { $0.toolTip == localized("Go to Unread Terminal") + " (⇧⌘U)" }) == true,
                      panel.standardWindowButton(.closeButton)?.toolTip == localized("Close") + " (Esc / ⌘W)"
                else { self.finish(false) }
                @MainActor func local(_ key:String, _ code:UInt16, _ flags:NSEvent.ModifierFlags = .command) {
                    let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                        timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,
                        characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!
                    guard panel.performKeyEquivalent(with:event) else { self.finish(false) }
                }
                guard let filter = panel.contentView?.subviews.compactMap({ $0 as? NSButton }).first(where:{
                    $0.toolTip == localized("Unread only") + " (⌘U)"
                }) else { self.finish(false) }
                local("u",32)
                guard filter.state == .on else { self.finish(false) }
                local("u",32)
                local("f",3)
                guard filter.state == .off, panel.firstResponder is NSTextView else { self.finish(false) }
                self.results.append("activity_shortcuts=filter,search")
                guard let list = panel.contentView?.subviews.compactMap({
                    ($0 as? NSScrollView)?.documentView as? NSTableView
                }).first, let initial = center.records.first, list.selectedRow == 0 else { self.finish(false) }
                let heading = list.convert(NSPoint(x: 20, y: list.rect(ofRow: 0).minY + 8), to: nil)
                let click = NSEvent.mouseEvent(with: .leftMouseDown, location: heading, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 3, clickCount: 1, pressure: 1)!
                panel.sendEvent(click)
                guard panel.isVisible, center.records.first?.unread == true, window.activeTerminal === other else { self.finish(false) }
                self.results.append("activity_heading_click_preserves_unread=true")
                guard let search = panel.contentView?.subviews.compactMap({ $0 as? NSSearchField }).first,
                      let editor = search.currentEditor() else { self.finish(false) }
                let keys = NomooShortcuts.current
                var remapped = keys
                remapped["selectAll"] = "ctrl+cmd+a"
                remapped["activityRemove"] = "ctrl+cmd+a"
                NomooShortcuts.current = remapped
                let selectAll = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[.control,.command],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,
                    characters:"a",charactersIgnoringModifiers:"a",isARepeat:false,keyCode:0)!
                guard NomooShortcuts.activityAction(selectAll) == "activityRemove",
                      let cell = list.view(atColumn:0,row:0,makeIfNecessary:true) as? SidebarCell,
                      cell.actions.last?.toolTip == localized("Remove notification") else { self.finish(false) }
                _ = panel.performKeyEquivalent(with:selectAll)
                guard center.records.first?.id == initial.id, panel.firstResponder === editor else { self.finish(false) }
                NomooShortcuts.current = keys
                let language = AppLanguage.current
                AppLanguage.current = .chinese
                panel.refreshLanguage()
                guard panel.title == "活动", picker.label(forSegment:1) == "状态",
                      search.placeholderString == "搜索通知", filter.toolTip == "仅未读 (⌘U)",
                      list.menu?.items.first?.title == "标为已读", list.selectedRow == 0,
                      panel.firstResponder === editor else { self.finish(false) }
                AppLanguage.current = language
                panel.refreshLanguage()
                self.results.append("activity_editor_priority_and_language=true")
                var next = q
                next.title = "Another review"
                guard center.perform(next).success, list.selectedRow == 1 else { self.finish(false) }
                center.clear([initial.id])
                center.refresh()
                press(36)
                local("\u{7F}",51)
                guard panel.isVisible, list.selectedRow == -1, center.records.count == 1,
                      center.records.first?.unread == true, window.activeTerminal === other else { self.finish(false) }
                press(125)
                guard list.selectedRow == 0 else { self.finish(false) }
                self.results.append("activity_stable_selection=true")
                let blank = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                                     styleMask: .titled, backing: .buffered, defer: false)
                blank.isReleasedWhenClosed = false
                blank.orderBack(nil)
                @MainActor func clickOutside() {
                    let click = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 20, y: 20),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: blank.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    NSApp.sendEvent(click)
                }
                clickOutside()
                guard !panel.isVisible, center.records.first?.unread == true else { self.finish(false) }
                let history = WorkspaceHistoryWindow()
                history.present(from: window.window)
                let archived = (1...3).map { _ in WorkspaceHistoryEntry(
                    workspace: WorkspaceState(directory: FileManager.default.temporaryDirectory),
                    inMemory: false, running: false) }
                var reopened: UUID?
                history.reopen = { reopened = $0 }
                @MainActor func historyKey(_ code: UInt16) {
                    history.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: history.windowNumber,
                        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!)
                }
                history.display(.success(archived), canSave: true)
                historyKey(125)
                historyKey(36)
                guard reopened == archived[1].workspace.id else { self.finish(false) }
                reopened = nil
                history.display(.success(archived), canSave: false)
                historyKey(126)
                historyKey(36)
                guard reopened == nil else { self.finish(false) }
                self.results.append("history_keyboard_selection_and_read_only=true")
                clickOutside()
                guard !history.isVisible else { self.finish(false) }
                blank.close()
                self.results.append("outside_click_closed=activity,history")
                panel.present()
                let commandW = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,
                    characters:"w",charactersIgnoringModifiers:"w",isARepeat:false,keyCode:13)!
                NSApp.sendEvent(commandW)
                guard !panel.isVisible, window.window.firstResponder === other, center.records.first?.unread == true
                else { self.finish(false) }
                panel.present()
                press(48)
                press(53)
                guard !panel.isVisible, window.window.firstResponder === other, center.records.first?.unread == true
                else { self.finish(false) }
                panel.present()
                press(48)
                press(36)
                guard !panel.isVisible, window.focusedPaneID == source, center.records.first?.unread == false,
                      center.objects().first(where: { $0.id == CoreKind.tab.id(source) })?.status == "waiting"
                else { self.finish(false) }
                self.results.append("activity=commandW,escape,restore,focus,read,status")
                self.finish(true)
            }
            return
        }
        if CommandLine.arguments.last == "--context" {
            let base = root.appendingPathComponent("Root Folder", isDirectory:true)
            let sample = base.appendingPathComponent("RootOnly.swift")
            do {
                try FileManager.default.createDirectory(at:base,withIntermediateDirectories:true)
                try Data("line".utf8).write(to:sample)
            } catch { finish(false) }
            guard window.updateItem(workspace.id,title:nil,status:nil,root:base),
                  window.workspaceDirectory == base,
                  ReferenceFinder(root,workspaceRoot:base).match(in:"RootOnly.swift",at:2) != nil else { finish(false) }
            guard window.split(.sideBySide) != nil,
                  let desk = window.state.workspaces.first?.desks.first,
                  desk.layout.panes.count == 2 else { finish(false) }
            let leaves = desk.layout.panes
            let keys = ["INSTANCE", "WINDOW", "WORKSPACE", "DESK", "LAYOUT_PANE", "TAB", "SESSION", "PANE"]
            for leaf in leaves {
                guard let term = window.terminal(for: leaf.selected) else { finish(false) }
                term.send("print -l " + keys.map { "$NOMOO_" + $0 + "_ID" }.joined(separator: " "))
                term.submit()
                term.send("print ROOT=''${NOMOO_WORKSPACE_ROOT:t}")
                term.submit()
            }
            wait(for: {
                leaves.allSatisfy { leaf in
                    guard let term = window.terminal(for: leaf.selected), let session = term.sessionID,
                          let screen = term.snapshot() else { return false }
                    let expected = [CoreKind.instance.id(TerminalContext.instance), CoreKind.window.id(window.state.id),
                                    CoreKind.workspace.id(workspace.id), CoreKind.desk.id(desk.id), CoreKind.pane.id(leaf.id),
                                    CoreKind.tab.id(leaf.selected), CoreKind.session.id(session), leaf.selected.uuidString]
                    return expected.allSatisfy { screen.contains($0) } &&
                        (term === original ? !screen.contains("ROOT=Root Folder") : screen.contains("ROOT=Root Folder"))
                }
            }) {
                guard let newID = window.newDesk(), let fresh = window.terminal(for:newID),
                      fresh.referenceDirectory == base,
                      !window.updateItem(desk.id,title:nil,status:nil,root:base),
                      window.updateItem(workspace.id,title:nil,status:nil,clearRoot:true),
                      window.state.workspaces.first?.rootDirectory == nil,
                      fresh.workspaceRoot == nil, original.workspaceRoot == nil else { self.finish(false) }
                self.results.append("workspace_root=relativeLink,splitSnapshot,deskSeed,clear")
                self.results.append("shell_context=initial,split")
                self.finish(true)
            }
            return
        }
        if CommandLine.arguments.last == "--clear" {
            wait(for: { original.foregroundPID != nil }) {
                original.send("print NOMOO_''MARKER")
                original.submit()
                self.wait(for: { original.snapshot()?.contains("NOMOO_MARKER") == true }) {
                    original.send("print pending_''input")
                    self.wait(for: { original.snapshot()?.contains("pending_''input") == true }) {
                        self.press(37, text: "\u{0c}", unmodified: "l", flags: .control, on: original)
                        self.wait(for: {
                            guard let surface = original.surface else { return false }
                            let start = ghostty_point_s(tag: GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
                            let end = ghostty_point_s(tag: GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
                            var text = ghostty_text_s()
                            guard ghostty_surface_read_text(surface, ghostty_selection_s(top_left: start, bottom_right: end, rectangle: false), &text) else { return false }
                            defer { ghostty_surface_free_text(surface, &text) }
                            guard let bytes = text.text else { return false }
                            let screen = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len)), as: UTF8.self)
                            return !screen.contains("NOMOO_MARKER") && screen.contains("pending_''input")
                        }) {
                            original.submit()
                            self.wait(for: { original.snapshot()?.contains("\npending_input") == true }) {
                                let history = original.snapshot() ?? ""
                                self.finish(history.components(separatedBy: "NOMOO_MARKER").count == 2)
                            }
                        }
                    }
                }
            }
            return
        }
        if CommandLine.arguments.last == "--shutdown" {
            let script = #"""
            import os, signal, sys, tty
            def stop(sig, frame):
                print("SIGNAL", sig, flush=True)
                if sys.argv[1] != "hold":
                    sys.exit(0)
            signal.signal(signal.SIGTERM, stop)
            signal.signal(signal.SIGHUP, stop)
            tty.setraw(0)
            if sys.argv[1] == "interrupt":
                print("BEFORE_JOB\r\n\033[?1049h\033[>1u\033[?1000h\033[H\033[2J", end="")
            print("RAW", "READY", sys.argv[1], flush=True)
            draft = True
            while True:
                # Kitty disambiguation encodes Ctrl+C as CSI 99;5u.
                key = os.read(0, 1)
                expected = b'\x1b[99;5u' if sys.argv[1] == "interrupt" else b'\x03'
                if key == expected[:1] and all(os.read(0, 1) == bytes([c]) for c in expected[1:]):
                    if sys.argv[1] == "interrupt":
                        if draft:
                            draft = False
                            continue
                        print("\033[?1000l\033[<u\033[?1049lResume with example --resume test-id\r\n", end="")
                    print("INTERRUPT", "RECEIVED", flush=True)
                    if sys.argv[1] == "interrupt":
                        sys.exit(0)
            """#
            do { try script.write(to: root.appendingPathComponent("job.py"), atomically: true, encoding: .utf8) }
            catch { finish(false) }
            let historyID = window.focusedPaneID
            let store = WorkspaceStore(url: root.appendingPathComponent("shutdown.json"))
            guard window.newTab() != nil, let other = window.activeTerminal else { finish(false) }
            wait(for: { original.foregroundPID != nil && other.foregroundPID != nil }) {
                // A shell prompt helper can share the tty with the foreground TUI.
                original.send("/bin/sleep 30 & print $! > helper.pid; /usr/bin/python3 -I -S job.py interrupt")
                original.submit()
                other.send("/usr/bin/python3 -I -S job.py terminate")
                other.submit()
                self.wait(for: { [original, other].allSatisfy { $0.snapshot()?.contains("RAW READY") == true } }) {
                    guard (try? window.saveHistory(to: store, includeActive: true)) != nil,
                          store.history(historyID)?.contains("RAW READY interrupt") == true else { self.finish(false) }
                    guard let helper = try? String(contentsOf: self.root.appendingPathComponent("helper.pid"), encoding: .utf8),
                          let pid = pid_t(helper.trimmingCharacters(in: .whitespacesAndNewlines)),
                          pid > 1, kill(pid, 0) == 0 else { self.finish(false) }
                    let start = ProcessInfo.processInfo.systemUptime
                    TerminalShutdownCoordinator.close([original, other], preferences: GeneralPreferences()) { ok in
                        let elapsed = ProcessInfo.processInfo.systemUptime - start
                        self.results.append("elapsed=\(elapsed) other=\(other.snapshot()?.suffix(120).debugDescription ?? "")")
                        guard ok, elapsed < 3.5, elapsed >= 1.4,
                              original.snapshot()?.contains("INTERRUPT RECEIVED") == true,
                              other.snapshot()?.contains("INTERRUPT RECEIVED") == true,
                              other.snapshot()?.contains("SIGNAL 15") == true else { self.finish(false) }
                        guard (try? window.saveHistory(to: store, includeActive: true)) != nil,
                              let output = store.history(historyID), output.contains("BEFORE_JOB"),
                              output.contains("Resume with example --resume test-id"),
                              !output.contains("RAW READY interrupt") else { self.finish(false) }
                        self.results.append("alternate_screen_resume_output=true")
                        self.results.append("shell_helper_preserved=\(kill(pid, 0) == 0)")
                        guard kill(pid, 0) == 0 else { self.finish(false) }
                        self.results.append("parallel_raw_interrupt_term=true")
                        window.general.shutdownSeconds = 1
                        window.general.confirmTerminal = false
                        other.send("/usr/bin/python3 -I -S job.py hold")
                        other.submit()
                        self.wait(for: { other.snapshot()?.contains("RAW READY hold") == true }) {
                            self.terminalUnderTest = other
                            let held = other.foregroundPID
                            let keep = Timer(timeInterval: 0.05, repeats: true) { timer in
                                MainActor.assumeIsolated {
                                    guard let modal = NSApp.modalWindow, modal.isVisible else { return }
                                    timer.invalidate()
                                    @MainActor func find(_ view: NSView) -> NSButton? {
                                        if let button = view as? NSButton, button.title == "Keep Open" { return button }
                                        return view.subviews.compactMap { find($0) }.first
                                    }
                                    guard let content = modal.contentView, let button = find(content) else { self.finish(false) }
                                    button.performClick(nil)
                                }
                            }
                            RunLoop.main.add(keep, forMode: .modalPanel)
                            window.closePane()
                            guard other.isClosing, other.surface != nil else { self.finish(false) }
                            window.closePane()
                            self.wait(for: { !other.isClosing }) {
                                self.results.append("hold pid=\(String(describing: held)) after=\(String(describing: other.foregroundPID))")
                                guard other.foregroundPID == held, other.surface != nil,
                                      other.snapshot()?.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("SIGNAL 1") == true else { self.finish(false) }
                                self.results.append("timeout_keep_open_preserves_surface=true")
                                window.general.askBeforeForce = false
                                window.closePane()
                                self.wait(for: { other.surface == nil }) {
                                    guard window.activeTerminal === original, original.surface != nil,
                                          let held, kill(held, 0) != 0 && errno == ESRCH else { self.finish(false) }
                                    self.results.append("force_reaps_only_selected_job=true")
                                    self.finish(true)
                                }
                            }
                        }
                    }
                }
            }
            return
        }
        if CommandLine.arguments.last == "--navigation" {
            checkNavigation(window)
            return
        }
        if CommandLine.arguments.last == "--monaco" {
            results.append("waiting_for_key")
            Task { @MainActor in
                await requireKeyWindow(window)
                results.append("mixed_started")
                checkMixedEditors(window)
            }
            return
        }
        if CommandLine.arguments.last == "--appearance" { checkContentAppearance(window); return }
        if CommandLine.arguments.last == "--links" {
            wait(for: { original.foregroundPID != nil && window.window.isKeyWindow }) {
                let path = "child/" + String(repeating: "./", count: 104) + "nomoo-tui.txt:1"
                original.send("printf '\\033[2J\\033[Hchild/nomoo-tui.txt:1:4 https://example.org/path?q=test&b=2\\n\\033]8;;https://example.org/hidden\\007Open docs\\033]8;;\\007\\n\(path)\\n../asdasda.html\\n中文 child/nomoo-tui.txt:1\\nchild/nomoo-\\ntui.txt\\n│ child/nomoo- │\\n│   tui.txt#L1 │\\n\\n  child/\\n  ./\\n  ./\\n  ./\\n  ./\\n  ./\\n  nomoo-tui.\\n  txt#L1\\n\\n  child/\\n  missing.txt#L1\\n'")
                original.submit()
                self.wait(for: { original.snapshot()?.contains("Open docs") == true && original.snapshot()?.hasPrefix("child/") == true }) {
                    guard let surface = original.surface else { self.finish(false) }
                    let size = ghostty_surface_size(surface)
                    let scale = window.window.backingScaleFactor
                    var opened: [FileReference] = []
                    var external = false
                    window.openReference = { url, line, _, outside in
                        external = outside
                        opened.append(FileReference(url: url, line: line))
                    }
                    @MainActor func click(_ col: Int, _ row: Int, segments: Int = 1, shift: Bool = false) {
                        let pt = NSPoint(x: 8 + (CGFloat(col) + 0.5) * CGFloat(size.cell_width_px) / scale,
                                         y: original.bounds.height - 8 - (CGFloat(row) + 0.5) * CGFloat(size.cell_height_px) / scale)
                        for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                            guard let event = NSEvent.mouseEvent(with: type, location: original.convert(pt, to: nil),
                                modifierFlags: shift ? [.command, .shift] : .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                windowNumber: window.window.windowNumber, context: nil, eventNumber: 0,
                                clickCount: 1, pressure: 1) else { self.finish(false) }
                            switch type {
                            case .mouseMoved:
                                window.window.sendEvent(event)
                                self.results.append("hover=\(col),\(row) rects=\(original.referenceRects.count) expected=\(segments)")
                                guard original.referenceRects.count == segments else { self.finish(false) }
                                if segments == 0 { return }
                                guard original.layer?.sublayers?.contains(where: { $0 is CAShapeLayer }) == true,
                                      let release = NSEvent.keyEvent(with: .flagsChanged, location: event.locationInWindow,
                                        modifierFlags: [], timestamp: event.timestamp, windowNumber: event.windowNumber,
                                        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                        keyCode: 55) else { self.finish(false) }
                                window.window.sendEvent(release)
                                guard original.referenceRects.isEmpty else { self.finish(false) }
                            case .leftMouseDown: original.mouseDown(with: event)
                            default: original.mouseUp(with: event)
                            }
                        }
                    }
                    click(10, 0)
                    guard !external else { self.finish(false) }
                    click(10, 0, shift: true)
                    guard external, opened.count == 2, opened.first == opened.last else { self.finish(false) }
                    opened.removeLast()
                    self.results.append("shift_click_external=true")
                    click(34, 0)
                    click(2, 1)
                    self.results.append("opened=\(opened)")
                    guard opened.count == 3, opened[0].url.lastPathComponent == "nomoo-tui.txt", opened[0].line == 1,
                          opened[1].url.absoluteString == "https://example.org/path?q=test&b=2",
                          opened[2].url.absoluteString == "https://example.org/hidden" else { self.finish(false) }
                    let lines = (path.count + Int(size.columns) - 1) / Int(size.columns)
                    guard lines >= 2 else { self.finish(false) }
                    for row in 0..<lines { click(2, 2 + row, segments: lines) }
                    guard opened.count == 3 + lines, opened.suffix(lines).allSatisfy({ $0 == opened[0] }) else { self.finish(false) }
                    click(9, 3 + lines)
                    guard opened.last == opened.first, opened.count == 4 + lines else { self.finish(false) }
                    click(3, 4 + lines, segments: 0)
                    click(5, 6 + lines, segments: 2)
                    click(7, 7 + lines, segments: 2)
                    guard opened.count == 6 + lines, opened.suffix(2).allSatisfy({ $0 == opened[0] }) else { self.finish(false) }
                    // Narrow Agent panes can render a single path across eight hard rows.
                    for r in 9...16 { click(2, r + lines, segments: 8) }
                    guard opened.count == 14 + lines, opened.suffix(8).allSatisfy({ $0 == opened[0] }) else { self.finish(false) }
                    let nested = self.root.appendingPathComponent("child/nested",isDirectory:true)
                    let missing = nested.appendingPathComponent("missing.txt")
                    do {
                        try FileManager.default.createDirectory(at:nested,withIntermediateDirectories:true)
                        try "search fixture\nsecond line".write(to:missing,atomically:true,encoding:.utf8)
                    } catch { self.finish(false) }
                    let cases = [(7, 2 + lines, 1, "asdasda.html"), (2, 5 + lines, 1, "tui.txt"),
                                 (3, 18 + lines, 2, "missing.txt#L1"), (5, 19 + lines, 2, "missing.txt#L1")]
                    @MainActor func verifySearch(_ index: Int) {
                        guard index < cases.count else {
                            self.results.append("wrapped_path_hover_click_release=true")
                            self.checkCodeLinks(window)
                            return
                        }
                        let (col, row, count, query) = cases[index]
                        click(col, row, segments: count)
                        guard let panel = window.window.childWindows?.first(where:{ $0.isVisible && $0 is AuxiliaryPanel }),
                              let content = panel.contentView,
                              let field = self.descendant(NSSearchField.self,content),
                              let outline = self.descendant(FileOutline.self,content),
                              field.stringValue == query else { self.finish(false) }
                        self.results.append("search=" + query)
                        if index == cases.count - 1 {
                            self.wait(for:{ outline.selectedFile?.lastPathComponent == "missing.txt" }) {
                                window.openReference = { url,line,_,outside in
                                    guard line == 1, !outside, url.path.hasSuffix("/nested/missing.txt"),
                                          window.newTab(file:url,line:line) != nil else { self.finish(false) }
                                }
                                outline.openSelected()
                                self.wait(for:{ window.focusedDocument?.codeLine == 1 && !panel.isVisible }) {
                                    guard window.state.workspaces[0].desks[0].layout.panes.count == 2 else { self.finish(false) }
                                    self.results.append("files_search_to_tab=true")
                                    window.closePane(window.focusedPaneID,confirm:false)
                                    Task { @MainActor in
                                        // A different foreground app can interrupt the next hover event.
                                        if !NSApp.isActive { await self.requireKeyWindow(window) }
                                        self.wait(for:{ window.activeTerminal === original && window.window.isKeyWindow }) {
                                            verifySearch(index+1)
                                        }
                                    }
                                }
                            }
                        } else {
                            self.filesPanel.closeIfAllowed { ok in
                                guard ok else { self.finish(false) }
                                self.wait(for: { !panel.isVisible && window.window.isKeyWindow }) { verifySearch(index+1) }
                            }
                        }
                    }
                    verifySearch(0)
                }
            }
            return
        }
        if ["--resize", "--resize-split"].contains(CommandLine.arguments.last ?? "") {
            if CommandLine.arguments.last == "--resize-split" {
                guard window.split(.sideBySide) != nil else { finish(false) }
                window.stepTab(by: 1)
            }
            window.window.layoutIfNeeded()
            wait(for: {
                guard let surface = original.surface else { return false }
                return original.foregroundPID != nil &&
                    ghostty_surface_size(surface).width_px == UInt32(original.convertToBacking(original.bounds).width)
            }) {
                original.send("setopt promptsubst; PROMPT='NOMOO_PATH %F{cyan}master%f${(l:$((COLUMNS-29)):: :)}09:05:55 PM'$'\\n$ '; printf '\\033[2J\\033[HBEFORE_RESIZE\\n'")
                original.submit()
                self.wait(for: { original.snapshot()?.contains("NOMOO_PATH master") == true }) {
                    original.send("echo pending")
                    self.resizeStep(window, original, 0)
                }
            }
            return
        }
        if CommandLine.arguments.last == "--sidebar" {
            requireKeyWindow(window.window)
            guard let navigation = window.window as? NavigationWindow,
                  let list = window.window.contentView?.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? SidebarTable }).first,
                  list.numberOfRows == 2, list.selectedRow == 1 else { finish(false) }
            func sidebarCell(_ index: Int) -> SidebarCell? {
                window.window.layoutIfNeeded()
                return list.view(atColumn: 0, row: index, makeIfNecessary: true) as? SidebarCell
            }
            func checkHints(_ expected: [Int: String], line: Int = #line) {
                var visible = [Int: String]()
                for index in 0..<list.numberOfRows {
                    if let label = sidebarCell(index)?.shortcutHint, !label.isHiddenOrHasHiddenAncestor {
                        visible[index] = label.stringValue
                    }
                }
                guard visible == expected else {
                    results.append("sidebar_hints=\(visible) expected=\(expected)")
                    finish(false, line: line)
                }
            }
            func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags, _ expected: UUID, line: Int = #line) {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: 0, windowNumber: window.window.windowNumber, context: nil, characters: text,
                    charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { self.finish(false, line: line) }
                window.window.sendEvent(event)
                guard window.focusedPaneID == expected, let terminal = window.activeTerminal,
                      !terminal.isHidden, window.window.firstResponder === terminal else { self.finish(false, line: line) }
            }
            let left = window.focusedPaneID
            guard window.general.autoCollapseSingleVisibleTab, window.general.inlineSingleVisibleTab,
                  let merged = sidebarCell(1), merged.inlineTabID != nil, merged.disclosure != nil,
                  merged.regularTabsButton == nil, merged.focusMarker == nil,
                  merged.statusIcon?.identifier?.rawValue == workspace.desks[0].id.uuidString,
                  !window.canPerformCommand("toggleDesk"), window.canPerformCommand("toggleDeskDisclosure")
            else { finish(false) }
            guard let right = window.split(.sideBySide), list.numberOfRows == 2,
                  sidebarCell(1)?.inlineTabID != nil, sidebarCell(1)?.regularTabsButton == nil,
                  window.canPerformCommand("toggleDesk") else { finish(false) }
            window.general.inlineSingleVisibleTab = false
            guard list.numberOfRows == 2, sidebarCell(1)?.inlineTabID == nil else { finish(false) }
            window.general.autoCollapseSingleVisibleTab = false
            guard list.numberOfRows == 3, sidebarCell(1)?.regularTabsButton?.title == "+1",
                  sidebarCell(2)?.statusIcon?.identifier?.rawValue == right.uuidString else { finish(false) }
            window.general.inlineSingleVisibleTab = true
            guard list.numberOfRows == 3, sidebarCell(1)?.inlineTabID == nil else { finish(false) }
            window.general.autoCollapseSingleVisibleTab = true
            guard list.numberOfRows == 2, sidebarCell(1)?.inlineTabID != nil,
                  window.performCommand("toggleDeskDisclosure"), list.numberOfRows == 3,
                  sidebarCell(1)?.regularTabsButton?.title == "+1",
                  sidebarCell(2)?.statusIcon?.identifier?.rawValue == right.uuidString,
                  window.updateItem(left, title: nil, status: "idle"), list.numberOfRows == 4,
                  sidebarCell(1)?.regularTabsButton == nil, sidebarCell(2)?.statusBadge != nil,
                  !window.canPerformCommand("toggleDesk"),
                  window.updateItem(left, title: nil, status: ""), list.numberOfRows == 2 else { finish(false) }
            window.markUnread(left)
            guard list.numberOfRows == 4, sidebarCell(2)?.unreadDot != nil,
                  window.focusPane(left), !window.isUnread(left), list.numberOfRows == 2,
                  sidebarCell(1)?.inlineTabID != nil, window.performCommand("toggleDeskDisclosure"),
                  sidebarCell(2)?.statusIcon?.identifier?.rawValue == left.uuidString,
                  window.focusPane(right), sidebarCell(2)?.statusIcon?.identifier?.rawValue == right.uuidString,
                  let second = window.newDesk(title: "Review"), list.numberOfRows == 4,
                  window.updateItem(second, title: "Background job", status: nil),
                  sidebarCell(2)?.statusIcon?.identifier?.rawValue == right.uuidString,
                  sidebarCell(3)?.singleTabTitle?.toolTip?.contains("Background job") == true,
                  let reveal = sidebarCell(1)?.regularTabsButton, reveal.title == "+1",
                  !reveal.isHidden, reveal.toolTip?.contains("Show Regular Tabs") == true else { finish(false) }
            results.append("desk_visibility=auto-collapse,inline,manual-expand,status,unread,focus")
            guard let sidebarView = window.window.contentView as? WorkspaceContentView else { finish(false) }
            let oldWidth = sidebarView.preferredWidth
            sidebarView.preferredWidth = 180
            sidebarView.needsLayout = true
            guard let compact = sidebarCell(1), let count = compact.regularTabsButton else { finish(false) }
            let countOrigin = count.convert(NSPoint.zero, to: compact)
            compact.setHovered(true)
            window.window.layoutIfNeeded()
            guard let more = compact.moreButton, !more.isHidden, compact.disclosure?.isHidden == false,
                  count.convert(NSPoint.zero, to: compact) == countOrigin,
                  count.frame.minX >= more.frame.maxX, let text = compact.textField, text.frame.width > 8,
                  compact.bounds.contains(count.convert(count.bounds, to: compact)) else { finish(false) }
            compact.setHovered(false)
            sidebarView.preferredWidth = oldWidth
            sidebarView.needsLayout = true
            window.window.layoutIfNeeded()
            reveal.performClick(nil)
            guard list.numberOfRows == 5, window.focusedPaneID == second,
                  let hide = sidebarCell(1)?.regularTabsButton, hide.title == "−1",
                  !hide.isHidden, hide.toolTip?.contains("Hide Regular Tabs") == true else { finish(false) }
            hide.performClick(nil)
            // performClick pumps AppKit events. Inactive windows intentionally
            // suppress modifiers, so assert both states at the point of input.
            if !NSApp.isActive || !window.window.isKeyWindow {
                navigation.modifiers?([.command,.shift])
                guard sidebarView.history.title.isEmpty, sidebarView.settings.title.isEmpty else { finish(false) }
            }
            requireKeyWindow(window.window)
            navigation.modifiers?([.command,.shift])
            guard sidebarView.history.title == "⇧⌘H", sidebarView.settings.title.isEmpty else { finish(false) }
            navigation.modifiers?(.command)
            guard sidebarView.history.title.isEmpty, sidebarView.settings.title == "⌘," else { finish(false) }
            results.append("footer_modifier_hints=true")
            checkHints([2: "⌘1", 3: "⌘2"])
            guard list.numberOfRows == 4, window.focusedPaneID == second,
                  sidebarCell(2)?.statusIcon?.identifier?.rawValue == right.uuidString,
                  let show = sidebarCell(1)?.regularTabsButton, show.title == "+1" else { finish(false) }
            show.performClick(nil)
            checkHints([2: "⌘1", 3: "⌘2", 4: "⌘3"])
            guard list.numberOfRows == 5, window.focusedPaneID == second,
                  !window.performCommand("toggleDesk"), window.performCommand("toggleDeskDisclosure"),
                  list.numberOfRows == 6, sidebarCell(4)?.regularTabsButton == nil,
                  window.performCommand("toggleDeskDisclosure"), list.numberOfRows == 5 else { finish(false) }
            list.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
            guard window.focusedPaneID == right,
                  window.performCommand("toggleDeskDisclosure"), list.numberOfRows == 3,
                  sidebarCell(1)?.disclosure?.accessibilityLabel() == "Expand Desk" else { finish(false) }
            checkHints([1: "⌘1", 2: "⌘2"])
            key(19, "2", .command, second)
            key(18, "1", .command, right)
            guard list.numberOfRows == 3, list.deskRows == 1..<2,
                  let data = try? JSONEncoder().encode(window.snapshot()),
                  let snapshot = try? JSONDecoder().decode(WindowState.self, from: data),
                  snapshot.startingNewSessions().workspaces[0].desks[0].showsRegularTabs != true,
                  snapshot.workspaces[0].desks[0].sidebarCollapsed == true,
                  window.performCommand("toggleDeskDisclosure"), list.numberOfRows == 4,
                  sidebarCell(1)?.regularTabsButton?.title == "+1",
                  window.performCommand("toggleDesk"), list.numberOfRows == 5
            else { finish(false) }
            checkHints([2: "⌘1", 3: "⌘2", 4: "⌘3"])
            key(18, "1", .command, left)
            key(19, "2", .command, right)
            let initialKeys = NomooShortcuts.current
            var rebound = initialKeys
            rebound["desk1"] = "alt+cmd+1"
            rebound["desk2"] = ""
            NomooShortcuts.current = rebound
            checkHints([4: "⌘3"])
            navigation.modifiers?([.command, .option])
            checkHints([2: "⌥⌘1"])
            key(18, "1", [.command, .option], left)
            NomooShortcuts.current = initialKeys
            navigation.modifiers?([.command, .control])
            checkHints([0: "⌃⌘1"])
            navigation.modifiers?([])
            checkHints([:])
            results.append("sidebar_shortcuts=visible-tabs,folded-desk,merged-tab,modifiers,release")
            results.append("regular_tabs=focus,idle,unread,read,show,hide,background,restore")
            list.selectRowIndexes(IndexSet(integer: 4), byExtendingSelection: false)
            guard window.focusedPaneID == second else { finish(false) }
            list.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            guard window.activeTerminal === original, window.window.firstResponder === original else { finish(false) }
            func mainTabs(_ view: NSView) -> [SidebarCell] {
                guard !view.isHidden, view !== list else { return [] }
                if let cell = view as? SidebarCell { return [cell] }
                return view.subviews.flatMap { mainTabs($0) }
            }
            func verifyStyle(_ cell: SidebarCell, _ expected: SidebarCell.State) {
                let sidebarTab = cell.focusMarker != nil
                let bold = !sidebarTab && expected != .unselected
                let bright = bold || expected == .active
                if let close = cell.tabCloseButton {
                    let suffix = expected == .active ? " (⌘W)" : ""
                    guard close.toolTip == localized("Close") + suffix else { self.finish(false) }
                }
                guard cell.state == expected, let font = cell.textField?.font,
                      font == NSFont.systemFont(ofSize: sidebarTab ? 11 : font.pointSize, weight: bold ? .bold : .regular),
                      cell.textField?.textColor == (bright ? NSColor.labelColor : NSColor.secondaryLabelColor),
                      (cell.statusIcon?.contentTintColor ?? cell.imageView?.contentTintColor) == cell.textField?.textColor,
                      cell.statusIcon?.symbolConfiguration != nil || cell.imageView?.symbolConfiguration != nil
                else { self.finish(false) }
            }
            func checkTabStates(_ active: Int, _ other: Int) {
                window.window.layoutIfNeeded()
                let focused: SidebarCell.State = window.window.isKeyWindow ? .active : .selected
                for (row, state) in [(0, SidebarCell.State.selected), (1, .selected), (4, .unselected), (active, focused), (other, .selected)] {
                    guard let cell = list.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCell else { self.finish(false) }
                    verifyStyle(cell, state)
                    if row == active || row == other {
                        guard cell.focusMarker?.isHidden == (state != .active),
                              list.rect(ofRow: row).height == 22 else { self.finish(false) }
                    } else if row == 4 {
                        guard cell.focusMarker == nil, cell.regularTabsButton == nil, cell.disclosure != nil,
                              let subtitle = cell.singleTabTitle, subtitle.stringValue.contains("Background job"),
                              subtitle.font == NSFont.systemFont(ofSize: 11, weight: .regular),
                              subtitle.textColor == .secondaryLabelColor else { self.finish(false) }
                    } else {
                        guard let disclosure = cell.disclosure, cell.actions.contains(disclosure) == (row != 0) else { self.finish(false) }
                    }
                }
                guard list.workspaceRows == 0..<5, list.deskRows == 1..<4 else { self.finish(false) }
                let tabs = mainTabs(window.window.contentView!)
                guard tabs.count == 2 else { self.finish(false) }
                verifyStyle(tabs[active - 2], focused)
                verifyStyle(tabs[other - 2], .selected)
            }
            checkTabStates(2, 3)
            guard window.performCommand("paneRight"), window.focusedPaneID == right,
                  window.performCommand("paneLeft"), window.activeTerminal === original,
                  window.performCommand("previousPane"), window.focusedPaneID == right else { finish(false) }
            window.stepPane()
            guard window.activeTerminal === original else { finish(false) }
            results.append("pane_shortcuts=left,right,previous,next")
            window.stepTab(by: 1)
            guard window.focusedPaneID == right else { finish(false) }
            checkTabStates(3, 2)
            results.append("sidebar_split_tab_states=true")
            window.stepTab(by: 1)
            guard window.activeTerminal === original else { finish(false) }
            results.append("sidebar_three_levels_desk_restore_and_tab_focus=true")
            let desks = window.state.workspaces[0].desks
            guard let sidebarController = list.delegate as? WorkspaceSidebar,
                  sidebarController.reorder(desks[0].id, row: 4, after: true)?.insertion == 5,
                  sidebarController.reorder(desks[1].id, row: 1, after: false)?.insertion == 1,
                  sidebarController.reorder(desks[0].id, row: 4, after: false) == nil,
                  sidebarController.reorder(desks[1].id, row: 3, after: true) == nil,
                  sidebarController.reorder(desks[0].id, row: 2, after: true) == nil,
                  sidebarController.reorder(desks[1].id, row: 0, after: false) == nil else { finish(false) }
            results.append("desk_drag=before-group,after-group,reject-self")
            func buttons(_ view: NSView) -> [NSButton] {
                ([view as? NSButton].compactMap { $0 }) + view.subviews.flatMap { buttons($0) }
            }
            guard let rootView = window.window.contentView else { finish(false) }
            window.window.layoutIfNeeded()
            guard rootView.layer?.masksToBounds == true, (rootView.layer?.cornerRadius ?? 0) > 0 else { finish(false) }
            guard list.selectionHighlightStyle == .none, !window.window.isMovable else { finish(false) }
            func headers(_ view: NSView) -> [HeaderHoverArea] {
                [view as? HeaderHoverArea].compactMap { $0 } + view.subviews.flatMap { headers($0) }
            }
            func moveInside(_ view: NSView) {
                let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                guard let move = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                    timestamp: 0, windowNumber: window.window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 0, pressure: 0) else { self.finish(false) }
                view.mouseMoved(with: move)
            }
            func checkHover(_ count: Int) {
                window.window.layoutIfNeeded()
                let sidebarVisible = window.state.sidebarVisible
                let rows = headers(rootView).filter { !$0.isHiddenOrHasHiddenAncestor }
                for row in rows {
                    let blank = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.maxY - 4), to: rootView.superview)
                    guard rootView.hitTest(blank) is WindowDragArea else { self.finish(false) }
                }
                for tab in mainTabs(rootView) {
                    let visible = tab.bounds.intersection(tab.visibleRect)
                    guard !visible.isEmpty else { continue }
                    let center = tab.convert(NSPoint(x: visible.midX, y: visible.midY), to: rootView.superview)
                    guard rootView.hitTest(center) === tab else { self.finish(false) }
                }
                if !sidebarVisible {
                    let start = rows.map { $0.convert($0.bounds, to: nil).minX }.min()
                    guard start == window.window.tabHeaderLeadingInset,
                          !rows.contains(where: { $0.frame.minX == 0 && $0.superview === rootView })
                    else { self.finish(false) }
                }
                guard rows.count == count + (sidebarVisible ? 1 : 0), let event = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber,
                    context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { self.finish(false) }
                for row in rows { row.mouseEntered(with: event) }
                for tab in mainTabs(rootView) { tab.mouseEntered(with: event) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.16))
                let actions = buttons(rootView).filter { ["Toggle Sidebar", "New Workspace", "Split Right", "Split Down", "New Tab", "New Tab in Pane"].contains($0.accessibilityLabel() ?? "") }
                guard actions.allSatisfy({ $0.isHiddenOrHasHiddenAncestor }),
                      mainTabs(rootView).allSatisfy({ $0.actions.allSatisfy(\.isHidden) }) else { self.finish(false) }
                for row in rows {
                    let deadline = Date().addingTimeInterval(1)
                    while actions.contains(where: { !$0.isHiddenOrHasHiddenAncestor }) && Date() < deadline {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    }
                    guard actions.allSatisfy({ $0.isHiddenOrHasHiddenAncestor }) else { self.finish(false) }
                    moveInside(row)
                    row.mouseExited(with: event)
                    moveInside(row)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.16))
                    let visible = actions.filter { !$0.isHiddenOrHasHiddenAncestor }
                    let sidebar = row.superview === rootView && row.frame.minX == 0
                    guard visible.count == (sidebar ? 2 : 3) else { self.finish(false) }
                    if sidebar && Set(visible.compactMap { $0.accessibilityLabel() }) != ["Toggle Sidebar", "New Workspace"] {
                        self.finish(false)
                    }
                    for button in visible {
                        let label = button.accessibilityLabel() ?? ""
                        let shortcuts = ["Toggle Sidebar":"⌘B","New Workspace":"⇧⌘N","Split Right":"⌘D",
                                         "Split Down":"⇧⌘D","New Tab":"⌘T","New Tab in Pane":"⌘T"]
                        let focused = sidebar || count == 1 || row.superview === window.activeTerminal?.superview
                        guard let key = shortcuts[label], button.toolTip == label + (focused ? " (" + key + ")" : "")
                        else {
                            self.results.append("unexpected_hint=\(button.toolTip ?? "-") button=\(label) focused=\(focused)")
                            self.finish(false)
                        }
                        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: rootView.superview)
                        guard row.bounds.contains(row.convert(center, from: rootView.superview)),
                              rootView.bounds.height - rootView.convert(center, from: rootView.superview).y <= 24,
                              rootView.hitTest(center) === button else { self.finish(false) }
                    }
                    row.mouseExited(with: event)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.16))
                }
            }
            checkHover(2)
            window.toggleSidebar()
            checkHover(2)
            window.toggleSidebar()
            window.stepDesk(by: 1)
            checkHover(1)
            window.stepDesk(by: -1)
            results.append("header_hover=true")
            results.append("toolbar_hit_testing=true")
            guard let divider = rootView.subviews.first(where: { $0.toolTip?.contains("resize sidebar") == true }),
                  let scroll = list.enclosingScrollView else { finish(false) }
            func dividerEvent(_ type: NSEvent.EventType, _ x: CGFloat, count: Int = 1) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 120), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
            }
            let start = divider.frame.midX
            guard rootView.hitTest(NSPoint(x: start, y: 120)) === divider else { finish(false) }
            divider.mouseDown(with: dividerEvent(.leftMouseDown, start))
            divider.mouseDragged(with: dividerEvent(.leftMouseDragged, 300))
            window.window.layoutIfNeeded()
            guard scroll.frame.width == 300, window.snapshot().sidebarWidth == 300 else { finish(false) }
            divider.mouseDown(with: dividerEvent(.leftMouseDown, 300, count: 2))
            window.window.layoutIfNeeded()
            guard window.snapshot().sidebarWidth == nil, scroll.frame.width == start else { finish(false) }
            results.append("sidebar_drag_and_reset=true")
            original.send("printf '\\033]2;NomooTest\\007'")
            original.submit()
            func currentTitle() -> String? {
                (list.view(atColumn: 0, row: 2, makeIfNecessary: true) as? SidebarCell)?.textField?.stringValue
            }
            let until = Date().addingTimeInterval(3)
            while currentTitle() != "NomooTest", Date() < until {
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            let tabID = window.focusedPaneID
            guard currentTitle() == "NomooTest" else {
                results.append("osc_source=\(original.programTitle) compact=\(original.compactProgramTitle ?? "-") row=\(currentTitle() ?? "-")")
                finish(false)
            }
            for directory in ["Projects", "Archive"] {
                let full = "zsh ~/\(directory)/nomoo"
                original.receiveTitle(full, directory: false)
                let end = Date().addingTimeInterval(2)
                func tooltip() -> String? {
                    (list.view(atColumn: 0, row: 2, makeIfNecessary: true) as? SidebarCell)?.textField?.toolTip
                }
                let sidebarTip = NomooShortcuts.tooltip(full, "desk1")
                while tooltip() != sidebarTip, Date() < end {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                }
                guard currentTitle() == "zsh · nomoo", tooltip() == sidebarTip,
                      mainTabs(rootView).contains(where: { $0.textField?.stringValue == currentTitle() && $0.toolTip == full })
                else { finish(false) }
            }
            results.append("compact_title_full_tooltip=true")
            guard window.updateItem(tabID, title: "Manual", status: nil) else { finish(false) }
            original.receiveTitle("Changed", directory: false)
            guard currentTitle() == "Manual", window.updateItem(tabID, title: "", status: nil),
                  currentTitle() == "Changed" else { finish(false) }
            window.general.titleMode = .folder
            guard currentTitle() == root.lastPathComponent else { finish(false) }
            window.general.titleMode = .fixed
            guard currentTitle() == "Terminal" else { finish(false) }
            results.append("osc_manual_and_reset=true")
            let action = #selector(NSWindow.orderOut(_:))
            let settings = AppearanceSettings(target: window.window, choose: action, clear: action,
                                              importTheme: action, resetTheme: action)
            settings.sync(GlassPreferences(), hasImage: true)
            settings.window.present(from:window.window)
            func sliders(_ view: NSView) -> [NSSlider] {
                [view as? NSSlider].compactMap { $0 } + view.subviews.flatMap { sliders($0) }
            }
            guard let panel = settings.window.contentView else { finish(false) }
            guard let backdrop = panel.subviews.compactMap({ $0 as? WindowGlass }).first,
                  !settings.window.isOpaque, settings.window.appearance?.name == .darkAqua,
                  let image = NSImage(systemSymbolName:"terminal",accessibilityDescription:nil)?
                    .cgImage(forProposedRect:nil,context:nil,hints:nil) else { finish(false) }
            WindowGlass.sync(image:image,opacity:42,transparency:55,windowBlur:12,blur:3,tint:.systemBlue)
            guard !backdrop.wallpaper.isHidden, abs(backdrop.wallpaper.alphaValue - 0.42) < 0.001,
                  backdrop.wallpaper.contentFilters.count == 1,
                  backdrop.tint.layer?.backgroundColor != nil else { finish(false) }
            WindowGlass.sync(image:nil,opacity:20,transparency:30,windowBlur:24,blur:0,tint:.clear)
            guard backdrop.wallpaper.isHidden, backdrop.wallpaper.contentFilters.isEmpty else { finish(false) }
            results.append("settings_live_glass=true")
            guard let sections = panel.subviews.compactMap({ $0 as? NSSegmentedControl }).first else { finish(false) }
            settings.syncGeneral(GeneralPreferences())
            var general = GeneralPreferences()
            settings.onGeneral = { general = $0 }
            for index in [0, 1, 2, 3, 1] {
                sections.selectedSegment = index
                sections.sendAction(sections.action, to: sections.target)
                settings.window.layoutIfNeeded()
                guard let page = panel.subviews.first(where: { $0 is NSStackView && !$0.isHidden }),
                      panel.bounds.contains(page.frame) else { finish(false) }
                if index == 2 {
                    guard let surface = original.surface, let pid = original.foregroundPID,
                          let reset = buttons(page).first(where: { $0.title == "Reset Terminal" }) else { finish(false) }
                    let switches = buttons(page).filter { button in
                        TerminalConfig.defaults.contains { $0.0 == button.identifier?.rawValue }
                    }
                    guard switches.count == 3, switches.allSatisfy({ $0.state == .on }) else { finish(false) }
                    let folder = root.appendingPathComponent(UUID().uuidString)
                    do {
                        var config = try TerminalConfig(directory: folder, migrating: general)
                        let json = try SettingsFile(directory: folder, legacy: folder, preferences: general, isolated: true)
                        var custom = general
                        custom.fontSize = 18
                        custom.wrapLines = false
                        custom.privacy = TerminalPrivacy(allowTerminalCLI: false, saveTerminalOutput: false)
                        try json.update {
                            $0.setPreferences(custom)
                            $0.shortcuts["splitDown"] = "ctrl+alt+r"
                        }
                        let loaded = try SettingsFile(directory: folder, legacy: folder, preferences: general, isolated: true)
                        let restored = loaded.value.preferences(config)
                        guard loaded.value.shortcuts["splitDown"] == "ctrl+alt+r", restored.fontSize == 18, !restored.wrapLines,
                              restored.privacy == custom.privacy,
                              config.edited(from: general, to: restored).text == config.text else { finish(false) }
                        try Data("{}".utf8).write(to: json.url)
                        do {
                            try loaded.update { $0.language = "en" }
                            finish(false)
                        } catch {
                            guard try Data(contentsOf: json.url) == Data("{}".utf8) else { finish(false) }
                        }
                        results.append("settings_json_roundtrip_conflict=true")
                        let extra = "# manual\npalette = 1=#abcdef\n"
                        try (config.text + extra).write(to: config.file, atomically: true, encoding: .utf8)
                        try config.reload()
                        let original = general
                        switches.forEach { $0.performClick(nil) }
                        let edited = config.edited(from: original, to: general)
                        try edited.save(replacing: config)
                        try config.reload()
                        guard !general.inheritWindowDirectory, config.text.contains(extra),
                              config.text.contains("macos-option-as-alt = false"),
                              config.text.contains("copy-on-select = none"),
                              config.applying(to: original).terminalOptions == general.terminalOptions,
                              engine.updateTerminal(config.text) else { finish(false) }
                        switches.forEach { $0.performClick(nil) }
                        guard general.inheritWindowDirectory, engine.updateTerminal(general.ghosttyConfig) else { finish(false) }
                        try FileManager.default.removeItem(at: folder)
                    } catch { results.append(error.localizedDescription); finish(false) }
                    results.append("terminal_config_defaults_and_edit=true")
                    let height = ghostty_surface_size(surface).cell_height_px
                    let popups = buttons(panel).compactMap { $0 as? NSPopUpButton }.filter { popup in
                        popup.itemTitles.contains("Menlo") || popup.itemTitles.contains("32 pt") ||
                            TerminalOptions.options.contains { $0.key == popup.identifier?.rawValue }
                    }
                    guard popups.count == TerminalOptions.options.count + 2,
                          let family = popups.first(where: { $0.itemTitles.contains("Menlo") }) else { finish(false) }
                    family.selectItem(withTitle: "Menlo")
                    family.sendAction(family.action, to: family.target)
                    for popup in popups where TerminalOptions.options.contains(where: { $0.key == popup.identifier?.rawValue }) {
                        popup.selectItem(at: popup.numberOfItems - 1)
                        popup.sendAction(popup.action, to: popup.target)
                    }
                    guard general.terminalOptions?.count == TerminalOptions.options.count + 1,
                          let encoded = try? JSONEncoder().encode(general),
                          let saved = try? JSONDecoder().decode(GeneralPreferences.self, from: encoded),
                          saved.ghosttyConfig == general.ghosttyConfig,
                          engine.updateTerminal(saved.ghosttyConfig),
                          ghostty_surface_size(surface).cell_height_px > height else { finish(false) }
                    reset.performClick(nil)
                    guard general.contentStyle.family == "Menlo" else { finish(false) }
                    settings.resetFont()
                    guard general.ghosttyConfig == GeneralPreferences().ghosttyConfig, !general.confirmTerminal,
                          engine.updateTerminal(general.ghosttyConfig),
                          ghostty_surface_size(surface).cell_height_px == height,
                          original.foregroundPID == pid else { finish(false) }
                    results.append("terminal_options_apply_reset=true")
                }
                if index == 0 {
                    guard let cli = buttons(page).first(where: { $0.identifier?.rawValue == "allowTerminalCLI" }),
                          let output = buttons(page).first(where: { $0.identifier?.rawValue == "saveTerminalOutput" }),
                          let check = buttons(page).first(where: { $0.title.hasPrefix("Confirm before") }) else { finish(false) }
                    cli.performClick(nil)
                    output.performClick(nil)
                    guard !general.privacy.allowTerminalCLI, !general.privacy.saveTerminalOutput else { finish(false) }
                    cli.performClick(nil)
                    output.performClick(nil)
                    guard general.privacy == TerminalPrivacy() else { finish(false) }
                    results.append("privacy_switches=true")
                    check.performClick(nil)
                    guard !general.confirmTerminal else { finish(false) }
                }
            }
            results.append("settings_sections=true")
            guard let picker = buttons(panel).first(where: { $0.identifier?.rawValue == "interfaceLanguage" }) as? NSPopUpButton,
                  let pid = original.foregroundPID else { finish(false) }
            settings.onLanguage = { AppLanguage.current = $0 }
            picker.selectItem(withTitle: "简体中文")
            picker.sendAction(picker.action, to: picker.target)
            window.refreshLanguage()
            let translated = AppearanceSettings(target: window.window, choose: action, clear: action,
                                                importTheme: action, resetTheme: action)
            translated.syncGeneral(general)
            guard translated.window.title == "设置",
                  let body = translated.window.contentView,
                  let tabs = body.subviews.compactMap({ $0 as? NSSegmentedControl }).first,
                  localized("%d seconds", 5) == "5 秒",
                  localized("%@ “%@”?", localized("Close"), "Test") == "确定要关闭“Test”吗？" else { finish(false) }
            for (index, name) in ["通用", "外观", "终端", "快捷键"].enumerated() {
                tabs.selectedSegment = index
                tabs.sendAction(tabs.action, to: tabs.target)
                translated.window.layoutIfNeeded()
                guard tabs.label(forSegment: index) == name,
                      let page = body.subviews.first(where: { $0 is NSStackView && !$0.isHidden }),
                      body.bounds.contains(page.frame) else { finish(false) }
            }
            picker.selectItem(withTitle: "English")
            picker.sendAction(picker.action, to: picker.target)
            window.refreshLanguage()
            guard localized("Settings") == "Settings", original.foregroundPID == pid else { finish(false) }
            results.append("language_switch_preserves_session=true")
            let controlsToTest = sliders(panel)
            guard controlsToTest.count == 5 else { finish(false) }
            var changes = 0
            settings.onChange = { value in
                changes += 1
                window.previewGlass(opacity: value.opacity, transparency: value.transparency, windowBlur: value.windowBlur, blur: value.blur, tint: value.overlay)
            }
            window.setBackgroundImage(NSImage(named: NSImage.applicationIconName)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            for slider in controlsToTest {
                guard slider.isContinuous, slider.frame.width > 0 else { finish(false) }
                slider.doubleValue = 12
                slider.sendAction(slider.action, to: slider.target)
            }
            guard changes == 5 else { finish(false) }
            guard let popup = buttons(panel).first(where: { $0.identifier?.rawValue == "tintPreset" }) as? NSPopUpButton else { finish(false) }
            var preview = GlassPreferences()
            settings.onChange = { preview = $0 }
            for (name, rgb) in [("Midnight", 0x101827), ("Forest", 0x10201B), ("Obsidian", 0x17181A), ("Graphite", 0x292929)] {
                popup.selectItem(withTitle: name)
                popup.sendAction(popup.action, to: popup.target)
                guard preview.tint == rgb, preview.strength > 0 else { finish(false) }
            }
            popup.selectItem(withTitle: "Clear")
            popup.sendAction(popup.action, to: popup.target)
            guard preview.strength == 0 else { finish(false) }
            func hexField(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable { return field }
                return view.subviews.compactMap { hexField($0) }.first
            }
            guard let field = hexField(panel) else { finish(false) }
            for input in ["#567abc", "#invalid"] {
                field.stringValue = input
                settings.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
                guard preview.tint == 0x567abc, preview.strength > 0 else { finish(false) }
            }
            guard let data = try? JSONEncoder().encode(preview),
                  let saved = try? JSONDecoder().decode(GlassPreferences.self, from: data),
                  saved.customTint == 0x567abc else { finish(false) }
            results.append("tint_presets_and_hex=true")
            settings.onChange = { value in
                window.previewGlass(opacity: value.opacity, transparency: value.transparency, windowBlur: value.windowBlur, blur: value.blur, tint: value.overlay)
            }
            // Closing settings or a modal alert can transfer activation to another app.
            // AppKit may consume the first click of an inactive window for activation.
            func requireKeyWindow(_ target: NSWindow) {
                if NSApp.isActive && target.isKeyWindow { return }
                target.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                let deadline = Date().addingTimeInterval(3)
                var requestedActivation = false
                while (!NSApp.isActive || !target.isKeyWindow) && Date() < deadline {
                    if !requestedActivation, !NSApp.isActive, deadline.timeIntervalSinceNow < 2.6 {
                        requestedActivation = true
                        self.activateTestInstance()
                    }
                    // A nested RunLoop alone will not dispatch AppKit activation events.
                    if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02),
                                                   inMode: .default, dequeue: true) {
                        NSApp.sendEvent(event)
                    }
                    if NSApp.isActive && !target.isKeyWindow { target.makeKeyAndOrderFront(nil) }
                }
                guard NSApp.isActive, target.isKeyWindow else {
                    self.results.append("sidebar_window_activation_failed active=\(NSApp.isActive) key=\(target.isKeyWindow) front=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0) pid=\(getpid())")
                    self.finish(false)
                }
            }
            func dismissSettings(_ key:String,_ code:UInt16,_ flags:NSEvent.ModifierFlags) {
                requireKeyWindow(settings.window)
                let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:settings.window.windowNumber,
                    context:nil,characters:key,charactersIgnoringModifiers:key,isARepeat:false,keyCode:code)!
                NSApp.sendEvent(event)
                guard !settings.window.isVisible, window.window.isKeyWindow else { finish(false) }
            }
            dismissSettings("w",13,.command)
            settings.window.present(from:window.window)
            settings.sync(GlassPreferences(), hasImage: false)
            window.setBackgroundImage(nil)
            let enabled = controlsToTest.filter { $0.isEnabled }
            guard enabled.count == 3 else { finish(false) }
            for slider in enabled {
                slider.doubleValue = 36
                slider.sendAction(slider.action, to: slider.target)
            }
            guard window.appliedWindowBlur == 36 else { finish(false) }
            window.previewGlass(opacity: 20, transparency: 55, windowBlur: 0, blur: 0)
            guard window.appliedWindowBlur == 0 else { finish(false) }
            dismissSettings("\u{1b}",53,[])
            window.setBackgroundImage(nil)
            window.previewGlass(opacity: 20, transparency: 30, windowBlur: 24, blur: 0)
            window.window.makeKeyAndOrderFront(nil)
            results.append("glass_settings_preview=true")
            func click(_ row: Int, _ action: String) {
                requireKeyWindow(window.window)
                guard let view = list.view(atColumn: 0, row: row, makeIfNecessary: true),
                      let button = buttons(view).first(where: { $0.accessibilityLabel() == action }) else { self.finish(false) }
                guard let event = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero,
                    modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber,
                    context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { self.finish(false) }
                view.mouseExited(with: event)
                if row != 0 || (action != "Collapse" && action != "Expand") {
                    let deadline = Date().addingTimeInterval(1)
                    while !button.isHidden && Date() < deadline {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                    }
                    guard button.isHidden else { self.finish(false) }
                } else if button.isHidden { self.finish(false) }
                moveInside(view)
                guard !button.isHidden else { self.finish(false) }
                button.performClick(nil)
                self.results.append("row=\(row) action=\(action) count=\(list.numberOfRows)")
            }
            guard list.rect(ofRow: 1).height > list.rect(ofRow: 2).height else { finish(false) }
            click(0, "Collapse")
            guard list.numberOfRows == 1, list.workspaceRows == 0..<1, list.deskRows == nil else { finish(false) }
            click(0, "Expand")
            guard list.numberOfRows == 5 else { finish(false) }
            click(1, "Collapse Desk")
            guard list.numberOfRows == 3, list.deskRows == 1..<2, sidebarCell(1)?.regularTabsButton == nil,
                  window.containsPane(right) else { finish(false) }
            window.markUnread(right)
            guard window.focusPane(second), window.focusPane(left), list.numberOfRows == 3,
                  list.deskRows == 1..<2, window.isUnread(right) else { finish(false) }
            click(1, "Expand Desk")
            guard list.numberOfRows == 5, sidebarCell(3)?.unreadDot != nil,
                  sidebarCell(1)?.regularTabsButton == nil else { finish(false) }
            window.syncActivity([], count: 0)
            guard list.numberOfRows == 3, sidebarCell(1)?.inlineTabID != nil,
                  window.performCommand("toggleDesk"), sidebarCell(1)?.regularTabsButton?.title == "−1",
                  window.performCommand("toggleDesk"), list.numberOfRows == 4, list.deskRows == 1..<3,
                  sidebarCell(1)?.regularTabsButton?.title == "+1",
                  sidebarCell(1)?.regularTabsButton?.toolTip?.contains("⌃⌘]") == true else { finish(false) }
            guard window.performCommand("toggleDesk"), list.numberOfRows == 5, list.deskRows == 1..<4 else { finish(false) }
            results.append("sidebar_collapse_expand=true")
            respondToConfirmation("cancel", staleReturnFrom: window.window)
            click(3, "Close")
            guard window.containsPane(right) else { finish(false) }
            results.append("stale_parent_return_ignored=true")
            respondToConfirmation("control-w")
            click(3, "Close")
            guard !window.containsPane(right), list.numberOfRows == 3,
                  sidebarCell(1)?.inlineTabID != nil, sidebarCell(1)?.disclosure != nil,
                  !window.canPerformCommand("toggleDesk"), window.canPerformCommand("toggleDeskDisclosure")
            else { finish(false) }
            respondToConfirmation("default")
            click(2, "Delete Desk")
            guard !window.containsPane(second), list.numberOfRows == 2 else { finish(false) }
            let originalSurface = original.surface
            let originalPID = original.foregroundPID
            var archived: WorkspaceState?
            window.persistArchive = { _, _, workspace, done in archived = workspace; done(.success(())) }
            respondToConfirmation("default")
            click(0, "Close")
            guard let archived, archived.id == workspace.id, archived.desks.first?.showsRegularTabs != true,
                  original.isHidden, original.surface != nil,
                  original.surface == originalSurface, window.archived[workspace.id] != nil else { finish(false) }
            original.send("printf '\\nARCHIVED_OUTPUT_OK\\n'")
            original.submit()
            let deadline = Date().addingTimeInterval(3)
            while original.snapshot()?.contains("\nARCHIVED_OUTPUT_OK") != true && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            }
            let archiveStore = WorkspaceStore(url: self.root.appendingPathComponent("archive-state.json"))
            let historyID = archived.desks[0].focus
            guard (try? window.saveHistory(to: archiveStore, includeActive: false)) != nil,
                  archiveStore.history(historyID)?.contains("ARCHIVED_OUTPUT_OK") == true,
                  original.snapshot()?.contains("\nARCHIVED_OUTPUT_OK") == true,
                  window.openWorkspace(archived) != nil, window.state.selectedWorkspace == workspace.id,
                  window.state.workspaces.first(where: { $0.id == workspace.id })?.desks.first?.showsRegularTabs != true,
                  window.activeTerminal === original, original.foregroundPID == originalPID,
                  original.surface == originalSurface, window.archived.isEmpty else { finish(false) }
            results.append("archive_preserves_live_shell_and_output=true")
            results.append("sidebar_confirm_cancel_control_w_delete_reopen=true")
            let first = window.focusedPaneID
            guard let next = window.newTab(), let deskRow = list.deskRows?.lowerBound,
                  sidebarCell(deskRow)?.inlineTabID != nil, window.performCommand("toggleDesk"),
                  sidebarCell(deskRow)?.regularTabsButton?.title == "−1" else { finish(false) }
            let single = mainTabs(rootView)
            guard single.count == 2 else { finish(false) }
            window.window.layoutIfNeeded()
            for tab in single {
                guard let label = tab.textField, let cell = label.cell,
                      label.bounds.width >= cell.cellSize.width else { finish(false) }
            }
            verifyStyle(single[0], .unselected)
            verifyStyle(single[1], window.window.isKeyWindow ? .active : .selected)
            results.append("main_and_sidebar_tab_styles=true")
            guard let other = window.newDesk() else { finish(false) }
            guard window.newWorkspace(directory: root) != nil else { finish(false) }
            let extra = window.focusedPaneID
            // The fresh workspace created by archiving the last workspace occupies slot 1.
            navigation.modifiers?(.command)
            checkHints([1: "⌘1", 4: "⌘2", 5: "⌘3", 6: "⌘4", 8: "⌘5"])
            key(19, "2", .command, first)
            key(21, "4", .command, other)
            key(23, "5", .command, extra)
            navigation.modifiers?([])
            for _ in 0..<4 {
                key(19, "@", [.command, .shift], extra)
                key(19, "2", [.command, .control], other)
                key(20, "3", .command, next)
                key(48, "\t", .control, first)
                key(48, "\t", [.control, .shift], next)
                key(30, "}", [.command, .shift], first)
                key(33, "{", [.command, .shift], next)
                key(30, "]", .command, other)
                key(20, "3", [.command, .control], extra)
            }
            results.append("sidebar_hover_and_keyboard_focus=true")
            func clickTitle(_ row: Int, count: Int = 1) {
                requireKeyWindow(window.window)
                list.scrollRowToVisible(row)
                window.window.layoutIfNeeded()
                guard let cell = list.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCell,
                      let title = cell.textField else { self.finish(false) }
                let point = title.convert(NSPoint(x: title.bounds.midX, y: title.bounds.midY), to: nil)
                guard list.row(at: list.convert(point, from: nil)) == row else { self.finish(false) }
                func mouse(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
                }
                let down = mouse(.leftMouseDown)
                NSApp.postEvent(mouse(.leftMouseUp), atStart: true)
                window.window.sendEvent(down)
            }
            func settle() {
                RunLoop.main.run(until: Date().addingTimeInterval(NSEvent.doubleClickInterval + 0.12))
            }
            let expanded = list.numberOfRows
            clickTitle(0)
            settle()
            results.append("first_click selected=\(list.selectedRow) start=\(list.workspaceRows?.lowerBound ?? -1) rows=\(list.numberOfRows)/\(expanded) key=\(window.window.isKeyWindow)")
            guard list.workspaceRows?.lowerBound == 0, list.numberOfRows == expanded else { finish(false) }
            results.append("first_click_selects=true")
            clickTitle(0)
            settle()
            guard list.numberOfRows == expanded, let arrow = sidebarCell(0)?.disclosure else { finish(false) }
            arrow.performClick(nil)
            guard list.workspaceRows == 0..<1 else { finish(false) }
            navigation.modifiers?(.command)
            checkHints([3: "⌘1", 4: "⌘2", 5: "⌘3", 7: "⌘4"])
            navigation.modifiers?([])
            results.append("selected_click_preserves_expansion=true")
            clickTitle(0)
            clickTitle(0, count: 2)
            settle()
            guard window.window.attachedSheet == nil, list.numberOfRows == expanded,
                  let sidebar = list.target as? WorkspaceSidebar else { finish(false) }
            let desk = sidebar.rows[1]
            guard case .desk(let wasExpanded) = desk.kind, window.focusPane(extra) else { finish(false) }
            clickTitle(1)
            clickTitle(1, count: 2)
            settle()
            guard sidebar.rows[1].active, sidebar.rows[1].kind == .desk(expanded: !wasExpanded),
                  window.window.attachedSheet == nil, window.focusPane(extra) else { finish(false) }
            clickTitle(0)
            clickTitle(0, count: 2)
            settle()
            guard list.workspaceRows == 0..<1, window.window.attachedSheet == nil else { finish(false) }
            sidebarCell(0)?.disclosure?.performClick(nil)
            sidebarCell(1)?.disclosure?.performClick(nil)
            settle()
            guard list.numberOfRows == expanded else { finish(false) }
            results.append("double_click_selects_and_toggles_workspace_and_desk=true")
            let previous = Set(window.state.workspaces.map(\.id))
            guard let emptied = window.newWorkspace(directory: root, name: "Remove last tab"),
                  let removed = window.activeTerminal else { finish(false) }
            respondToConfirmation("cancel")
            window.closePane()
            guard window.activeTerminal === removed, removed.surface != nil else { finish(false) }
            respondToConfirmation("command-w")
            window.closePane()
            guard Set(window.state.workspaces.map(\.id)) == previous, removed.surface == nil,
                  window.archived[emptied.id] == nil else { finish(false) }
            results.append("last_tab_destroys_desk_and_workspace=true")
            guard let saved = window.newWorkspace(directory: root, name: "Delete history"),
                  let live = window.activeTerminal else { finish(false) }
            respondToConfirmation("default")
            window.closeWorkspace()
            guard window.archived[saved.id] != nil, live.surface != nil else { finish(false) }
            window.destroyArchive(saved.id)
            guard window.archived[saved.id] == nil, live.surface == nil else { finish(false) }
            results.append("destroy_archive_releases_terminal=true")
            let firstWorkspace = window.state.workspaces[0]
            guard firstWorkspace.desks.count == 1 else { finish(false) }
            respondToConfirmation("default")
            click(1, "Delete Desk")
            guard !window.state.workspaces.contains(where: { $0.id == firstWorkspace.id }),
                  window.archived[firstWorkspace.id] == nil else { finish(false) }
            results.append("last_desk_destroys_workspace=true")
            finish(true)
        }
        if visibility {
            startVisibility(in: window, terminal: original)
            return
        }
        if grid {
            checkWorkspaceGrid(in: window)
            return
        }
        if let agentFixture {
            checkAgent(.codex, in: window, fixture: agentFixture)
            return
        }
        wait(for: { original.foregroundPID != nil }) {
            original.send("test \"$NOMOO_PANE_ID\" = '\(window.focusedPaneID.uuidString)' && cd child && printf 'NOMOO_CWD_READY\\n'")
            original.submit()
            self.wait(for: {
                original.snapshot()?.contains("\nNOMOO_CWD_READY") == true &&
                    original.workingDirectory?.lastPathComponent == "child"
            }) { self.checkSplit(in: window, original: original) }
        }
    }

    @MainActor
    private struct GridPane {
        let id: UUID
        let terminal: TerminalView

        func shellPID(from screen: [String]) -> pid_t? {
            guard screen.contains(id.uuidString),
                  let line = screen.first(where: { $0.hasPrefix("GRID_PID=") }),
                  let pid = pid_t(line.dropFirst("GRID_PID=".count)), pid > 0 else { return nil }
            return pid
        }

        var screen: [String] {
            (terminal.snapshot() ?? "").split(separator: "\n").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private struct GridWorkspace {
        let id: UUID
        let left: GridPane
        let right: GridPane
        var panes: [GridPane] { [left, right] }
    }

    private func checkWorkspaceGrid(in window: WorkspaceWindow) {
        var workspaces: [GridWorkspace] = []
        for index in 0..<10 {
            if index > 0, window.newWorkspace(directory: root, name: "Grid \(index + 1)") == nil {
                results.append("failure_stage=create_workspace_\(index + 1)")
                finish(false)
            }
            let leftID = window.focusedPaneID
            guard let left = window.activeTerminal, let rightID = window.split(.sideBySide),
                  let right = window.activeTerminal, right !== left else {
                results.append("failure_stage=create_split_\(index + 1)")
                finish(false)
            }
            workspaces.append(GridWorkspace(id: window.state.selectedWorkspace,
                                            left: GridPane(id: leftID, terminal: left),
                                            right: GridPane(id: rightID, terminal: right)))
        }
        let panes = workspaces.flatMap(\.panes)
        guard Set(workspaces.map(\.id)).count == 10, Set(panes.map(\.id)).count == 20,
              Set(panes.map { ObjectIdentifier($0.terminal) }).count == 20 else { finish(false) }
        results.append("workspace_count=\(workspaces.count)")
        results.append("pane_count=\(panes.count)")
        wait(for: { panes.allSatisfy { $0.terminal.foregroundPID != nil } }) {
            self.armGridWorkload(in: window, workspaces: workspaces, panes: panes)
        }
    }

    private func armGridWorkload(in window: WorkspaceWindow, workspaces: [GridWorkspace], panes: [GridPane]) {
        let command = """
        printf '\\nGRID_PID=%d\\n%s\\n' "$$" "$NOMOO_PANE_ID"; for i in {1..100}; do if [[ -f grid-release ]]; then printf '\\nGRID_DONE=%d\\n' "$$"; break; fi; /bin/sleep .1; done
        """
        for workspace in workspaces {
            window.stepWorkspace(by: 1)
            guard gridShows(workspace, in: window, panes: panes) else { finish(false) }
            for pane in workspace.panes {
                guard window.focusPane(pane.id), window.window.firstResponder === pane.terminal else { finish(false) }
                pane.terminal.send(command)
                pane.terminal.submit()
            }
        }
        results.append("all_workspaces_present_two_split_views=true")
        wait(for: { panes.allSatisfy { $0.shellPID(from: $0.screen) != nil } }) {
            let pids = panes.compactMap { $0.shellPID(from: $0.screen) }
            guard Set(pids).count == 20, let selected = workspaces.last,
                  self.gridShows(selected, in: window, panes: panes),
                  zip(panes, pids).allSatisfy({ !$0.0.screen.contains("GRID_DONE=\($0.1)") })
            else { self.finish(false) }
            self.results.append("unique_shell_pids=\(pids.count)")
            self.results.append("panes_presented_at_release=2")
            self.results.append("panes_hidden_at_release=18")
            self.results.append("window_unoccluded_at_release=\(window.window.occlusionState.contains(.visible))")
            let release = self.root.appendingPathComponent("grid-release")
            do { try Data().write(to: release, options: .atomic) }
            catch { self.finish(false) }
            self.wait(for: { zip(panes, pids).allSatisfy { $0.0.screen.contains("GRID_DONE=\($0.1)") } }) {
                guard self.gridShows(selected, in: window, panes: panes) else { self.finish(false) }
                self.results.append("hidden_panes_with_output_before_reselection=18")
                self.checkGridRestoration(in: window, workspaces: workspaces, panes: panes, pids: pids)
            }
        }
    }

    private func gridShows(_ workspace: GridWorkspace, in window: WorkspaceWindow, panes: [GridPane]) -> Bool {
        let shown = panes.filter { !$0.terminal.isHidden }
        return window.state.selectedWorkspace == workspace.id &&
            window.focusedPaneID == workspace.right.id && window.window.firstResponder === workspace.right.terminal &&
            shown.map(\.id) == workspace.panes.map(\.id) &&
            shown.allSatisfy { $0.terminal.window === window.window && !$0.terminal.bounds.isEmpty }
    }

    private func checkGridRestoration(in window: WorkspaceWindow, workspaces: [GridWorkspace], panes: [GridPane],
                                      pids: [pid_t]) {
        for (index, workspace) in workspaces.enumerated() {
            window.stepWorkspace(by: 1)
            guard gridShows(workspace, in: window, panes: panes) else { finish(false) }
            results.append("workspace_\(index + 1)_id=\(workspace.id)")
            for (pane, pid) in zip(workspace.panes, pids[(2 * index)..<(2 * (index + 1))]) {
                guard window.containsPane(pane.id), pane.terminal.foregroundPID == pid,
                      pane.screen.contains("GRID_DONE=\(pid)") else { finish(false) }
                results.append("pane_\(pane.id)_shell_pid=\(pid)")
            }
        }
        results.append("reselected_workspaces_preserving_identity_output_and_focus=\(workspaces.count)")
        window.dispose()
        guard panes.allSatisfy({ $0.terminal.surface == nil }) else { finish(false) }
        wait(for: { pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH } }) {
            self.results.append("released_surfaces=\(panes.count)")
            self.results.append("exited_shell_processes=\(pids.count)")
            self.finish(true)
        }
    }

    private func checkSplit(in window: WorkspaceWindow, original: TerminalView) {
        window.window.layoutIfNeeded()
        let before = original.bounds.width
        let originalID = window.focusedPaneID
        guard let splitID = window.split(.sideBySide), let active = window.activeTerminal, active !== original else {
            finish(false)
        }
        terminalUnderTest = active
        wait(for: {
            active.workingDirectory?.lastPathComponent == "child" && active.bounds.width > 0 &&
                original.bounds.width < before && window.window.firstResponder === active
        }) {
            self.results.append("pane_id_reaches_shell_environment=true")
            self.results.append("split_inherits_shell_directory_and_focus=true")
            var openedFile: FileReference?
            window.openReference = { url, line, owner, _ in
                if owner === window.window { openedFile = FileReference(url: url, line: line) }
            }
            original.openFile?("nomoo-tui.txt:1:4", false)
            window.openReference = nil
            let expected = self.root.appendingPathComponent("child/nomoo-tui.txt").standardizedFileURL
            guard openedFile == FileReference(url: expected, line: 1),
                  window.window.firstResponder === original, window.focusPane(splitID) else { self.finish(false) }
            self.results.append("file_reference_uses_live_pane_directory_and_line_before_column=true")
            self.results.append("file_reference_activates_originating_split_before_preview=true")
            window.markUnread(originalID)
            guard window.unreadPane == originalID, window.window.firstResponder === active,
                  window.focusPane(originalID), window.window.firstResponder === original, window.unreadPane == nil,
                  window.focusPane(splitID) else { self.finish(false) }
            self.results.append("unread_delivery_preserves_focus_and_jump_selects_original_pane=true")
            active.send("sleep 1 && printf 'NOMOO_WORKSPACE_BACKGROUND\\n'")
            active.submit()
            guard window.newWorkspace(directory: self.root, name: "Second") != nil else {
                self.finish(false)
            }
            self.wait(for: { active.isHidden && active.snapshot()?.contains("\nNOMOO_WORKSPACE_BACKGROUND") == true }) {
                window.stepWorkspace(by: -1)
                guard window.focusedPaneID == splitID, window.activeTerminal === active,
                      window.window.firstResponder === active, !active.isHidden else { self.finish(false) }
                window.newTab()
                guard let newTab = window.activeTerminal, newTab !== active, active.isHidden else {
                    self.finish(false)
                }
                window.stepTab(by: -1)
                guard window.activeTerminal === active, window.window.firstResponder === active else {
                    self.finish(false)
                }
                self.results.append("workspace_switch_preserves_background_output_and_focus=true")
                self.results.append("tab_switch_restores_focus=true")
                let previousWidth = active.bounds.width
                window.window.setContentSize(NSSize(width: 880, height: 560))
                window.window.layoutIfNeeded()
                self.wait(for: {
                    guard let surface = active.surface else { return false }
                    let size = ghostty_surface_size(surface)
                    let width = active.convertToBacking(active.bounds).width
                    return active.bounds.width > 0 && active.bounds.width < previousWidth &&
                        original.bounds.width > 0 && size.width_px == UInt32(width)
                }) {
                    self.results.append("resize_keeps_both_split_frames=true")
                    self.checkFullScreenTUI(active, in: window)
                }
            }
        }
    }

    private func checkFullScreenTUI(_ terminal: TerminalView, in window: WorkspaceWindow) {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/vim") else { finish(false) }
        terminal.send("LC_ALL=en_US.UTF-8 /usr/bin/vim -Nu NONE -i NONE -n ./nomoo-tui.txt && printf 'NOMOO_TUI_EXIT\\n'")
        terminal.submit()
        wait(for: {
            terminal.snapshot()?.split(separator: "\n").contains {
                $0.trimmingCharacters(in: .whitespaces) == "NOMOO_TUI_终端"
            } == true
        }) {
            self.results.append("fullscreen_vim_renders_wide_characters=true")
            terminal.insertText(":q!", replacementRange: NSRange(location: NSNotFound, length: 0))
            terminal.submit()
            self.wait(for: { terminal.snapshot()?.contains("\nNOMOO_TUI_EXIT") == true }) {
                self.results.append("fullscreen_tui_returns_to_shell=true")
                self.checkWorkspaceClose(in: window)
            }
        }
    }

    private func checkWorkspaceClose(in window: WorkspaceWindow) {
        let originalWorkspace = window.state.selectedWorkspace
        window.stepWorkspace(by: 1)
        let closingWorkspace = window.state.selectedWorkspace
        let closingPane = window.focusedPaneID
        guard closingWorkspace != originalWorkspace, let terminal = window.activeTerminal else { finish(false) }
        terminalUnderTest = terminal
        var closeChecks = 0
        window.allowClose = { closeChecks += 1; return false }

        terminal.send("exit")
        terminal.submit()
        wait(for: { terminal.surface.map { ghostty_surface_process_exited($0) } == true }) {
            // Ghostty waits for an acknowledgement key after the child exits.
            terminal.submit()
            self.wait(for: { closeChecks > 0 }) {
            guard window.state.selectedWorkspace == closingWorkspace, window.containsPane(closingPane),
                  let surface = terminal.surface, ghostty_surface_process_exited(surface) else { self.finish(false) }
            self.results.append("last_pane_exit_respects_workspace_panel_cancel=true")

            self.respondToConfirmation("default")
            window.closeWorkspace()
            guard closeChecks == 2, window.state.selectedWorkspace == closingWorkspace,
                  window.containsPane(closingPane) else { self.finish(false) }
            self.results.append("close_workspace_respects_workspace_panel_cancel=true")

            window.allowClose = { true }
            self.respondToConfirmation("default")
            window.closeWorkspace()
            guard window.state.selectedWorkspace == originalWorkspace,
                  !window.containsPane(closingPane), window.state.workspaces.count == 1 else { self.finish(false) }
            self.checkNavigationDuringPanelClose(in: window)
            }
        }
    }

    @discardableResult
    private func respondToConfirmation(_ action: String, staleReturnFrom parent: NSWindow? = nil) -> Timer {
        let started = ProcessInfo.processInfo.systemUptime
        var requestedActivation = false
        let timer = Timer(timeInterval: 0.02, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard ProcessInfo.processInfo.systemUptime - started < 5 else {
                    timer.invalidate()
                    self.results.append("confirmation_not_ready=\(action)")
                    self.finish(false)
                }
                guard let modal = NSApp.modalWindow, modal.isVisible, modal.isKeyWindow, NSApp.isActive else {
                    if !requestedActivation, !NSApp.isActive, NSApp.modalWindow?.isVisible == true,
                       ProcessInfo.processInfo.systemUptime - started > 0.4 {
                        requestedActivation = true
                        self.activateTestInstance()
                    }
                    return
                }
                timer.invalidate()
                let isW = action == "control-w" || action == "command-w"
                let key = action == "cancel" ? "\u{1b}" : isW ? "w" : "\r"
                let code: UInt16 = action == "cancel" ? 53 : isW ? 13 : 36
                @MainActor func send(_ window: NSWindow, _ key: String, _ code: UInt16,
                          _ flags: NSEvent.ModifierFlags, _ timestamp: TimeInterval, repeatKey: Bool = false) {
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: flags, timestamp: timestamp, windowNumber: window.windowNumber,
                        context: nil, characters: key, charactersIgnoringModifiers: key,
                        isARepeat: repeatKey, keyCode: code) else { self.finish(false) }
                    // An activation change between posting and dispatch would
                    // correctly cause AppKit to reject a key for an inactive dialog.
                    NSApp.sendEvent(event)
                }
                if let parent {
                    send(parent, "\r", 36, [], ProcessInfo.processInfo.systemUptime)
                    send(modal, "\r", 36, [], started - 1)
                    send(modal, "\r", 36, [], ProcessInfo.processInfo.systemUptime, repeatKey: true)
                }
                send(modal, key, code, action == "command-w" ? .command : isW ? .control : [],
                     ProcessInfo.processInfo.systemUptime)
                let timeout = Timer(timeInterval: 2, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        guard NSApp.modalWindow === modal else { return }
                        self.results.append("confirmation_timeout=\(action)")
                        self.finish(false)
                    }
                }
                RunLoop.main.add(timeout, forMode: .modalPanel)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        return timer
    }

    private func checkNavigationDuringPanelClose(in window: WorkspaceWindow) {
        guard let background = window.newWorkspace(directory: root, name: "Background exit"),
              let backgroundTerminal = window.activeTerminal,
              let destination = window.newWorkspace(directory: root, name: "Destination"),
              let destinationTerminal = window.activeTerminal,
              let anchor = window.newWorkspace(directory: root, name: "Current workspace"),
              let anchorTerminal = window.activeTerminal else { finish(false) }
        if window.state.sidebarVisible { window.toggleSidebar() }

        // Deliver the same exit callback that can run inside the panel's modal loop.
        window.allowClose = {
            backgroundTerminal.closeRequested?(false)
            return true
        }
        window.stepWorkspace(by: -1)
        guard !window.state.workspaces.contains(where: { $0.id == background.id }),
              window.state.selectedWorkspace == destination.id,
              window.window.firstResponder === destinationTerminal else { finish(false) }
        results.append("workspace_switch_keeps_destination_after_background_exit=true")

        window.allowClose = {
            anchorTerminal.closeRequested?(false)
            return true
        }
        guard !window.focusPane(anchor.desks[0].focus),
              !window.state.workspaces.contains(where: { $0.id == anchor.id }),
              window.state.selectedWorkspace == destination.id,
              window.window.firstResponder === destinationTerminal else { finish(false) }
        results.append("focus_rejects_target_that_exits_during_panel_confirmation=true")
        window.allowClose = nil
        finish(true)
    }

    private func checkAgent(_ agent: Agent, in window: WorkspaceWindow, fixture: AgentFixture) {
        guard let terminal = window.activeTerminal else { finish(false) }
        terminalUnderTest = terminal
        wait(for: { terminal.foregroundPID != nil }) {
            terminal.send("printf '\\nNOMOO_AGENT_SHELL_READY\\n'")
            terminal.submit()
            self.wait(for: {
                terminal.snapshot()?.contains("\nNOMOO_AGENT_SHELL_READY\n") == true
            }) {
                terminal.send(fixture.command(for: agent))
                terminal.submit()
                self.wait(for: {
                    terminal.snapshot()?.contains(agent.prompt) == true
                }, deadline: Date().addingTimeInterval(15)) {
                    self.checkAgentAfterStartup(agent, terminal: terminal, window: window, fixture: fixture)
                }
            }
        }
    }

    private func checkAgentAfterStartup(_ agent: Agent, terminal: TerminalView, window: WorkspaceWindow,
                                        fixture: AgentFixture) {
        results.append("\(agent.rawValue)_tui_started=true")
        let pane = window.focusedPaneID
        guard window.newWorkspace(directory: root, name: "Agent background fixture") != nil,
              terminal.isHidden else { finish(false) }
        window.stepWorkspace(by: -1)
        guard window.focusedPaneID == pane, window.window.firstResponder === terminal,
              !terminal.isHidden, terminal.snapshot()?.contains(agent.prompt) == true else { finish(false) }
        results.append("\(agent.rawValue)_workspace_switch_preserves_tui_and_focus=true")
        openAgentPanel(agent, terminal: terminal)
        wait(for: {
            terminal.snapshot()?.contains(agent.panel) == true
        }) {
            self.results.append("\(agent.rawValue)_local_panel_opened=true")
            self.press(53, text: "\u{1b}", unmodified: "\u{1b}", on: terminal)
            self.wait(for: {
                let screen = terminal.snapshot() ?? ""
                return !screen.contains(agent.panel) && screen.contains(agent.prompt)
            }) {
                self.exitAgent(agent, terminal: terminal)
                self.wait(for: {
                    terminal.snapshot()?.contains("\nNOMOO_AGENT_\(agent.rawValue)_EXIT=0") == true
                }) {
                    guard let versionLine = terminal.snapshot()?.split(separator: "\n").first(where: {
                        $0.hasPrefix(agent.versionPrefix)
                    }) else { self.finish(false) }
                    self.results.append("\(agent.rawValue)_version=\(versionLine)")
                    self.results.append("\(agent.rawValue)_tui_returns_to_shell=true")
                    if agent == .codex {
                        guard window.newWorkspace(directory: self.root, name: "OpenCode fixture") != nil
                        else { self.finish(false) }
                        self.checkAgent(.opencode, in: window, fixture: fixture)
                    } else { self.finish(true) }
                }
            }
        }
    }

    private func openAgentPanel(_ agent: Agent, terminal: TerminalView) {
        switch agent {
        case .codex: typeCommand("/status", terminal: terminal)
        case .opencode: press(35, text: "\u{10}", unmodified: "p", flags: .control, on: terminal)
        }
    }

    private func exitAgent(_ agent: Agent, terminal: TerminalView) {
        switch agent {
        case .codex: typeCommand("/exit", terminal: terminal)
        case .opencode: press(8, text: "\u{03}", unmodified: "c", flags: .control, on: terminal)
        }
    }

    private func typeCommand(_ command: String, terminal: TerminalView) {
        // Codex groups rapid input into a paste burst and then treats Return
        // as a newline. Pace the test like typing a local slash command.
        for (offset, character) in command.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(offset)) {
                terminal.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(command.count) + 0.2) {
            self.wait(for: { terminal.snapshot()?.contains("› \(command)") == true }) {
                self.press(36, text: "\r", unmodified: "\r", on: terminal)
            }
        }
    }

    private func press(_ code: UInt16, text: String, unmodified: String, flags: NSEvent.ModifierFlags = [],
                       on terminal: TerminalView) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: terminal.window?.windowNumber ?? 0, context: nil,
                                               characters: text, charactersIgnoringModifiers: unmodified,
                                               isARepeat: false, keyCode: code) else { finish(false) }
            if type == .keyDown { terminal.keyDown(with: event) }
            else { terminal.keyUp(with: event) }
        }
    }

    private func resizeStep(_ controller: WorkspaceWindow, _ terminal: TerminalView, _ index: Int) {
        if index < 60 {
            if CommandLine.arguments.last == "--resize-split" {
                guard let split = terminal.superview?.superview as? NSSplitView else { finish(false) }
                split.setPosition(split.bounds.width / 2 - CGFloat(index) * 1.5, ofDividerAt: 0)
            } else {
                let width = 1040 - abs(30 - ((index + 30) % 60)) * 14
                controller.window.setContentSize(NSSize(width: width, height: 640))
            }
            controller.window.layoutIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.018) {
                self.resizeStep(controller, terminal, index + 1)
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let text = terminal.snapshot() ?? ""
                let prompts = text.components(separatedBy: "NOMOO_PATH").count - 1
                self.results.append("prompt_count=\(prompts)")
                guard let surface = terminal.surface else { self.finish(false) }
                let size = ghostty_surface_size(surface)
                self.results.append("final_width=\(size.width_px)")
                // A net shrink can still leave one old prompt prefix after reflow.
                let split = CommandLine.arguments.last == "--resize-split"
                let valid = split ? (1...2).contains(prompts) && terminal.bounds.width < 350 : prompts == 1
                self.finish(valid && text.contains("echo pending") && text.contains("BEFORE_RESIZE")
                    && size.width_px == UInt32(terminal.convertToBacking(terminal.bounds).width))
            }
        }
    }

    // Neither UI nor CLI may discard the last live tab after a failed window commit.
    private func checkCloseRecovery(_ window: WorkspaceWindow, _ original: TerminalView) async {
        let id = window.focusedPaneID
        let session = original.sessionID
        await checkHistoryRetry(window, original, id: id)
        let store = WorkspaceStore(url: root.appendingPathComponent("preflight.json"))
        let persistence = WorkspacePersistence(store: store)
        guard (try? persistence.open()) != nil,
              (try? FileManager.default.createDirectory(at: store.url, withIntermediateDirectories: false)) != nil
        else { finish(false) }
        let checkpoints = WorkspaceCheckpoints(persistence: persistence, windows: { [weak window] in
            [window].compactMap { $0 }
        }, report: { _, _ in self.finish(false) })
        var commits = [Bool]()
        var retirements = [UUID]()
        var closed = 0
        window.didClose = { closed += 1 }
        window.discardHistory = { retirements.append($0) }
        window.commitWindowClose = { interactive, _, done in commits.append(interactive); done(false) }
        guard let scope = try? RemovalScope(action: "tab.close", id: id, item: window.state.workspaces[0], window: window),
              scope.removeWorkspace else { finish(false) }
        var committed: Bool?
        window.commitRemoval(scope, checkpoints: checkpoints, validate: { true }) { committed = $0 }
        guard committed == false else { finish(false) }
        window.closePane(id, confirm: false)
        guard closed == 0, commits == [false, true], retirements.isEmpty, !window.shutdownPending,
              !window.window.ignoresMouseEvents, window.window.firstResponder === original,
              window.containsPane(id), original.surface != nil, original.sessionID == session else { finish(false) }
        results.append("last_tab_failed_commit_preserves_session_and_history=true")

        // Leave a file-only window to exercise normal close without a confirmation dialog.
        let url = root.appendingPathComponent("close.txt")
        guard (try? "original".write(to: url, atomically: true, encoding: .utf8)) != nil,
              let file = window.newTab(file: url) else { finish(false) }
        window.closePane(id, confirm: false)
        guard original.surface == nil, retirements == [id], window.focusedPaneID == file else { finish(false) }
        var prepares = 0
        window.checkpointWindow = { [weak window] final, done in
            if final { DispatchQueue.main.async { done(prepares > 2) }; return }
            prepares += 1
            guard let window, window.shutdownPending, window.window.ignoresMouseEvents,
                  !window.windowShouldClose(window.window), window.newTab() == nil,
                  window.newDesk() == nil, window.newWorkspace(directory: url.deletingLastPathComponent()) == nil
            else { self.finish(false) }
            var returned = false
            checkpoints.checkpointWindow(window, final: false) { result in
                guard returned, window.shutdownPending else { self.finish(false) }
                switch result {
                case .failure:
                    guard prepares == 1 else { self.finish(false) }
                    done(false)
                case .success:
                    guard prepares > 1 else { self.finish(false) }
                    done(true)
                }
            }
            returned = true
        }
        for attempt in 1...3 {
            guard !window.windowShouldClose(window.window) else { finish(false) }
            await waitUntil { !window.shutdownPending }
            if attempt == 1 { try? FileManager.default.removeItem(at: store.url) }
            guard closed == 0, prepares == attempt,
                  commits.count == (attempt == 3 ? 3 : 2), !window.window.ignoresMouseEvents, !window.shutdownPending,
                  window.containsPane(file), window.focusedPaneID == file else { finish(false) }
        }
        window.commitWindowClose = { interactive, _, done in commits.append(interactive); done(true) }
        guard !window.windowShouldClose(window.window) else { finish(false) }
        await waitUntil { closed == 1 }
        guard closed == 1, prepares == 4,
              commits == [false, true, true, true], window.newTab() == nil else { finish(false) }
        results.append("window_preflight_failure_commit_failure_reentry_and_retry=true")
        finish(true)
    }

    private func checkHistoryRetry(_ window: WorkspaceWindow, _ original: TerminalView, id: UUID) async {
        let store = WorkspaceStore(url: root.appendingPathComponent("retry.json"))
        let persistence = WorkspacePersistence(store: store)
        guard (try? persistence.open()) != nil, let sibling = window.newTab(),
              let other = window.activeTerminal else { finish(false) }
        let checkpoints = WorkspaceCheckpoints(persistence: persistence, windows: { [window] in [window] },
                                                report: { _, _ in self.finish(false) })
        await waitUntil {
            [original, other].allSatisfy {
                $0.snapshot()?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            }
        }
        let blocked = store.historyFile(id)
        do {
            try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
            let workspaceID = window.state.selectedWorkspace
            guard let background = window.newWorkspace(directory: root, background: true),
                  let unrelated = background.desks.first?.layout.contents.first?.id else { finish(false) }
            var archiveFailed = false
            window.checkpointArchive = { [weak window] workspace, done in
                guard let window else { self.finish(false) }
                checkpoints.checkpointArchive(workspace, in: window, completion: done)
            }
            window.archiveWorkspace(workspaceID) { result in
                guard case .failure = result, !window.shutdownPending else { self.finish(false) }
                archiveFailed = true
            }
            guard window.blocksTerminalAccess(id), !window.blocksTerminalAccess(unrelated),
                  window.newTab() == nil, !archiveFailed else { finish(false) }
            await waitUntil { archiveFailed }
            window.checkpointArchive = nil
            guard !window.blocksTerminalAccess(id), window.state.selectedWorkspace == workspaceID,
                  original.surface != nil, store.history(sibling) != nil else { finish(false) }
            window.closePane(unrelated, confirm: false)
            await waitUntil { !window.shutdownPending }
            guard window.state.workspaces.count == 1 else { finish(false) }
            results.append("archive_allows_unrelated_terminal_and_blocks_layout_changes=true")
            results.append("archive_failure_keeps_live_session_and_saves_sibling=true")
            var failed: Set<UUID>?
            checkpoints.saveQuitOutput([window]) { result, ids in
                guard case .failure = result else { self.finish(false) }
                failed = ids
            }
            await waitUntil { failed != nil }
            guard failed == [id], store.history(sibling) != nil else { finish(false) }
            try FileManager.default.removeItem(at: blocked)
            try store.saveHistory("untouched", id: sibling)
            var done = false
            checkpoints.saveQuitOutput([window], retrying: failed) { result, ids in
                guard case .success = result, ids.isEmpty else { self.finish(false) }
                done = true
            }
            await waitUntil { done }
            guard store.history(id) != nil, store.history(sibling) == "untouched" else { finish(false) }
        } catch { results.append("retry_error=\(error)"); finish(false) }
        window.closePane(sibling, confirm: false)
        await waitUntil { !window.shutdownPending }
        guard window.activeTerminal === original else { finish(false) }
        results.append("history_retry_skips_successful_siblings=true")
    }

    // Start a slow foreground task alongside an idle shell and a real Monaco editor.
    // Edits received after the delete confirmation must invalidate the close.
    private func checkEditsDuringClose(_ window: WorkspaceWindow, _ original: TerminalView) {
        guard window.newDesk(directory: root, background: true) != nil,
              window.newTab() != nil, let idle = window.activeTerminal else { finish(false) }
        let script = """
        import signal, sys, time
        def stop(*args):
            time.sleep(0.9)
            sys.exit(0)
        signal.signal(signal.SIGINT, stop)
        print("SLOW_JOB_READY", flush=True)
        time.sleep(20)
        """
        let file = root.appendingPathComponent("example.swift")
        do {
            try script.write(to: root.appendingPathComponent("slow.py"), atomically: true, encoding: .utf8)
            try "let before = 1\n".write(to: file, atomically: true, encoding: .utf8)
        } catch { finish(false) }
        wait(for: { original.foregroundPID != nil && idle.foregroundPID != nil }) {
            original.send("/usr/bin/python3 -I -S slow.py")
            original.submit()
            self.wait(for: { original.snapshot()?.contains("SLOW_JOB_READY") == true }) {
                guard let fileID = window.newTab(file: file) else { self.finish(false) }
                window.window.layoutIfNeeded()
                Task { @MainActor in
                    await self.code(window, "e.getValue().includes('before') && !e.getRawOptions().readOnly")
                    guard let pane = window.focusedDocument, pane.editing, !pane.dirty else { self.finish(false) }
                    await self.requireKeyWindow(window)
                    self.respondToConfirmation("default")
                    guard window.performCommand("deleteDesk"), window.shutdownPending else { self.finish(false) }
                    await self.waitUntil { idle.isClosing }
                    guard window.newTab() == nil, window.newDesk() == nil,
                          !window.windowShouldClose(window.window) else { self.finish(false) }
                    await self.code(window, "e.trigger('keyboard','type',{text:'// new unsaved change'});return true", statement: true)
                    self.wait(for: { pane.dirty && pane.draft.contains("unsaved") && window.shutdownPending }) {
                        self.wait(for: { !window.shutdownPending }) {
                            guard !idle.isClosing, !original.isClosing, window.containsPane(fileID),
                                  window.focusedDocument === pane, pane.dirty, window.state.workspaces[0].desks.count == 2,
                                  (try? String(contentsOf: file, encoding: .utf8)) == "let before = 1\n",
                                  let sheet = window.window.attachedSheet else { self.finish(false) }
                            window.window.endSheet(sheet)
                            self.results.append("late_edits_preserved_and_siblings_unlocked=true")
                            self.finish(true)
                        }
                    }
                }
            }
        }
    }

    private func waitUntil(line: Int = #line, _ condition: () -> Bool) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        finish(false, line: line)
    }

    private func checkTerminalSearch(_ owner: WorkspaceWindow, _ terminal: TerminalView) async {
        let window = owner.window
        await requireKeyWindow(owner)
        await waitUntil { terminal.foregroundPID != nil && window.firstResponder === terminal }
        let session = terminal.sessionID
        func key(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            else { finish(false) }
            if !flags.contains(.command) || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
        // The complete needle is absent from shell input. The two results
        // are separated by more than one viewport, both in scrollback.
        terminal.send("for n in 1 2; do printf 'NOMOO_%s_%d\\n' FIND $n; repeat 100 echo line; done; printf '就绪%s\\n' READY")
        terminal.submit()
        await waitUntil { terminal.viewportText().contains("就绪READY") }
        guard !terminal.viewportText().contains("NOMOO_FIND"),
              let value = terminal.accessibilityValue() as? String,
              terminal.accessibilityRole() == .textArea,
              terminal.accessibilityNumberOfCharacters() == value.utf16.count,
              terminal.accessibilityString(for: (value as NSString).range(of: "就绪READY")) == "就绪READY"
        else { finish(false) }
        key("f", 3, .command)
        await waitUntil { terminal.searchBar?.hasInput == true }
        guard let bar = terminal.searchBar, let editor = bar.field.currentEditor() as? NSTextView else { finish(false) }
        editor.insertText("NOMOO_FIND", replacementRange: editor.selectedRange())
        await waitUntil { bar.total == 2 && bar.selected == 0 && terminal.viewportText().contains("NOMOO_FIND_2") }
        results.append("terminal_search_history_count_and_visible_text=true")
        key("g", 5, .command)
        await waitUntil { bar.selected == 1 && terminal.viewportText().contains("NOMOO_FIND_1") }
        key("G", 5, [.command, .shift])
        await waitUntil { bar.selected == 0 && terminal.viewportText().contains("NOMOO_FIND_2") }
        key("\r", 36)
        await waitUntil { bar.selected == 1 }
        results.append("terminal_search_next_previous_return=true")
        editor.selectAll(nil)
        editor.insertText("NO_SUCH_RESULT_481", replacementRange: editor.selectedRange())
        await waitUntil { bar.total == 0 && bar.selected == nil }
        guard bar.hasInput else { finish(false) }
        key("\u{1b}", 53)
        guard terminal.searchBar == nil, bar.superview == nil, window.firstResponder === terminal,
              terminal.sessionID == session, terminal.snapshot()?.contains("NO_SUCH_RESULT_481") == false
        else { finish(false) }
        terminal.send("printf 'AFTER_%s\\n' FIND")
        terminal.submit()
        await waitUntil { terminal.snapshot()?.contains("AFTER_FIND") == true }
        terminal.action("start_search")
        await waitUntil { terminal.searchBar?.hasInput == true }
        guard owner.newTab() != nil, terminal.searchBar == nil, owner.activeTerminal !== terminal else { finish(false) }
        results.append("terminal_search_escape_input_session_and_tab_release=true")
        finish(true)
    }

    private func checkEditorClose(_ window: WorkspaceWindow, _ original: TerminalView) async {
        // Opening the split before AppKit activates the first terminal can
        // redirect focus while the deferred file reader is still loading.
        await requireKeyWindow(window)
        // Queue input and request removal in the same main-actor turn. WebKit must
        // process the edit before the close review can trust the native draft.
        func queueInput(_ web: WKWebView, _ script: String) {
            web.evaluateJavaScript("""
                (() => {
                    const until = performance.now() + 100
                    while (performance.now() < until) {}
                    \(script)
                })()
                """) { _, error in
                    if let error { self.results.append(error.localizedDescription); self.finish(false) }
                }
        }

        // Exercise the real alert even in a background test window. The
        // keyboard equivalents are checked separately by the sidebar suite.
        func answerSavePrompt(_ title: String, sheetOwner: NSWindow? = nil) -> Timer {
            let deadline = Date().addingTimeInterval(5)
            let timer = Timer(timeInterval: 0.03, repeats: true) { timer in
                MainActor.assumeIsolated {
                    @MainActor func button(_ name: String, in view: NSView) -> NSButton? {
                        if let b = view as? NSButton, b.title == localized(name) { return b }
                        for child in view.subviews {
                            if let found = button(name, in: child) { return found }
                        }
                        return nil
                    }
                    if Date() > deadline { self.finish(false) }
                    guard let modal = sheetOwner?.attachedSheet ?? NSApp.modalWindow,
                          modal.isVisible, let view = modal.contentView,
                          button(sheetOwner == nil ? "Don’t Save" : "Discard", in: view) != nil,
                          let action = button(title, in: view) else { return }
                    timer.invalidate()
                    action.performClick(nil)
                }
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            return timer
        }
        let file = root.appendingPathComponent("pending.swift")
        let initial = "let n = 1"
        guard (try? initial.write(to: file, atomically: true, encoding: .utf8)) != nil,
              let id = window.newTab(file: file) else { finish(false) }
        await code(window, "!e.getRawOptions().readOnly && e.getValue()==='\(initial)'")
        guard let pane = window.focusedDocument, let source = pane.codeView else { finish(false) }
        let editor = "nomoo.editor('\(pane.codeID)')"
        guard !pane.dirty else { finish(false) }
        var fileOnlyReview: Bool?
        window.stopForRemoval([id], interactive: false, beforeStop: {
            // Simulate input that reached another WebKit channel after the
            // initial review. There is no terminal to delay this removal.
            queueInput(source, "\(editor).trigger('keyboard','type',{text:'// '})")
            return true
        }) { fileOnlyReview = $0 }
        await waitUntil { fileOnlyReview != nil }
        guard fileOnlyReview == false, pane.dirty, window.containsPane(id) else { finish(false) }
        results.append("file_only_removal_checks_input_after_review=true")
        let cancel = answerSavePrompt("Cancel")
        queueInput(source, "\(editor).trigger('keyboard','type',{text:'first '})")
        window.closePane()
        await waitUntil { !window.shutdownPending }
        guard !cancel.isValid, window.containsPane(id), window.focusedDocument === pane,
              pane.dirty, pane.draft == "// first " + initial,
              (try? String(contentsOf: file, encoding: .utf8)) == initial else { finish(false) }
        results.append("monaco_pending_edit_cancel_preserves_draft=true")

        let save = answerSavePrompt("Save")
        queueInput(source, "\(editor).trigger('keyboard','type',{text:'last '})")
        window.closePane()
        await waitUntil { !window.shutdownPending }
        guard !save.isValid, !window.containsPane(id), window.activeTerminal === original,
              (try? String(contentsOf: file, encoding: .utf8)) == "// first last " + initial else { finish(false) }
        results.append("monaco_save_includes_last_pending_input=true")

        let markdown = root.appendingPathComponent("pending.md")
        let heading = "# Heading\n"
        guard (try? heading.write(to: markdown, atomically: true, encoding: .utf8)) != nil,
              let target = window.newTab(file: markdown) else { finish(false) }
        let reader = await loadedDocument(window)
        await waitUntil { reader.ready }
        reader.editButton.performClick(nil)
        guard let rich = reader.web,
              (try? await rich.evaluateJavaScript("document.querySelector('.ProseMirror').isContentEditable")) as? Bool == true,
              let scope = try? RemovalScope(action: "tab.close", id: target, item: window.state.workspaces[0], window: window),
              scope.dirty.isEmpty else { finish(false) }
        let unexpectedDialog = answerSavePrompt("Cancel")
        var approvals = [Bool]()
        queueInput(rich, "jump(0); document.execCommand('insertText', false, '最后输入 ')")
        guard !reader.dirty else { finish(false) }
        window.stopForRemoval(scope.tabs, interactive: false) { approvals.append($0) }
        await waitUntil { !approvals.isEmpty }
        guard approvals == [false], !window.shutdownPending, unexpectedDialog.isValid,
              window.containsPane(target), window.focusedDocument === reader, reader.dirty,
              reader.draft.trimmingCharacters(in: .newlines) == "# 最后输入 Heading",
              (try? String(contentsOf: markdown, encoding: .utf8)) == heading else { finish(false) }
        unexpectedDialog.invalidate()
        results.append("milkdown_pending_edit_blocks_noninteractive_removal=true")

        let expected = reader.draft
        let saveMarkdown = answerSavePrompt("Save")
        window.closePane()
        await waitUntil { !window.shutdownPending }
        guard !saveMarkdown.isValid, !window.containsPane(target), window.activeTerminal === original,
              (try? String(contentsOf: markdown, encoding: .utf8)) == expected else { finish(false) }
        results.append("milkdown_save_after_blocked_removal=true")

        // Exercise NSApplication's nested termination run loop. Simulate a busy
        // editor, cancel at the save prompt and check both input and focus.
        let originalID = window.focusedPaneID
        guard let retryID = window.newTab(file: file) else { finish(false) }
        await code(window, "!e.getRawOptions().readOnly")
        guard let next = window.focusedDocument, let web = next.codeView else { finish(false) }
        let store = WorkspacePersistence(store: WorkspaceStore(url: root.appendingPathComponent("state.json")))
        guard (try? store.open()) != nil else { finish(false) }
        let checkpoints = WorkspaceCheckpoints(persistence: store, windows: { [window] in [window] },
                                                report: { _, _ in self.finish(false) })
        let termination = ApplicationTermination()
        quitRequest = { [filesPanel] app in
            termination.request(app, windows: [window], panels: [filesPanel], checkpoints: checkpoints,
                                general: window.general, canSave: true, testMode: true, stillCurrent: { true })
        }
        let cancelQuit = answerSavePrompt("Cancel")
        let edit = "nomoo.editor('\(next.codeID)').trigger('keyboard','type',{text:'quit '})"
        queueInput(web, edit)
        NSApp.terminate(nil)
        await waitUntil { !termination.inProgress }
        guard !cancelQuit.isValid, !window.shutdownPending, next.dirty, next.draft.contains("quit "),
              !window.window.ignoresMouseEvents, window.window.firstResponder === web,
              (try? String(contentsOf: file, encoding: .utf8)) == "// first last " + initial else { finish(false) }
        results.append("quit_cancel_preserves_latest_edit_and_focus=true")

        // Leave only this document. Window close must review the newer edit
        // even though the previous quit attempt was canceled.
        window.closePane(originalID, confirm: false)
        let commit = answerSavePrompt("Save")
        let latest = next.draft
        var saved = false
        window.commitWindowClose = { _, _, done in
            saved = (try? String(contentsOf: file, encoding: .utf8)) == next.draft && next.draft != latest
            done(false)
        }
        queueInput(web, edit)
        window.window.performClose(nil)
        await waitUntil { !window.shutdownPending }
        guard saved, !commit.isValid, window.containsPane(retryID), !next.dirty else { finish(false) }
        results.append("window_close_saves_pending_input_before_commit=true")

        // Queue a real Monaco change after staging the last window removal.
        // The final bridge barrier must reject the commit and keep the Tab alive.
        let beforeLateEdit = next.draft
        var rejected = false
        window.commitWindowClose = { _, review, done in
            checkpoints.closeWindow(window, review: { approve in
                queueInput(web, "nomoo.editor('\(next.codeID)').pushUndoStop(); " + edit)
                review(approve)
            }) { result in
                if case .failure(let error) = result { rejected = (error as? CocoaError)?.code == .userCancelled }
                done(false)
            }
        }
        window.setClosingWindow(true)
        window.commitClose(interactive: false, review: WorkspaceWindow.CloseReview()) { _ in
            window.setClosingWindow(false)
        }
        await waitUntil { !window.shutdownPending }
        guard rejected, next.dirty, next.draft != beforeLateEdit, window.containsPane(retryID),
              (try? String(contentsOf: file, encoding: .utf8)) == beforeLateEdit else { finish(false) }
        results.append("late_monaco_input_aborts_staged_window_close=true")
        let preserved = next.draft
        let written = await withCheckedContinuation { continuation in
            next.save { continuation.resume(returning: $0) }
        }
        guard written, !next.dirty, (try? String(contentsOf: file, encoding: .utf8)) == preserved else { finish(false) }
        results.append("late_monaco_draft_can_be_saved_after_cancellation=true")
        window.commitWindowClose = nil

        // A minimized window hides Files but still owns its unsaved document.
        let hidden = root.appendingPathComponent("minimized.txt")
        guard (try? initial.write(to: hidden, atomically: true, encoding: .utf8)) != nil,
              filesPanel.showFile(hidden, in: window.window),
              let panel = window.window.childWindows?.first(where: { $0 is AuxiliaryPanel }),
              let content = panel.contentView else { finish(false) }
        await waitUntil { self.descendant(DocumentPane.self, content)?.codeView != nil }
        guard let document = descendant(DocumentPane.self, content) else { finish(false) }
        await code(window, "e.setValue('keep draft'); return true", statement: true, in: document)
        await waitUntil { document.dirty }
        window.window.miniaturize(nil)
        await waitUntil { window.window.isMiniaturized && !panel.isVisible }
        let keepDraft = answerSavePrompt("Cancel", sheetOwner: panel)
        NSApp.terminate(nil)
        await waitUntil { !termination.inProgress }
        quitRequest = nil
        guard !keepDraft.isValid, !window.shutdownPending, !window.window.isMiniaturized,
              panel.isVisible, document.dirty, document.draft == "keep draft",
              (try? String(contentsOf: hidden, encoding: .utf8)) == initial else { finish(false) }
        results.append("quit_reviews_minimized_files_and_preserves_draft=true")
        finish(true)
    }

    private func loadedDocument(_ window: WorkspaceWindow, line: Int = #line) async -> DocumentPane {
        let id = window.focusedPaneID
        for _ in 0..<300 {
            guard window.focusedPaneID == id else { finish(false, line: line) }
            if let pane = window.focusedDocument { return pane }
            try? await Task.sleep(for: .milliseconds(20))
        }
        finish(false, line: line)
    }

    private func code(_ window: WorkspaceWindow, _ test: String, statement: Bool = false,
                      in document: DocumentPane? = nil) async {
        let pane: DocumentPane
        if let document { pane = document } else { pane = await loadedDocument(window) }
        guard let web = pane.codeView else { finish(false) }
        let mixed = CommandLine.arguments.last == "--monaco"
        let needsFocus = mixed && statement && test.contains("e.trigger(")
        if needsFocus { await requireKeyWindow(window) }
        let js = """
        (()=>{const e=globalThis.nomoo?.editor('\(pane.codeID)')
        if(!e || !e.getModel())return false
        \(needsFocus ? "if(!e.hasTextFocus() || !document.hasFocus())return false" : "")
        \(statement ? test : "return "+test)
        })()
        """
        for attempt in 0..<120 {
            if attempt == 10, mixed, !window.window.isKeyWindow {
                await requireKeyWindow(window)
            } else if attempt == 10, test.contains("e.hasTextFocus()"), !window.window.isKeyWindow {
                NSApp.activate(ignoringOtherApps:true)
                window.window.makeKeyAndOrderFront(nil)
            }
            if let valid = try? await web.evaluateJavaScript(js) as? Bool, valid { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let state = try? await web.evaluateJavaScript("String(typeof nomoo)+' '+document.body.innerText.slice(0,90)")
        results.append("key=\(window.window.isKeyWindow) responder=\(String(describing: window.window.firstResponder)) focused=\(window.focusedDocument === pane)")
        results.append("Monaco failed: \(test) \(String(describing: state))")
        finish(false)
    }

    private func checkCodeStyle(_ window: WorkspaceWindow, size: Int) async {
        await code(window, """
          e.getRawOptions().fontSize===\(size) && e.getRawOptions().fontFamily.includes('Menlo') &&
          getComputedStyle(e.getDomNode().querySelector('.monaco-editor-background')).backgroundColor==='rgba(0, 0, 0, 0)'
          """)
    }

    private func descendant<T:NSView>(_ type:T.Type, _ view:NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = descendant(type,child) { return match }
        }
        return nil
    }

    private func checkDirectoryReference(_ window: WorkspaceWindow) async {
        let child = root.appendingPathComponent("child", isDirectory: true)
        let folder = child.appendingPathComponent("nested", isDirectory: true)
        // The clicked folder, its enclosing project and the Workspace are distinct.
        guard (try? "".write(to: child.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)) != nil,
              window.updateItem(window.state.selectedWorkspace, title: nil, status: nil, root: root) else { finish(false) }
        defer { _ = window.updateItem(window.state.selectedWorkspace, title: nil, status: nil, clearRoot: true) }
        await requireKeyWindow(window)
        window.openLocalReference(folder, line: nil)
        guard let panel = window.window.childWindows?.first(where: { $0.isVisible && $0 is AuxiliaryPanel }),
              let content = panel.contentView, let field = descendant(NSSearchField.self, content),
              let scope = descendant(NSPopUpButton.self, content),
              let outline = descendant(FileOutline.self, content) else { finish(false) }
        await waitUntil { !outline.showingResults && outline.hasItems }
        guard outline.root.path == folder.path, scope.itemArray.contains(where: { $0.toolTip == root.path }) else { finish(false) }
        var opened: FileReference?
        window.openReference = { url, line, _, external in
            if !external { opened = FileReference(url: url, line: line) }
        }
        field.stringValue = "missing.txt:2"
        field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
        await waitUntil { outline.showingResults && outline.selectedFile?.lastPathComponent == "missing.txt" }
        outline.openSelected()
        guard !panel.isVisible, opened?.url.path == folder.appendingPathComponent("missing.txt").path,
              opened?.line == 2 else { finish(false) }
        results.append("directory_reference_workspace_scope_and_line=true")
    }

    private func checkCodeLinks(_ window: WorkspaceWindow) {
        let sourceID = window.focusedPaneID
        Task { @MainActor in
            await checkDirectoryReference(window)
            var opened: [FileReference] = []
            var external = false
            window.openReference = { url, line, _, outside in
                opened.append(FileReference(url: url, line: line))
                external = outside
            }
            for (ext, content) in [("md", "child/nomoo-tui.txt"), ("swift", "child/nomoo-tui.txt:1\r\nlet name = \"你好\""), ("txt", "child/nomoo-tui.txt")] {
                if ext == "txt", !window.focusPane(sourceID) { finish(false) }
                let file = root.appendingPathComponent("reader." + ext)
                guard (try? content.write(to: file, atomically: true, encoding: .utf8)) != nil,
                      let openedID = window.newTab(file: file, line: ext == "md" ? 1 : nil) else { finish(false) }
                window.window.layoutIfNeeded()
                let panes = window.state.workspaces[0].desks[0].layout.panes
                guard panes.count == 2, panes[0].selected == sourceID, panes[1].selected == openedID,
                      panes[1].tabs.count == (ext == "md" ? 1 : ext == "swift" ? 2 : 3) else { finish(false) }
                await code(window, "e.hasTextFocus() && !!e.getDomNode().querySelector('.view-line span span')")
                guard let pane = window.focusedDocument, let web = pane.codeView, let parent = web.superview else { finish(false) }
                let point = web.convert(NSPoint(x: 100, y: 60), from: pane)
                guard web.hitTest(parent.convert(point, from: web)) != nil,
                      web.hitTest(NSPoint(x: 20, y: 60)) == nil else { finish(false) }
                opened.removeAll()
                await requireKeyWindow(window)
                await code(window, """
                    const span=e.getDomNode().querySelector('.view-line span span')
                    const b=span.getBoundingClientRect()
                    const args={metaKey:true,shiftKey:\(ext == "swift"),bubbles:true,clientX:b.x+3,clientY:b.y+4,view:window}
                    span.dispatchEvent(new MouseEvent('mousemove',args))
                    return true
                    """, statement: true)
                await code(window,"!!e.getDomNode().querySelector('.nomoo-link')")
                await code(window, """
                    const link=e.getDomNode().querySelector('.nomoo-link')
                    const b=link.getBoundingClientRect()
                    link.dispatchEvent(new MouseEvent('mousedown',{metaKey:true,shiftKey:\(ext == "swift"),bubbles:true,clientX:b.x+3,clientY:b.y+4,view:window}))
                    window.dispatchEvent(new KeyboardEvent('keyup',{key:'Meta'}))
                    return true
                    """, statement: true)
                await code(window,"!e.getDomNode().querySelector('.nomoo-link')")
                guard external == (ext == "swift"), opened.count == 1, opened.first?.url.path == root.appendingPathComponent("child/nomoo-tui.txt").path,
                      opened.first?.line == (ext == "swift" ? 1 : nil) else { finish(false) }
                results.append("reader_\(ext)=true")
            }
            let swift = root.appendingPathComponent("reader.swift")
            let tabs = window.state.workspaces[0].desks[0].layout.contents
            guard let id = tabs.first(where: { $0.file == swift })?.id,
                  window.focusPane(sourceID), window.newTab(file: swift, line: 2) == id else { finish(false) }
            await code(window, "e.getModel().getValueInRange(e.getSelection())==='let name = \"你好\"'")
            guard window.newTab(file: swift) == id, window.newTab(file: swift,line: 1) == id,
                  window.state.workspaces[0].desks[0].layout.contents.count == tabs.count else { finish(false) }
            await code(window,"e.getPosition().lineNumber===1")
            let markdown = root.appendingPathComponent("reader.md")
            guard let markdownID = tabs.first(where: { $0.file == markdown })?.id,
                  window.newTab(file: markdown,line: 1) == markdownID else { finish(false) }
            await code(window,"e.getModel().getValueInRange(e.getSelection())==='child/nomoo-tui.txt'")
            guard window.newDesk() != nil, let other = window.newTab(file: swift), other != id,
                  window.newTab(file: swift) == other else { finish(false) }
            results.append("reuse_file_and_jump=true")
            await checkDocumentEditing(window)
            checkHTML(window)
        }
    }

    private func checkDocumentEditing(_ window: WorkspaceWindow) async {
        for ext in ["txt", "swift", "html", "md"] {
            let file = root.appendingPathComponent("edit." + ext)
            let original = ext == "html" ? "<p>Test</p>" : "let value = 1"
            guard (try? original.write(to: file, atomically: true, encoding: .utf8)) != nil,
                  window.newTab(file: file, line: 1) != nil else { finish(false) }
            let pane = await loadedDocument(window)
            guard pane.web == nil, pane.editing == (ext == "txt" || ext == "swift") else { finish(false) }
            await code(window, "e.getRawOptions().readOnly===\(!pane.editing)")
            if !pane.editing { pane.editButton.performClick(nil) }
            await code(window, "!e.getRawOptions().readOnly")
            for text in ["中文","!"] {
                await code(window,"e.executeEdits('test',[{range:{startLineNumber:1,endLineNumber:1,startColumn:1,endColumn:1},text:'\(text)'}])")
                for _ in 0..<100 where !pane.dirty { try? await Task.sleep(nanoseconds: 10_000_000) }
                guard pane.dirty else { finish(false) }
                if text == "中文" { pane.saveAction() } else { pane.editButton.performClick(nil) }
                for _ in 0..<100 where pane.dirty || pane.isSaving { try? await Task.sleep(nanoseconds: 10_000_000) }
                guard !pane.dirty, pane.editing == (text == "中文"),
                      (try? String(contentsOf: file, encoding: .utf8)) == (pane.editing ? "中文" : "!中文") + original else { finish(false) }
            }
            guard (pane.web != nil) == (ext == "html") else { finish(false) }
            results.append("edit_\(ext)=true")
            let id = window.focusedPaneID
            let unexpectedDialog = respondToConfirmation("cancel")
            window.closePane()
            await waitUntil { !window.shutdownPending }
            guard unexpectedDialog.isValid, !window.containsPane(id) else { finish(false) }
            unexpectedDialog.invalidate()
        }
        guard let terminal = window.newTab() else { finish(false) }
        respondToConfirmation("cancel")
        window.closePane()
        guard window.containsPane(terminal) else { finish(false) }
        respondToConfirmation("command-w")
        window.closePane()
        guard !window.containsPane(terminal) else { finish(false) }
        results.append("file_close_direct_terminal_command_w=true")
    }

    private func presentActivity(_ panel: ActivityPanel, from owner: WorkspaceWindow,
                                 then check: @escaping () -> Void) {
        Task { @MainActor in
            await requireKeyWindow(owner)
            panel.present()
            wait(for: { panel.isKeyWindow }, then: check)
        }
    }

    private func checkSettings(_ engine: TerminalEngine, _ notification: Notification) throws {
        // The Darwin socket path limit includes the temporary directory.
        let folder = URL(fileURLWithPath: "/tmp").appendingPathComponent("nomoo-keys-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let defaults = GeneralPreferences()
        let terminal = try TerminalConfig(directory: folder, migrating: defaults)
        let file = try SettingsFile(directory: folder, legacy: folder, preferences: defaults, isolated: true)
        // A valid ghostty.conf remains editable when the application settings
        // cannot be loaded. It must not grant access to editing or reading PTYs.
        let healthy = try Data(contentsOf: file.url)
        try Data("{".utf8).write(to: file.url)
        let unreadable = try? SettingsFile(directory: folder)
        guard unreadable == nil else { finish(false) }
        let fallback = ApplicationConfiguration(directory: folder, engine: engine, settings: unreadable,
                                                terminal: terminal, startupFailure: "settings.jsonc")
        let restricted = TerminalPrivacy(allowTerminalCLI: false, saveTerminalOutput: false)
        guard fallback.general.privacy == restricted else { finish(false) }
        var adjusted = fallback.general
        adjusted.terminalOptions = ["macos-option-as-alt": "false"]
        try fallback.savePreferences(adjusted)
        guard fallback.general.terminalOptions?["macos-option-as-alt"] == "false",
              fallback.general.privacy == restricted, fallback.value.privacy == restricted else { finish(false) }
        try fallback.changeTheme(nil)
        guard fallback.general.privacy == restricted, try Data(contentsOf: file.url) == Data("{".utf8) else { finish(false) }
        try healthy.write(to: file.url)
        try Data(terminal.text.utf8).write(to: terminal.file)
        try fallback.reload()
        guard fallback.general.privacy == file.value.privacy, fallback.startupIssue == nil else { finish(false) }
        results.append("terminal_edits_respect_failed_settings_until_reload=true")
        let notice = Notice(id: "pending", tabId: "tab", workspaceId: "workspace", deskId: "desk",
                            source: "terminal", kind: "waiting", title: "private task", body: "details",
                            createdAt: Date(), updatedAt: Date())
        let requested = NoticePreferences(sound: true)
        let privateNow = NoticePreferences(privateTitles: true)
        let hidden = ActivityCenter.bannerContent(for: notice, requested: requested, current: privateNow, focused: false)
        guard let hidden, hidden.title == localized("New activity in Nomoo"), hidden.subtitle.isEmpty,
              hidden.body.isEmpty, hidden.sound == nil,
              ActivityCenter.bannerContent(for: notice, requested: privateNow, current: requested, focused: false)?.title == hidden.title,
              ActivityCenter.bannerContent(for: notice, requested: requested, current: .init(banners: false), focused: false) == nil,
              ActivityCenter.bannerContent(for: notice, requested: requested, current: requested, focused: true) == nil,
              ActivityCenter.bannerContent(for: notice, requested: requested, current: requested, focused: false)?.title == notice.title
        else { finish(false) }
        results.append("pending_banner_checks_current_and_original_privacy=true")
        let config = ApplicationConfiguration(directory: folder, engine: engine, settings: file,
                                              terminal: terminal, startupFailure: nil)
        let original = try Data(contentsOf: config.bindingsURL)
        let modified = original + Data("\n".utf8)
        try modified.write(to: config.bindingsURL)
        func rejects(_ block: () throws -> Void, line: Int = #line) {
            do { try block(); finish(false, line: line) } catch {}
        }
        rejects { try config.saveEditor(EditorPreferences(["editor.tabSize": 2])) }
        rejects { try config.saveKeys(NomooShortcuts.defaults) }
        guard try Data(contentsOf: config.bindingsURL) == modified else { finish(false) }
        try config.reload()
        try config.saveEditor(EditorPreferences(["editor.tabSize": 2]))
        try Data(#"{"terminal":{"shutdownSeconds":7}}"#.utf8).write(to: file.url)
        try Data("{".utf8).write(to: config.bindingsURL)
        rejects { try config.reload() }
        guard config.general.shutdownSeconds == 5, config.editor.settings["editor.tabSize"] as? Int == 2,
              config.value.shortcuts["splitRight"] == "cmd+d" else { finish(false) }
        try Data(#"{"editor":{"rules":[{"command":"editor.action.deleteLines","key":"cmd+k"},{"command":"editor.action.commentLine","key":"cmd+k cmd+c"}]}}"#.utf8).write(to: config.bindingsURL)
        rejects { try config.reload() }
        guard config.general.shutdownSeconds == 5 else { finish(false) }
        try Data(#"{"desk":{"splitRight":"alt+cmd+r"}}"#.utf8).write(to: config.bindingsURL)
        try Data("not-a-nomoo-setting = invalid\n".utf8).write(to: terminal.file)
        rejects { try config.reload() }
        guard config.general.shutdownSeconds == 5 else { finish(false) }
        try Data(terminal.text.utf8).write(to: terminal.file)
        try config.reload()
        guard config.general.shutdownSeconds == 7, config.value.shortcuts["splitRight"] == "alt+cmd+r",
              config.editor.settings["editor.tabSize"] as? Int == 4 else { finish(false) }
        results.append("stale_editor_rejected_and_reload_atomic=true")

        let saved = try SettingsFile(directory: folder)
        let app = NomooApplication(engine: engine, stateFile: folder.appendingPathComponent("state.json"),
            socketOverride: folder.appendingPathComponent("test.sock").path, testMode: true,
            terminalFile: terminal, settingsFile: saved)
        app.applicationDidFinishLaunching(notification)
        func item(_ id: String) -> NSMenuItem {
            guard let found = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
                .first(where: { $0.identifier?.rawValue == id }) else { finish(false) }
            return found
        }
        func run(_ id: String) {
            let entry = item(id)
            guard app.validateMenuItem(entry), let action = entry.action,
                  NSApp.sendAction(action, to: entry.target, from: entry) else { finish(false) }
        }
        guard let controller = NSApp.windows.compactMap({ $0.delegate as? WorkspaceWindow }).first,
              controller.window.attachedSheet == nil, item("splitRight").keyEquivalent == "r",
              !app.validateMenuItem(item("closeTools")) else { finish(false) }
        func complete() -> Never {
            app.applicationWillTerminate(notification)
            try? FileManager.default.removeItem(at: folder)
            finish(true)
        }
        let next: AppLanguage = AppLanguage.current == .chinese ? .english : .chinese
        try saved.update { $0.language = next.rawValue; $0.shortcuts["splitRight"] = "cmd+d" }
        run("reloadSettings")
        guard AppLanguage.current == next,
              !NSApp.windows.contains(where: { $0 is AuxiliaryWindow && $0.isVisible }),
              item("splitRight").keyEquivalent == "d",
              item("splitRight").keyEquivalentModifierMask == .command else { finish(false) }
        results.append("menu_reload_language_shortcuts=true")
        if CommandLine.arguments.last == "--config-reload" { complete() }

        Task { @MainActor in
            await requireKeyWindow(controller)
            run("shortcutSettings")
            self.wait(for: { NSApp.keyWindow is AuxiliaryWindow }) {
                guard !app.validateMenuItem(item("splitRight")), !app.validateMenuItem(item("closeTools"))
                else { self.finish(false) }
                run("closeFocusedItem")
                self.wait(for: { NSApp.keyWindow === controller.window }) {
                    self.results.append("settings_close_restores_focus=true")
                    complete()
                }
            }
        }
    }

    private func checkNavigation(_ window: WorkspaceWindow) {
        Task { @MainActor in
            results.append("navigation_started=true")
            await requireKeyWindow(window)
            let host = window.window
            let first = window.focusedPaneID
            @MainActor func key(_ text:String, _ code:UInt16, _ flags:NSEvent.ModifierFlags, type:NSEvent.EventType = .keyDown) {
                let event = NSEvent.keyEvent(with:type, location:.zero, modifierFlags:flags,
                    timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:host.windowNumber,
                    context:nil, characters:text, charactersIgnoringModifiers:text, isARepeat:false, keyCode:code)!
                if type == .flagsChanged { host.sendEvent(event) } else { NSApp.sendEvent(event) }
            }
            @MainActor func shift() {
                key("",56,.shift,type:.flagsChanged)
                key("",56,[],type:.flagsChanged)
            }
            guard let terminal = window.activeTerminal else { finish(false) }
            for (action, code) in [("commands",35), ("reloadSettings",43), ("revealFile",38), ("paneLeft",123)] {
                let (keyName, flags) = NomooShortcuts.equivalent(action)
                let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:host.windowNumber,context:nil,
                    characters:keyName,charactersIgnoringModifiers:keyName,isARepeat:false,keyCode:UInt16(code))!
                guard NomooShortcuts.action(event) == action, !terminal.hasBinding(event) else { finish(false) }
            }
            var commandsOpened = false
            window.showCommands = { commandsOpened = true }
            key("P",35,[.shift,.command])
            guard commandsOpened else { finish(false) }
            window.showCommands = nil
            results.append("terminal_commands=true")
            let file = root.appendingPathComponent("quick-nav.txt")
            let sub = root.appendingPathComponent("sample-nav")
            let other = sub.appendingPathComponent("nested-nav.txt")
            do {
                try FileManager.default.createDirectory(at:sub,withIntermediateDirectories:true)
                try "alpha alpha\n".write(to:file,atomically:true,encoding:.utf8)
                try "nested\n".write(to:other,atomically:true,encoding:.utf8)
                // Keep the fixture independent of the report location, including the hidden .build directory.
                try FileManager.default.createDirectory(at:root.appendingPathComponent(".git"),withIntermediateDirectories:true)
            } catch { finish(false) }
            guard let id = window.newTab(file:file) else { finish(false) }
            await code(window,"e.hasTextFocus()")
            key("\u{f701}",125,[.control,.option,.function])
            await code(window,"e.getSelection().startColumn===7 && e.getSelection().endColumn===12")
            key("\u{f700}",126,[.control,.option,.function])
            await code(window,"e.getSelection().startColumn===1 && e.getSelection().endColumn===6")
            await code(window,"e.executeEdits('test',[{range:e.getSelection(),text:'你好'}])")
            for _ in 0..<100 where window.focusedDocument?.dirty != true { try? await Task.sleep(nanoseconds:20_000_000) }
            await code(window,"e.setPosition({lineNumber:1,column:6});return true",statement:true)
            guard window.newDesk() != nil else { finish(false) }
            let second = window.focusedPaneID
            results.append("word_match=true")
            // Creating the editor and its WebView yields to other apps. Check
            // the real shortcut preconditions again after switching Desks.
            await requireKeyWindow(window)
            key("\u{7f}",51,[.command,.shift])
            guard window.focusedPaneID == id else { finish(false) }
            await code(window,"e.hasTextFocus() && e.getPosition().column===3")
            results.append("edit_location=true")
            await requireKeyWindow(window)
            key("\u{f702}",123,[.option,.command,.function])
            results.append("back second=\(window.focusedPaneID == second) first=\(window.focusedPaneID == first) still=\(window.focusedPaneID == id)")
            guard window.focusedPaneID == second else { finish(false) }
            key("\u{f703}",124,[.option,.command,.function])
            results.append("forward=\(window.focusedPaneID == id)")
            guard window.focusedPaneID == id else { finish(false) }
            results.append("back_forward=true")
            guard window.focusPane(first) else { finish(false) }
            key("e",14,.command)
            guard let recent = host.childWindows?.first(where:{ $0 is AuxiliaryPanel && $0.isVisible }) else { finish(false) }
            for _ in 0..<80 where !recent.isKeyWindow { try? await Task.sleep(nanoseconds:20_000_000) }
            guard let view = recent.contentView, let input = descendant(NSSearchField.self,view) else { finish(false) }
            @MainActor func enter(_ sheet:NSWindow) {
                NSApp.sendEvent(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:sheet.windowNumber,
                    context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!)
            }
            guard input.currentEditor() != nil else { results.append("search focus missing"); finish(false) }
            enter(recent)
            for _ in 0..<100 where !host.isKeyWindow || window.focusedPaneID != id { try? await Task.sleep(nanoseconds:20_000_000) }
            guard window.focusedPaneID == id else { finish(false) }
            results.append("recent_reuse=true")
            guard host.attachedSheet == nil else { finish(false) }
            await requireKeyWindow(window)
            shift()
            shift()
            guard let search = host.childWindows?.first(where:{ $0 is AuxiliaryPanel && $0.isVisible }),
                  let content = search.contentView, let field = self.descendant(NSSearchField.self,content),
                  let table = self.descendant(FileOutline.self,content) else { finish(false) }
            field.stringValue = "sample-nav nested"
            field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field))
            for _ in 0..<100 where table.selectedFile?.lastPathComponent != "nested-nav.txt" || !search.isKeyWindow { try? await Task.sleep(nanoseconds:30_000_000) }
            results.append("matches=\(table.numberOfRows)")
            guard table.numberOfRows == 1 else { finish(false) }
            enter(search)
            for _ in 0..<100 where window.focusedDocument?.fileURL.lastPathComponent != "nested-nav.txt" { try? await Task.sleep(nanoseconds:20_000_000) }
            guard window.focusedDocument?.fileURL.lastPathComponent == "nested-nav.txt" else { finish(false) }
            results.append("double_shift_file_search=true")
            finish(true)
        }
    }

    private var splitRequests = 0
    @objc private func recordSplit() { splitRequests += 1 }

    private func checkToolTabs(_ owner: WorkspaceWindow, _ terminal: TerminalView) async {
        let first = owner.focusedPaneID
        let session = terminal.sessionID
        let source = owner.state.selectedWorkspace
        guard let other = owner.newWorkspace(directory: root, background: true, root: root),
              let list = owner.window.contentView?.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? SidebarTable }).first,
              let sidebar = list.delegate as? WorkspaceSidebar,
              sidebar.reorder(source, row: 2, after: false) == nil,
              let drop = sidebar.reorder(source, row: 3, after: true), drop.insertion == 4, sidebar.apply(drop) else { finish(false) }
        guard owner.state.selectedWorkspace == source, owner.state.workspaces.first?.id == other.id,
              let target = sidebar.tabTarget(for: first, row: 0),
              target == sidebar.tabTarget(for: first, row: 1),
              owner.move(first, beside: target, axis: .sideBySide, merge: true, dragging: true),
              owner.state.workspaces.count == 1, owner.state.selectedWorkspace == other.id,
              owner.activeTerminal === terminal, terminal.sessionID == session, terminal.workspaceRoot == root,
              owner.state.workspaces[0].desks[0].layout.contents.map(\.id) == [target, first] else { finish(false) }
        results.append("workspace_drag=order,workspace,desk,session,root,empty-source")
        owner.window.layoutIfNeeded()
        let last = list.rect(ofRow: list.numberOfRows - 1)
        let blank = NSPoint(x: last.midX, y: last.maxY + 24)
        guard sidebar.tabDrop(first, at: blank) == .newDesk,
              sidebar.tabDrop(first, at: NSPoint(x: last.midX, y: last.midY)) == nil,
              owner.detachTabToNewDesk(first),
              owner.state.workspaces[0].desks.count == 2, owner.state.workspaces[0].desks[0].focus == target,
              owner.activeTerminal === terminal, terminal.sessionID == session,
              !owner.canDetachTab(first), !owner.detachTabToNewDesk(first) else { finish(false) }
        let desks = owner.state.workspaces[0].desks
        guard sidebar.reorder(desks[0].id, row: 2, after: false) == nil,
              sidebar.reorder(desks[0].id, row: 2, after: true)?.insertion == 3,
              sidebar.reorder(desks[1].id, row: 1, after: true) == nil,
              let up = sidebar.reorder(desks[1].id, row: 1, after: false), up.insertion == 1 else { finish(false) }
        guard sidebar.apply(up) else { finish(false) }
        guard owner.state.workspaces[0].desks.first?.id == desks[1].id,
              owner.activeTerminal === terminal, terminal.sessionID == session,
              owner.move(first, beside: target, axis: .sideBySide, merge: true, dragging: true),
              owner.state.workspaces[0].desks.count == 1 else { finish(false) }
        results.append("blank_drop=detach,focus,session,single-tab-guard,merge")
        let center = ActivityCenter()
        center.testMode = true
        center.windows = { [weak owner] in [owner].compactMap { $0 } }
        owner.activityCenter = center
        let panel = ActivityPanel(center: center, owner: owner.window)
        panel.activity.openInTab = { [weak owner, weak panel] in owner?.openTool(.activity, activity: panel?.activity) == true }
        func button(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.toolTip == localized("Open in Tab") { return button }
            for child in view.subviews { if let result = button(in: child) { return result } }
            return nil
        }
        panel.present()
        panel.activity.search.stringValue = "worker"
        guard let promote = button(in: panel.activity) else { finish(false) }
        promote.performClick(nil)
        let activity = owner.focusedPaneID
        guard !panel.isVisible, let view = owner.contentView(for: activity) as? ActivityView,
              view.search.stringValue == "worker", center.views.allObjects == [view],
              owner.terminal(for: activity) == nil else { finish(false) }
        filesPanel.openInTab = { [weak owner] directory, picker, reveal in
            owner?.openTool(.files, directory: directory, picker: picker, reveal: reveal) == true
        }
        let picker = FileSearchModel(recent: [], root: root, exactRoot: true)
        filesPanel.showTree(root: root, in: owner.window, picker: picker) { _,_,_ in }
        picker.searchField.stringValue = "nomoo-tui"
        guard let content = picker.searchField.window?.contentView, let open = button(in: content) else { finish(false) }
        open.performClick(nil)
        let files = owner.focusedPaneID
        guard !filesPanel.isOpen, let browser = owner.contentView(for: files) as? FilesTabView,
              (browser.controller.responder as? NSSearchField)?.stringValue == "nomoo-tui",
              center.views.allObjects.isEmpty, owner.terminal(for: files) == nil,
              owner.move(files, beside: activity, axis: .sideBySide),
              owner.focusPane(activity), center.views.contains(view) else { finish(false) }
        owner.window.layoutIfNeeded()
        try? await Task.sleep(nanoseconds: 300_000_000)
        list.showNewDeskDrop = true
        if let content = owner.window.contentView,
           let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: report.appendingPathExtension("png"))
        }
        owner.tabDrag(false)
        guard !list.showNewDeskDrop, owner.focusPane(files),
              let initialFolder = browser.controller.directory, browser.controller.handleShortcut("filesParent"),
              owner.currentDirectory.path == initialFolder.deletingLastPathComponent().path else { finish(false) }
        let snapshot = owner.snapshot()
        guard let data = try? JSONEncoder().encode(snapshot),
              let copy = try? JSONDecoder().decode(WindowState.self, from: data),
              copy.workspaces[0].terminalHistoryIDs.count == 2,
              copy.workspaces[0].desks[0].layout.tab(files)?.directory == owner.currentDirectory,
              copy.workspaces[0].desks[0].layout.contents.compactMap(\.tool) == [.activity, .files],
              owner.focusPane(first), owner.activeTerminal === terminal else { finish(false) }
        results.append("tools=promote,query,split,visibility,persistence,no-shell")
        owner.closePane(files, confirm: false)
        owner.closePane(activity, confirm: false)
        guard !owner.hasTab(files), !owner.hasTab(activity), center.views.allObjects.isEmpty,
              owner.activeTerminal === terminal, terminal.sessionID == session else { finish(false) }
        // Keep a split Desk intact when the source Workspace disappears.
        guard let right = owner.split(.sideBySide), owner.focusPane(first),
              let next = owner.newWorkspace(directory: root, background: true),
              let heading = sidebar.rows.firstIndex(where: { $0.id == next.id }) else { finish(false) }
        let desk = owner.state.workspaces[0].desks[0]
        owner.window.layoutIfNeeded()
        guard let cell = list.view(atColumn: 0, row: heading, makeIfNecessary: true) as? SidebarCell,
              let arrow = cell.disclosure else { finish(false) }
        func press(_ point: NSPoint, count: Int) -> NSEvent {
            NSEvent.mouseEvent(with: .leftMouseDown, location: list.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: owner.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: count, pressure: 1)!
        }
        let point = arrow.convert(NSPoint(x: arrow.bounds.midX, y: arrow.bounds.midY), to: list)
        guard list.validateProposedFirstResponder(arrow, for: press(point, count: 1)) else { finish(false) }
        arrow.performClick(nil)
        guard owner.state.selectedWorkspace == other.id, owner.activeTerminal === terminal,
              !sidebar.rows[heading].expanded else { finish(false) }
        guard let transfer = sidebar.reorder(desk.id, row: heading, after: false), transfer.onHeading,
              sidebar.apply(transfer), owner.state.workspaces.count == 1 else { finish(false) }
        guard owner.state.selectedWorkspace == next.id, owner.state.workspaces[0].selectedDesk == desk.id,
              owner.state.workspaces[0].desks.last?.layout.panes.map(\.id) == desk.layout.panes.map(\.id),
              owner.terminal(for: right) != nil, owner.activeTerminal === terminal,
              terminal.sessionID == session, terminal.workspaceRoot == nil else { finish(false) }
        guard let lastWorkspace = owner.newWorkspace(directory: root, background: true, root: root),
              let destination = sidebar.rows.firstIndex(where: { $0.id == lastWorkspace.desks[0].id }),
              let insert = sidebar.reorder(desk.id, row: destination, after: false),
              sidebar.apply(insert), owner.state.workspaces.last?.desks.first?.id == desk.id,
              owner.state.workspaces.first?.selectedDesk == next.desks[0].id,
              terminal.workspaceRoot == root, owner.focusPane(next.desks[0].focus) else { finish(false) }
        owner.window.layoutIfNeeded()
        let bottom = list.rect(ofRow: list.numberOfRows - 1)
        let space = NSPoint(x: bottom.midX, y: bottom.maxY + 20)
        guard list.isBelowRows(space) else { finish(false) }
        owner.window.sendEvent(press(space, count: 1))
        guard owner.state.selectedWorkspace == next.id else { finish(false) }
        owner.window.sendEvent(press(space, count: 2))
        guard owner.state.selectedWorkspace == lastWorkspace.id,
              owner.state.workspaces.last?.desks.count == 3,
              owner.state.workspaces.last?.desks.last?.focus == owner.focusedPaneID else { finish(false) }
        results.append("desk_transfer=disclosure-no-selection,collapsed-heading,split,insert,root,blank-double-click")
        finish(true)
    }

    private func checkSplitGuards(_ window: WorkspaceWindow, _ terminal: TerminalView) {
        let tab = window.focusedPaneID
        guard window.window.firstResponder === terminal,
              case .failure(.missingTarget) = window.splitTerminal(.sideBySide, target: UUID()) else { finish(false) }
        terminal.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        guard case .failure(.composition) = window.splitTerminal(.sideBySide, target: tab),
              terminal.hasMarkedText(), window.activeTerminal === terminal else { finish(false) }
        terminal.unmarkText()

        guard window.dropAnchor(for: tab, onto: tab, merge: false) == nil,
              let active = window.newTab(), let moved = window.activeTerminal,
              window.dropAnchor(for: active, onto: active, merge: true) == nil,
              let anchor = window.dropAnchor(for: active, onto: active, merge: false), anchor == tab,
              window.move(active, beside: anchor, axis: .sideBySide),
              window.activeTerminal === moved, window.state.workspaces[0].desks[0].layout.panes.count == 2,
              window.move(active, beside: tab, axis: .stacked, merge: true),
              window.focusPane(tab), window.activeTerminal === terminal else { finish(false) }
        results.append("focused_drag=split,merge,session-preserved")

        window.window.layoutIfNeeded()
        let container = terminal.superview
        guard let strip = window.window.contentView?.subviews.compactMap({ $0 as? TabStrip }).first,
              strip.subviews.count == 2, strip.insertion(for: tab, at: 0) == nil,
              let gap = strip.insertion(for: tab, at: strip.subviews[1].frame.maxX), gap.index == 1,
              window.move(tab, beside: gap.anchor, axis: .sideBySide, merge: true, dragging: true, insertion: gap.index),
              window.state.workspaces[0].desks[0].layout.contents.map(\.id) == [active, tab],
              window.activeTerminal === terminal,
              let start = strip.insertion(for: tab, at: 0), start.index == 0,
              window.move(tab, beside: start.anchor, axis: .sideBySide, merge: true, dragging: true, insertion: start.index),
              window.state.workspaces[0].desks[0].layout.contents.map(\.id) == [tab, active],
              window.activeTerminal === terminal, terminal.superview === container else { finish(false) }
        results.append("tab_order=right,left,no-op,session-preserved")

        let longTitle = String(repeating: "Long title ", count: 10) + "End"
        guard window.updateItem(tab, title: "A", status: nil),
              window.updateItem(active, title: longTitle, status: nil) else { finish(false) }
        window.window.layoutIfNeeded()
        guard strip.subviews[0].frame.width == TabStrip.minimumWidth,
              strip.subviews[1].frame.width == 240, strip.tabList.isHidden else { finish(false) }
        let area = strip.frame
        strip.place(in: NSRect(x: area.minX, y: area.minY, width: 300, height: 24))
        strip.layoutSubtreeIfNeeded()
        guard strip.tabList.isHidden, strip.subviews[0].frame.width == TabStrip.minimumWidth,
              strip.subviews[1].frame.width < 240, strip.bounds.contains(strip.subviews[1].frame) else { finish(false) }
        strip.place(in: NSRect(x: area.minX, y: area.minY, width: 215, height: 24))
        strip.layoutSubtreeIfNeeded()
        strip.scrollDuringDrag(at: strip.bounds.maxX - 1)
        guard strip.bounds.minX > 0 else { finish(false) }
        strip.draggingExited(nil)
        let menu = strip.tabMenu()
        guard strip.bounds.minX == 0, !strip.tabList.isHidden, strip.frame.maxX <= strip.tabList.frame.minX,
              menu.items.map(\.title) == ["A", longTitle], menu.items[0].state == .on else { finish(false) }
        menu.performActionForItem(at: 1)
        strip.layoutSubtreeIfNeeded()
        guard window.activeTerminal === moved, strip.bounds.contains(strip.subviews[1].frame),
              window.focusPane(tab) else { finish(false) }
        strip.place(in: area)
        strip.layoutSubtreeIfNeeded()
        results.append("tab_width=short,long,overflow,menu-selection")
        guard strip.tabList.isHidden, strip.bounds.minX == 0, let pane = container as? SplitTarget,
              window.paneDropAnchor(for: active, onto: tab, split: nil) == nil,
              window.paneDropAnchor(for: tab, onto: tab, split: .stacked) == active,
              pane.placement(at: NSPoint(x: pane.bounds.midX, y: pane.bounds.midY)).rect == pane.bounds,
              pane.placement(at: NSPoint(x: 1, y: pane.bounds.midY)).before,
              !pane.placement(at: NSPoint(x: pane.bounds.maxX - 1, y: pane.bounds.midY)).before,
              pane.placement(at: NSPoint(x: pane.bounds.midX, y: pane.bounds.maxY - 1)).before,
              !pane.placement(at: NSPoint(x: pane.bounds.midX, y: 1)).before else { finish(false) }
        results.append("tab_drop=scroll-cancel,center,four-edges")

        // The second split would take a tenth of an already narrow pane.
        guard case .success(let narrow) = window.splitTerminal(.sideBySide, target: tab, ratio: 0.2, background: true),
              case .failure(.insufficientSpace) = window.splitTerminal(.sideBySide, target: narrow, ratio: 0.1),
              window.window.attachedSheet == nil, window.activeTerminal === terminal else { finish(false) }
        window.renameTab(tab)
        guard window.window.attachedSheet != nil,
              case .failure(.dialog) = window.splitTerminal(.stacked, target: tab),
              window.state.workspaces[0].desks[0].layout.contents.map(\.id) == [tab, active, narrow],
              window.focusedPaneID == tab, window.activeTerminal === terminal else { finish(false) }
        results.append("split_rejection=missingTarget,composition,insufficientSpace,dialog")
    }

    // A background LaunchServices launch or switching applications can leave
    // the WebView as first responder without an active keyboard window.
    private func checkAutomaticTitleButtons(_ window: WorkspaceWindow) async {
        let workspace = window.state.workspaces[0]
        let tab = window.focusedPaneID
        let session = window.activeTerminal
        let label = localized("Use Automatic Title")
        func automaticButton(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == label { return button }
            for child in view.subviews {
                if let button = automaticButton(in: child) { return button }
            }
            return nil
        }
        for id in [workspace.id, workspace.selectedDesk, tab] {
            guard window.updateItem(id, title: "Manual", status: nil),
                  let menu = window.itemMenu(id), menu.item(withTitle: label)?.state == .off,
                  menu.item(withTitle: localized("Rename")) != nil else { finish(false) }
            menu.performActionForItem(at: menu.indexOfItem(withTitle: localized("Rename")))
            guard let content = window.window.attachedSheet?.contentView,
                  let button = automaticButton(in: content),
                  button.isEnabled else { finish(false) }
            button.performClick(nil)
            await waitUntil { window.window.attachedSheet == nil && window.itemMenu(id)?.item(withTitle: label)?.state == .on }
            guard window.updateItem(id, title: "Pinned", status: nil),
                  let actions = window.itemMenu(id), actions.indexOfItem(withTitle: label) >= 0 else { finish(false) }
            actions.performActionForItem(at: actions.indexOfItem(withTitle: label))
            guard window.itemMenu(id)?.item(withTitle: label)?.state == .on,
                  window.focusedPaneID == tab, window.activeTerminal === session else { finish(false) }
        }
        results.append("automatic_title=sheet,menu,workspace,desk,tab")
    }

    // Only activate this test bundle. The first-launch check in
    // StartupFocus.swift intentionally runs without this assistance.
    private func activateTestInstance() {
        guard Bundle.main.bundleIdentifier == "dev.nomoo.tests.workspace" else { return }
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        options.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: options) { _, _ in }
    }

    private func requireKeyWindow(_ window: WorkspaceWindow) async {
        if NSApp.isActive && window.window.isKeyWindow { return }
        results.append("awaiting_activation")
        window.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        for attempt in 0..<100 {
            if NSApp.isActive && window.window.isKeyWindow { return }
            if attempt == 8, !NSApp.isActive { activateTestInstance() }
            if NSApp.isActive { window.window.makeKeyAndOrderFront(nil) }
            try? await Task.sleep(nanoseconds:50_000_000)
        }
        results.append("activation_unavailable")
        finish(false)
    }

    private func checkMixedEditors(_ window: WorkspaceWindow) {
        let terminalID = window.focusedPaneID
        guard let terminal = window.activeTerminal else { finish(false) }
        Task { @MainActor in
            var ids: [UUID] = []
            var documents: [DocumentPane] = []
            for index in 0..<4 {
                let file = root.appendingPathComponent("mixed-\(index).swift")
                guard (try? "let value = \(index)\n".write(to: file, atomically: true, encoding: .utf8)) != nil,
                      let id = window.newTab(file: file) else { finish(false) }
                let pane = await loadedDocument(window)
                ids.append(id)
                documents.append(pane)
                await code(window, "e.hasTextFocus() && e.getValue().includes('value = \(index)')")
            }
            guard let web = documents[0].codeView, let host = web.superview,
                  documents.allSatisfy({ $0.codeView === web }) else { finish(false) }
            let rules = [
                ["key":"cmd+d","command":"editor.action.copyLinesDownAction","when":"editorTextFocus && !editorReadonly && !editorHasSelection"],
                ["key":"cmd+d","command":"editor.action.duplicateSelection","when":"editorTextFocus && !editorReadonly && editorHasSelection"],
                ["key":"cmd+k cmd+c","command":"editor.action.commentLine"],
                ["key":"cmd+w","command":"editor.action.deleteLines"]
            ]
            var config = EditorPreferences(["[swift]":["editor.tabSize":2,"editor.detectIndentation":false]], rules)
            try? config.setFormatters(["swift = /usr/bin/tr a-z A-Z"])
            guard config.bindings.count == 1 else { finish(false) }
            for (key,command) in [("cmd+enter","lineBreakInsert"),
                                  ("shift+cmd+enter","editor.action.insertLineAfter"),("shift+cmd+8","editor.action.toggleColumnSelection"),
                                  ("shift+f6","editor.action.changeAll")] {
                guard config.assign(key,to:command) else { finish(false) }
            }
            config.bindings.append(["key":"shift+enter","command":"editor.action.insertLineAfter","when":"editorTextFocus"])
            MonacoHost.configure(config)
            await code(window,"e.getModel().getOptions().tabSize===2 && e.hasTextFocus()")
            @MainActor func press(_ text: String, _ key: UInt16, _ flags: NSEvent.ModifierFlags = .command) async {
                await self.requireKeyWindow(window)
                if window.focusedDocument != nil {
                    await self.code(window,"e.hasTextFocus() && document.hasFocus()")
                }
                let event = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:flags,
                    timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.window.windowNumber,
                    context:nil, characters:text, charactersIgnoringModifiers:text, isARepeat:false, keyCode:key)!
                NSApp.sendEvent(event)
            }
            let menu = NSMenu()
            let desk = NSMenu()
            menu.addItem(withTitle:"Desk", action:nil, keyEquivalent:"").submenu = desk
            desk.addItem(withTitle:"Split",action:#selector(recordSplit),keyEquivalent:"d").target = self
            desk.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
            desk.addItem(withTitle:"Zoom out",action:#selector(recordSplit),keyEquivalent:"-").target = self
            NSApp.mainMenu = menu
            NSApp.activate(ignoringOtherApps:true)
            window.window.makeKeyAndOrderFront(nil)
            for _ in 0..<50 where !window.window.isKeyWindow { try? await Task.sleep(nanoseconds:20_000_000) }
            guard window.window.isKeyWindow else { results.append("No key window"); finish(false) }
            await press("d",2)
            await press("-",27)
            guard splitRequests == 2 else { results.append("editor_menu_conflict"); finish(false) }
            await code(window,"e.getModel().getLineContent(1)==='let value = 3'")
            await press("l",37,[.command,.option])
            await code(window,"e.getValue().startsWith('LET VALUE')")
            await code(window,"e.trigger('test','undo',null);return true",statement:true)
            await code(window,"e.getModel().getLineContent(1)==='let value = 3'")
            NomooShortcuts.current["nomoo.format"] = "alt+cmd+r"
            MonacoHost.configure(config)
            await press("r",15,[.command,.option])
            await code(window,"e.getValue().startsWith('LET VALUE')")
            await code(window,"e.trigger('test','undo',null);return true",statement:true)
            await code(window,"e.getModel().getLineContent(1)==='let value = 3'")
            NomooShortcuts.current = NomooShortcuts.defaults
            MonacoHost.configure(config)
            results.append("format_rebind_and_undo=true")
            await press("\r",36,.shift)
            await code(window,"e.getPosition().lineNumber===2 && e.getModel().getLineContent(1).startsWith('let value')")
            await code(window,"e.trigger('test','undo',null);return true",statement:true)
            do {
                await code(window,"e.setPosition({lineNumber:1,column:4});return true",statement:true)
                await press("\r",36)
                await code(window,"e.getModel().getLineContent(1)==='let' && e.getPosition().lineNumber===1")
                await code(window,"e.trigger('test','undo',null);return true",statement:true)
                await press("\r",36,[.command,.shift])
                await code(window,"e.getPosition().lineNumber===2 && e.getModel().getLineContent(1).startsWith('let value')")
                await code(window,"e.trigger('test','undo',null);return true",statement:true)
                await press("8",28,[.command,.shift])
                await code(window,"e.getRawOptions().columnSelection===true")
                await press("8",28,[.command,.shift])
                await code(window,"e.getRawOptions().columnSelection===false")
                await code(window,"e.setPosition({lineNumber:1,column:2});return true",statement:true)
                await press("\u{f709}",97,[.shift,.function])
                await code(window,"e.getModel().getValueInRange(e.getSelection())==='let'")
                await code(window,"e.setPosition({lineNumber:1,column:1});return true",statement:true)
                results.append("editor_enter_column_change_all=true")
            }
            await press("k",40)
            await press("c",8)
            await code(window,"e.getValue().startsWith('//')")
            await code(window,"e.trigger('test','undo',null);return true",statement:true)
            guard splitRequests == 2, window.focusPane(terminalID), window.window.firstResponder === terminal else { finish(false) }
            await press("d",2)
            guard splitRequests == 3, window.focusPane(ids[3]) else { finish(false) }
            results.append("terminal_split_shortcut=true")
            MonacoHost.configure(EditorPreferences())
            await code(window,"e.getModel().getOptions().tabSize===4 && e.getValue().startsWith('let value')")
            await press("d",2)
            guard splitRequests == 4 else { finish(false) }
            results.append("editor_keybindings=true")
            await code(window,"e.executeEdits('test',[{range:e.getSelection(),text:'// 未保存'}])")
            guard window.move(ids[0], beside: ids[3], axis: .stacked),
                  window.move(ids[1], beside: terminalID, axis: .stacked),
                  window.move(ids[2], beside: ids[1], axis: .sideBySide) else { finish(false) }
            window.window.setContentSize(NSSize(width: 1120, height: 690))
            window.window.layoutIfNeeded()
            await code(window,"document.querySelectorAll('.slot').length===4 && e.hasTextFocus()")
            results.append("four_editors_one_webview=true")
            await requireKeyWindow(window)
            guard window.focusPane(ids[0]), window.focusPane(ids[1]) else { finish(false) }
            await code(window,"e.hasTextFocus() && e.getValue().includes('value = 1')")
            let delivered: Bool = await withCheckedContinuation { continuation in
                web.callAsyncJavaScript("await window.webkit.messageHandlers.code.postMessage({id,focus:0});return true",
                    arguments:["id":documents[0].codeID],in:nil,in:.page) { result in
                    continuation.resume(returning:(try? result.get() as? Bool) == true)
                }
            }
            guard delivered, window.focusedDocument === documents[1] else { finish(false) }
            results.append("stale_focus_ignored=true")
            await requireKeyWindow(window)
            await code(window,"nomoo.editor('\(documents[0].codeID)').focus();return true",statement:true)
            for _ in 0..<50 where window.focusedDocument !== documents[0] {
                try? await Task.sleep(nanoseconds:20_000_000)
            }
            guard window.focusedDocument === documents[0] else { finish(false) }
            results.append("current_focus_accepted=true")
            @MainActor func checkCoreFocus(_ id: UUID) {
                let core = NomooCore(windows: [window])
                let target = CoreKind.tab.id(id)
                var query = CoreRequest("get")
                query.kind = .tab
                query.reference = "focused"
                guard let rows = try? core.snapshot(),
                      rows.filter({ $0.type == .tab && $0.focused == true }).map(\.id) == [target],
                      core.perform(query).objects?.first?.id == target else { self.finish(false) }
            }
            checkCoreFocus(ids[0])
            for (index, pane) in documents.enumerated() {
                await requireKeyWindow(window)
                guard window.focusPane(ids[index]) else { finish(false) }
                await code(window, "e.hasTextFocus() && e.getValue().includes('value = \(index)')")
                checkCoreFocus(ids[index])
                let point = host.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.midY), from: pane)
                let header = host.convert(NSPoint(x: pane.bounds.midX, y: pane.bounds.maxY-10), from: pane)
                guard web.hitTest(point) != nil, web.hitTest(header) == nil else { finish(false) }
                let center = web.convert(point, from: host)
                let y = web.isFlipped ? center.y : web.bounds.height-center.y
                await code(window, "e.getDomNode().contains(document.elementFromPoint(\(center.x),\(y)))")
            }
            guard web.hitTest(host.convert(NSPoint(x: terminal.bounds.midX,y: terminal.bounds.midY),from: terminal)) == nil,
                  window.focusPane(terminalID), window.window.firstResponder === terminal else { finish(false) }
            checkCoreFocus(terminalID)
            results.append("core_focus_tracks_shared_editors_and_terminal=true")
            terminal.send("printf 'MONOO_%s\\n' MIXED")
            terminal.submit()
            for _ in 0..<100 where terminal.snapshot()?.contains("MONOO_MIXED") != true {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            guard terminal.snapshot()?.contains("MONOO_MIXED") == true, window.newDesk() != nil,
                  web.isHidden, window.focusPane(ids[3]) else { finish(false) }
            await code(window, "e.hasTextFocus() && e.getValue().includes('未保存')")
            await code(window,"e.trigger('test','undo',null); return true",statement:true)
            await code(window,"!e.getValue().includes('未保存')")
            guard !documents[3].dirty else { finish(false) }
            results.append("terminal_input_and_desk_undo=true")
            for id in ids {
                guard window.focusPane(id) else { finish(false) }
                window.closePane()
                await waitUntil { !window.shutdownPending }
                guard !window.containsPane(id) else { finish(false) }
            }
            guard web.superview == nil else { finish(false) }
            results.append("released_last_model=true")
            var cold: DocumentPane?
            var firstID: UUID?
            for index in 0..<19 {
                let file = root.appendingPathComponent("cache-\(index).txt")
                guard (try? "sample \(index)".write(to: file, atomically: true, encoding: .utf8)) != nil,
                      let id = window.newTab(file: file) else { finish(false) }
                await code(window,"e.getValue()==='sample \(index)'")
                if index == 0 {
                    firstID = id
                    cold = window.focusedDocument
                    await code(window,"e.executeEdits('test',[{range:e.getSelection(),text:'🙂草稿'}])")
                }
            }
            guard let cold, let firstID, cold.dirty, let current = window.focusedDocument?.codeView,
                  let evicted = try? await current.evaluateJavaScript("nomoo.flush('\(cold.codeID)')===null") as? Bool,
                  evicted, window.focusPane(firstID) else { finish(false) }
            await code(window,"e.getValue()==='🙂草稿sample 0'")
            results.append("evicted_draft_restored=true")
            finish(true)
        }
    }

    private func checkContentAppearance(_ window: WorkspaceWindow) {
        window.setBackgroundImage(NSImage(named: NSImage.applicationIconName)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        func change(_ size: Int) {
            var prefs = GeneralPreferences()
            prefs.fontSize = size
            prefs.terminalOptions = ["font-family": "Menlo", "adjust-cell-height": "10%"]
            window.general = prefs
            window.previewGlass(opacity: Double(size), transparency: 40, windowBlur: 12, blur: 3, tint: NSColor.systemBlue.withAlphaComponent(0.1))
            guard let backdrop = window.window.contentView?.subviews.compactMap({ $0 as? WindowGlass }).first,
                  !backdrop.isHidden, !backdrop.wallpaper.isHidden, backdrop.wallpaper.layer?.contents != nil,
                  abs(backdrop.wallpaper.alphaValue - Double(size) / 100) < 0.001 else { self.finish(false) }
        }
        func preview(_ markdown: Bool) {
            let file = self.root.appendingPathComponent(markdown ? "style.md" : "style.html")
            let content = markdown ? "# Heading\n\nBody" :
                "<style>body{background:#0b1323;font:14px/1.6 sans-serif}h1{color:red;font:28px sans-serif}</style><h1>Heading</h1><p>Body</p>"
            guard (try? content.write(to: file, atomically: true, encoding: .utf8)) != nil,
                  let tab = window.newTab(file: file) else { self.finish(false) }
            func verify(_ size: Int, restored: Bool = false) {
                if !restored { change(size) }
                guard let pane = window.focusedDocument, let web = pane.web,
                      window.window.firstResponder === web else { self.finish(false) }
                web.evaluateJavaScript("""
                    (() => { const css = s => getComputedStyle(document.querySelector(s));
                    return [css('p').fontFamily,css('p').fontSize,css('body').backgroundColor,
                            css('html').backgroundColor,css('h1').fontSize] })()
                    """) { value, error in
                    self.results.append("\(file.pathExtension) \(size): \(String(describing: value as? [String]))")
                    guard let attrs = value as? [String], attrs[0].contains("Menlo"), attrs[1] == "\(size)px",
                          markdown || attrs[4] == "\(size * 2)px",
                          attrs[2] == "rgba(0, 0, 0, 0)", attrs[3] == attrs[2],
                          web.value(forKey: "drawsBackground") as? Bool == false else { self.finish(false) }
                    if size == 16 { verify(21); return }
                    if !restored {
                        guard window.newDesk() != nil else { self.finish(false) }
                        self.wait(for: { pane.web == nil }) {
                            change(19)
                            guard window.focusPane(tab) else { self.finish(false) }
                            self.wait(for: { window.focusedDocument?.ready == true }) { verify(19, restored: true) }
                        }
                        return
                    }
                    window.general = GeneralPreferences()
                    web.evaluateJavaScript("getComputedStyle(document.querySelector('p')).fontSize") { value, _ in
                        guard value as? String == (markdown ? "15px" : "14px") else { self.finish(false) }
                        change(19)
                        pane.toggleMode()
                        Task { @MainActor in
                            await self.checkCodeStyle(window, size: 19)
                            change(16)
                            await self.checkCodeStyle(window, size: 16)
                            self.results.append("\(file.pathExtension)_reset_and_source=true")
                            if markdown { preview(false) } else { self.finish(true) }
                        }
                    }
                }
            }
            self.wait(for: { window.focusedDocument?.ready == true }) { verify(16) }
        }
        Task { @MainActor in
            for ext in ["swift", "txt"] {
                let file = root.appendingPathComponent("style.\(ext)")
                guard (try? "let count = 42".write(to: file, atomically: true, encoding: .utf8)) != nil,
                      window.newTab(file: file) != nil else { finish(false) }
                for size in [16, 21] {
                    change(size)
                    await checkCodeStyle(window, size: size)
                }
                results.append("\(ext)_live=true")
            }
            preview(true)
        }
    }

    private func checkHTML(_ window: WorkspaceWindow) {
        let file = root.appendingPathComponent("preview.HTM")
        let html = "<style>h1{color:rgb(10,20,30)}</style><h1>Before</h1><script>document.querySelector('h1').remove()</script>"
        guard (try? html.write(to: file, atomically: true, encoding: .utf8)) != nil,
              window.newTab(file: file) != nil else { finish(false) }
        wait(for: { window.focusedDocument?.ready == true }) {
            guard let pane = window.focusedDocument, let view = pane.web,
                  window.window.firstResponder === view else { self.finish(false) }
            view.evaluateJavaScript("""
                const h = document.querySelector('h1')
                h.innerText === 'Before' && getComputedStyle(h).color === 'rgb(10, 20, 30)' &&
                    !window.webkit?.messageHandlers?.nomoo
                """) { valid, _ in
                guard valid as? Bool == true else { self.finish(false) }
                self.results.append("html_static_preview=true")
                pane.toggleMode()
                Task { @MainActor in
                    await self.code(window, "e.getModel().getLanguageId()==='html' && e.getRawOptions().readOnly")
                    guard pane.draft == html, !pane.editing else { self.finish(false) }
                    pane.toggleMode()
                    pane.editButton.performClick(nil)
                    await self.code(window, "!e.getRawOptions().readOnly")
                    await self.code(window, "e.setValue(e.getValue().replace('Before','After'));return true", statement: true)
                    pane.editButton.performClick(nil)
                    self.verifyHTML(window, pane: pane, html: html)
                }
            }
        }
    }

    private func verifyHTML(_ window: WorkspaceWindow, pane: DocumentPane, html: String) {
        self.wait(for: { pane.ready }) {
            pane.web?.evaluateJavaScript("document.querySelector('h1').innerText") { title, _ in
                guard title as? String == "After", !pane.editing, !pane.dirty,
                      (try? String(contentsOf: pane.fileURL, encoding: .utf8)) == html.replacingOccurrences(of: "Before", with: "After")
                else { self.finish(false) }
                self.results.append("html_edit_preview=true")
                self.checkMarkdown(window)
            }
        }
    }

    private func checkMarkdown(_ window: WorkspaceWindow) {
        let file = root.appendingPathComponent("outline.md")
        let initial = "# First\n\n[Open](child/nomoo-tui.txt)\n\n~~~\n# ignored\n~~~\n\n## Second\n\nBody\n"
        guard (try? initial.write(to: file, atomically: true, encoding: .utf8)) != nil,
              let id = window.newTab(file: file) else { finish(false) }
        results.append("markdown_created=true")
        wait(for: { window.focusedDocument?.ready == true }) {
            guard let pane = window.focusedDocument, let editor = pane.web,
                  window.window.firstResponder === editor else { self.finish(false) }
            self.results.append("markdown_ready=true")
            editor.evaluateJavaScript("document.querySelector('.ProseMirror').isContentEditable") { value, _ in
                guard value as? Bool == false, !pane.editing else { self.finish(false) }
                pane.editButton.performClick(nil)
                self.editMarkdown(window, editor: editor, pane: pane, id: id, file: file)
            }
        }
    }

    private func editMarkdown(_ window: WorkspaceWindow, editor: WKWebView, pane: DocumentPane, id: UUID, file: URL) {
        pane.collectHeadings()
        pane.jumpToHeading(1)
        editor.evaluateJavaScript("""
            const heading = getSelection().anchorNode.parentElement.closest('h2')
            if (!heading) throw Error('heading navigation')
            document.execCommand('insertText', false, 'Edited ')
            """) { _, error in
            if let error { self.results.append(error.localizedDescription); self.finish(false) }
            self.wait(for: { pane.dirty && pane.draft.contains("Edited Second") }) {
                self.results.append("markdown_edit=true")
                pane.toggleMode()
                self.wait(for: { pane.web == nil }) {
                    self.checkMarkdownSource(window, pane: pane, id: id, file: file)
                }
            }
        }
    }

    private func checkMarkdownSource(_ window: WorkspaceWindow, pane: DocumentPane, id: UUID, file: URL) {
        Task { @MainActor in
            guard pane.draft.contains("~~~\n# ignored\n~~~") else { finish(false) }
            await code(window, "e.getModel().getLanguageId()==='markdown'")
            pane.collectHeadings()
            pane.jumpToHeading(1)
            await code(window, "e.getModel().getValueInRange(e.getSelection()) === '## Edited Second'")
            await code(window, "e.executeEdits('test',[{range:e.getSelection(),text:'## 改动'}])")
            wait(for: { pane.draft.contains("## 改动") }) {
                self.previewMarkdownAgain(window, pane: pane, id: id, file: file)
            }
        }
    }

    private func previewMarkdownAgain(_ window: WorkspaceWindow, pane: DocumentPane, id: UUID, file: URL) {
        self.results.append("markdown_source=true")
        pane.toggleMode()
        self.wait(for: { pane.ready }) {
            self.results.append("markdown_preview_again=true")
            let previous = pane.web
            guard window.newDesk() != nil else { self.finish(false) }
            var detached = false
            self.wait(for: { [weak previous] in
                if !detached && pane.web == nil {
                    detached = true
                    self.results.append("markdown_detached=true")
                }
                return previous == nil
            }) {
                self.results.append("markdown_reclaimed=true")
                guard pane.web == nil, window.focusPane(id) else { self.finish(false) }
                self.wait(for: { pane.ready }) {
                    pane.web?.evaluateJavaScript("document.querySelector('h2').innerText") { title, _ in
                        guard title as? String == "改动" else { self.finish(false) }
                        pane.save { ok in
                            guard ok, !pane.dirty,
                                  (try? String(contentsOf: file, encoding: .utf8)) == pane.draft else { self.finish(false) }
                            self.results.append("markdown_restore_save=true")
                            self.checkMarkdownTab(window, pane: pane, id: id)
                        }
                    }
                }
            }
        }
    }

    private func checkMarkdownTab(_ window: WorkspaceWindow, pane: DocumentPane, id: UUID) {
        var opened: URL?
        window.openReference = { url, _, _, external in if external { opened = url } }
        pane.web?.evaluateJavaScript("""
            const a = document.querySelector('a')
            window.webkit.messageHandlers.nomoo.postMessage({resolve:{link:a.getAttribute('href')},open:true,external:true})
            true
            """) { _, error in
            guard error == nil else { self.finish(false) }
            self.wait(for: { opened?.lastPathComponent == "nomoo-tui.txt" }) {
                self.results.append("markdown_link=true")
                let previous = pane.web
                guard window.newTab(file: self.root.appendingPathComponent("reader.txt")) != nil else { self.finish(false) }
                self.wait(for: { [weak previous] in previous == nil }) {
                    guard pane.web == nil, window.focusPane(id) else { self.finish(false) }
                    self.wait(for: { window.focusedDocument?.ready == true }) {
                        guard let pane = window.focusedDocument, pane.editing else { self.finish(false) }
                        self.results.append("markdown_tab_reclaimed=true")
                        pane.editButton.performClick(nil)
                        self.wait(for: { !pane.editing }) {
                            pane.web?.evaluateJavaScript("document.querySelector('.ProseMirror').isContentEditable") { value, _ in
                                guard value as? Bool == false else { self.finish(false) }
                                self.results.append("markdown_done_readonly=true")
                                self.finish(true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func checkFileIO(_ window: WorkspaceWindow, _ original: TerminalView) async {
        let terminal = window.focusedPaneID
        let clean = root.appendingPathComponent("clean.txt")
        let draft = root.appendingPathComponent("dirty.txt")
        let alias = root.appendingPathComponent("clean-alias.txt")
        do {
            try "first\nsecond\nthird".write(to: clean, atomically: true, encoding: .utf8)
            try "old".write(to: draft, atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: clean)
        } catch { finish(false) }
        guard let first = window.newTab(file: clean, line: 1),
              window.focusedDocument == nil, window.window.firstResponder is DeferredFile,
              window.newTab(file: alias, line: 3) == first, window.focusPane(terminal) else { finish(false) }
        func hasPendingLine(_ line: Int) -> Bool {
            guard let tab = window.snapshot().workspaces[0].desks[0].layout.tab(first) else { return false }
            return tab.line == line && tab.position == nil
        }
        guard hasPendingLine(3) else { finish(false) }
        func findReader(_ view: NSView) -> DocumentPane? {
            if let pane = view as? DocumentPane, pane.fileURL == clean { return pane }
            for subview in view.subviews {
                if let found = findReader(subview) { return found }
            }
            return nil
        }
        let content = window.window.contentView!
        for _ in 0..<200 where findReader(content) == nil { try? await Task.sleep(for: .milliseconds(15)) }
        guard findReader(content) != nil, window.window.firstResponder === original,
              window.focusedPaneID == terminal, window.focusPane(first) else { finish(false) }
        await code(window, "e.getPosition().lineNumber===3")
        guard window.newTab(file: clean, line: 2) == first, hasPendingLine(2) else { finish(false) }
        await code(window, "e.getPosition().lineNumber===2")
        await code(window, "e.setPosition({lineNumber:2,column:4});return true", statement: true)
        await code(window, "e.getModel().getOffsetAt(e.getPosition())===9")
        let released = { [weak pane = window.focusedDocument] in pane == nil }
        guard let second = window.newTab(file: draft) else { finish(false) }
        await code(window, "e.setValue('未保存');return true", statement: true)
        let dirty = window.focusedDocument
        for _ in 0..<100 where dirty?.dirty != true { try? await Task.sleep(for: .milliseconds(10)) }
        guard let dirty, dirty.dirty else { finish(false) }
        // Cursor updates normally ride requestAnimationFrame. Detaching a
        // model also sends the position when the window is fully occluded.
        guard window.snapshot().workspaces[0].desks[0].layout.tab(first)?.position?.offset == 9
        else { finish(false) }
        results.append("pending_alias_latest_line_and_terminal_focus=true")

        // Hit the byte budget before the model-count limit, without relying on
        // memory pressure, private WebKit APIs or the idle timer.
        let text = String(repeating: String(repeating: "z", count: 127) + "\n", count: 4096)
        for index in 0..<11 {
            let url = root.appendingPathComponent("large-\(index).txt")
            guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil,
                  window.newTab(file: url) != nil else { finish(false) }
            await code(window, "e.getModel().getValueLength()===524288")
        }
        for _ in 0..<100 where !released() { try? await Task.sleep(for: .milliseconds(20)) }
        let layout = window.snapshot().workspaces[0].desks[0].layout
        guard released(), layout.tab(first)?.position?.offset == 9, window.hasUnsavedChanges(second),
              let web = window.focusedDocument?.codeView,
              (try? await web.evaluateJavaScript("nomoo.flush('\(dirty.codeID)')===null")) as? Bool == true
        else { finish(false) }
        do {
            try "first\nsecond\nnewer".write(to: clean, atomically: true, encoding: .utf8)
            try "external".write(to: draft, atomically: true, encoding: .utf8)
        } catch { finish(false) }
        guard window.focusPane(first) else { finish(false) }
        await code(window, "e.getValue().endsWith('newer') && e.getPosition().lineNumber===2 && e.getPosition().column===4")
        guard window.focusPane(second), window.focusedDocument === dirty else { finish(false) }
        await code(window, "e.getValue()==='未保存'")
        guard dirty.dirty, (try? String(contentsOf: draft, encoding: .utf8)) == "external" else { finish(false) }
        results.append("file_io=clean-eviction,restore-offset,reread-disk,dirty-draft-kept")

        func find<T: NSView>(_ type: T.Type, in view: NSView, where matches: (T) -> Bool) -> T? {
            if let item = view as? T, matches(item) { return item }
            for child in view.subviews {
                if let item = find(type, in: child, where: matches) { return item }
            }
            return nil
        }
        guard window.window.isDocumentEdited,
              let header = find(TabHeader.self, in: content, where: { $0.tabID == second && !$0.isHiddenOrHasHiddenAncestor }),
              header.isAccessibilitySelected(), header.accessibilitySubrole() == .tabButtonSubrole,
              header.accessibilityLabel()?.contains(localized("Edited")) == true,
              window.focusPane(terminal), header.accessibilityPerformPress(), window.focusedPaneID == second,
              window.performCommand("save") else { finish(false) }
        await waitUntil { window.window.attachedSheet?.isVisible == true }
        guard let sheet = window.window.attachedSheet?.contentView,
              let field = find(NSTextField.self, in: sheet, where: { $0.isEditable }),
              let saveCopy = find(NSButton.self, in: sheet, where: { $0.title == localized("Save as New File") })
        else { finish(false) }
        let copy = root.appendingPathComponent("recovered.txt")
        field.stringValue = copy.lastPathComponent
        saveCopy.performClick(nil)
        await waitUntil { !dirty.isSaving && !dirty.dirty && !window.window.isDocumentEdited }
        guard let saved = window.snapshot().workspaces[0].desks[0].layout.tab(second),
              saved.file == copy, saved.label == copy.lastPathComponent, header.caption.stringValue == saved.label,
              dirty.fileURL == copy, window.newTab(file: copy) == second, window.focusedDocument === dirty,
              (try? String(contentsOf: copy, encoding: .utf8)) == "未保存" else { finish(false) }
        await code(window, "e.setValue('revised');return true", statement: true)
        await waitUntil { dirty.dirty }
        guard window.performCommand("save") else { finish(false) }
        await waitUntil { !dirty.isSaving && !dirty.dirty }
        guard (try? String(contentsOf: copy, encoding: .utf8)) == "revised",
              (try? String(contentsOf: draft, encoding: .utf8)) == "external",
              let reopened = window.newTab(file: draft), reopened != second else { finish(false) }
        await code(window, "e.getValue()==='external'")
        results.append("file_copy=conflict-recovery,retarget,save,dedup,accessible-edited-marker")

        let rtf = root.appendingPathComponent("preview.rtf")
        guard (try? Data("{\\rtf1 hello}".utf8).write(to: rtf)) != nil else { finish(false) }
        for url in [rtf, root.appendingPathComponent("missing.txt")] {
            guard window.newTab(file: url) != nil else { finish(false) }
            await waitUntil { window.canPerformCommand("openExternal") }
            guard let preview = find(FilePreview.self, in: content, where: { $0.file == url }),
                  (preview is SystemFilePreview) == (url == rtf),
                  preview.opener?.file == url, window.canPerformCommand("chooseExternal"),
                  !window.canPerformCommand("save"), !window.canPerformCommand("preview") else { finish(false) }
        }
        results.append("file_open_with=quick-look-and-error-view")
        finish(true)
    }

    private func checkLifetime(_ window: WorkspaceWindow, _ original: TerminalView) {
        guard let content = window.window.contentView, let session = original.sessionID else { finish(false) }
        let first = window.focusedPaneID
        let url = root.appendingPathComponent("restored.swift")
        let terminal = ContentTab(directory: root)
        let file = ContentTab(directory: root, file: url)
        let unopened = ContentTab(directory: root, file: root.appendingPathComponent("unopened.md"))
        var pane = PaneState(terminal)
        pane.tabs += [file, unopened]
        var desk = DeskState(pane: terminal)
        desk.layout = .terminal(pane)
        func hasDocument(_ view: NSView) -> Bool {
            view is DocumentPane || view is WKWebView || view.subviews.contains(where: hasDocument)
        }
        guard (try? "initial".write(to: url, atomically: true, encoding: .utf8)) != nil,
              window.appendLayout(desk, to: window.state.selectedWorkspace), window.focusDesk(desk.id),
              window.containsPane(file.id), !hasDocument(content) else { finish(false) }
        // A workspace change keeps visible shortcut targets in sidebar order.
        // A reused row must never act on a previously displayed tab.
        guard let other = window.newWorkspace(directory: root, name: "Second", background: true),
              let list = content.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? SidebarTable }).first
        else { finish(false) }
        func cell(_ row: Int) -> SidebarCell? {
            list.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCell
        }
        guard cell(2)?.inlineTabID != nil, cell(2)?.regularTabsButton == nil,
              window.performCommand("toggleDeskDisclosure"),
              let expand = cell(2)?.regularTabsButton, expand.title == "+2" else { finish(false) }
        expand.performClick(nil)
        guard list.numberOfRows == 8, cell(2)?.regularTabsButton?.title == "−2",
              cell(7)?.statusIcon?.identifier?.rawValue == other.desks[0].id.uuidString,
              let merged = cell(7), merged.inlineTabID != nil,
              merged.toolTip == NomooShortcuts.tooltip(merged.indicatorHelp ?? "", "desk5"),
              let group = cell(2), group.state == .selected,
              group.toolTip == group.indicatorHelp,
              window.focusDesk(other.selectedDesk), cell(2) === group,
              cell(7)?.toolTip == NomooShortcuts.tooltip(merged.indicatorHelp ?? "", "desk5"),
              group.state == .unselected, group.toolTip == group.indicatorHelp,
              cell(3)?.statusIcon?.identifier?.rawValue == terminal.id.uuidString,
              window.focusDesk(desk.id), group.state == .selected,
              let row = cell(4), row.statusIcon?.identifier?.rawValue == file.id.uuidString,
              row.actions.allSatisfy({ $0.identifier?.rawValue == file.id.uuidString }),
              !hasDocument(content) else { finish(false) }
        results.append("lifetime=workspace-switch,sidebar-targets,shortcut-hints")
        original.send("print BACKGROUND_''ALIVE")
        original.submit()
        let updated = "// updated before first presentation\n"
        guard (try? updated.write(to: url, atomically: true, encoding: .utf8)) != nil,
              window.focusPane(unopened.id), window.focusedDocument == nil,
              window.focusPane(file.id), window.focusedDocument == nil else { finish(false) }
        window.closePane(unopened.id, confirm: false)
        Task { @MainActor in
            let document = await loadedDocument(window)
            guard document.draft == updated, document.bounds.height == document.superview?.bounds.height,
                  window.focusPane(terminal.id), window.focusPane(file.id),
                  window.focusedDocument === document else { finish(false) }
            window.closePane(file.id, confirm: false)
            await waitUntil { !window.shutdownPending }
            guard !window.containsPane(unopened.id), !window.containsPane(file.id),
                  window.activeTerminal === window.terminal(for: terminal.id) else { finish(false) }
            wait(for: { [weak document] in
                document == nil && original.snapshot()?.contains("BACKGROUND_ALIVE") == true
            }) {
                guard window.focusPane(first), window.activeTerminal === original,
                      original.sessionID == session, !hasDocument(content) else { self.finish(false) }
                self.results.append("lifetime=lazy-file,cancel-in-flight,latest-content,close-release,background-output,same-session")
                self.finish(true)
            }
        }
    }

    private func wait(for condition: @escaping () -> Bool, deadline: Date = Date().addingTimeInterval(7),
                      then next: @escaping () -> Void) {
        if condition() { next() }
        else if Date() > deadline { finish(false) }
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.wait(for: condition, deadline: deadline, then: next) }
        }
    }

    private func finish(_ passed: Bool, line: Int = #line) -> Never {
        if !passed {
            results.append("failed_line=\(line) active=\(NSApp.isActive) key=\(controller?.window.isKeyWindow == true) front=\(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0) pid=\(getpid())")
        }
        var ok = passed
        if !passed, let terminalUnderTest, let surface = terminalUnderTest.surface {
            let size = ghostty_surface_size(surface)
            results.append("failure_surface_size=\(size.width_px)x\(size.height_px) bounds=\(terminalUnderTest.bounds)")
            results.append("failure_terminal=\((terminalUnderTest.snapshot() ?? "").suffix(1200).debugDescription)")
        }
        results.append("result=\(passed ? "pass" : "fail")")
        do { try (results.joined(separator: "\n") + "\n").write(to: report, atomically: true, encoding: .utf8) }
        catch { ok = false }
        controller?.dispose()
        if let agentFixture { try? FileManager.default.removeItem(at: agentFixture.root) }
        if grid || visibility || CommandLine.arguments.last == "--clear" { try? FileManager.default.removeItem(at: root) }
        exit(ok ? 0 : 1)
    }

    @MainActor
    static func main() throws {
        let arguments = CommandLine.arguments
        if arguments.count == 2, arguments[1] == "--visibility-pty" { runVisibilityPTY() }
        let grid = arguments.count == 3 && arguments[2] == "--grid"
        let visibility = arguments.count == 3 && arguments[2] == "--visibility"
        guard arguments.count == 2 || grid || visibility || (arguments.count == 3 && ["--file-io", "--settings", "--mac-integration", "--config-reload", "--lifetime", "--split-guards", "--tool-tabs", "--buttons", "--activity", "--context", "--clear", "--shutdown", "--close-recovery", "--terminal-search", "--closing-edits", "--editor-close", "--sidebar", "--resize", "--resize-split", "--links", "--appearance", "--navigation", "--monaco"].contains(arguments[2])) || (arguments.count == 5 && arguments[2] == "--agents") else {
            FileHandle.standardError.write(Data("Usage: Nomoo REPORT [--file-io | --settings | --mac-integration | --config-reload | --lifetime | --split-guards | --tool-tabs | --buttons | --activity | --context | --clear | --shutdown | --close-recovery | --terminal-search | --closing-edits | --editor-close | --links | --appearance | --navigation | --monaco | --sidebar | --resize | --resize-split | --grid | --visibility | --agents CODEX_PATH OPENCODE_PATH]\n".utf8))
            exit(64)
        }
        let report = URL(fileURLWithPath: arguments[1])
        let agentFixture = arguments.count == 5 ? try AgentFixture(codex: arguments[3], opencode: arguments[4]) : nil
        let root: URL
        if grid || visibility || arguments.last == "--clear" {
            let mode = grid ? "grid" : (visibility ? "visibility" : "clear")
            root = FileManager.default.temporaryDirectory.appendingPathComponent("nomoo-\(mode)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        } else if let agentFixture {
            root = agentFixture.root.appendingPathComponent("project", isDirectory: true)
        } else {
            let fixture = report.deletingLastPathComponent().appendingPathComponent("workspace-smoke-fixture", isDirectory: true)
            let child = fixture.appendingPathComponent("child", isDirectory: true)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            // Match the file browser's spelling of existing paths, including /private/tmp.
            root = fixture.standardizedFileURL
            try "NOMOO_TUI_终端\n".write(to: child.appendingPathComponent("nomoo-tui.txt"), atomically: true, encoding: .utf8)
        }
        // Smoke tests own disposable windows. Never offer to reopen one
        // from an earlier test that was interrupted.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        let app = NSApplication.shared
        let delegate = WorkspaceSmoke(root: root, report: report, agentFixture: agentFixture, grid: grid, visibility: visibility)
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

private extension WorkspaceSmoke {
    func checkMacIntegration(_ engine: TerminalEngine, _ notification: Notification) async throws {
        let folder = URL(fileURLWithPath: "/tmp/nomoo-mac-" + UUID().uuidString, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }

        let files = ["two words.txt", "Sam's $HOME & 你好.swift"].map { folder.appendingPathComponent($0) }
        guard let arguments = FinderIntegration.shellArguments(files),
              FinderIntegration.shellArguments([]) == nil,
              FinderIntegration.shellArguments(files + [folder.appendingPathComponent("bad\nname")]) == nil,
              FinderIntegration.shellArguments([URL(string: "https://example.invalid/sample")!]) == nil,
              FinderIntegration.shellArguments([URL(string: "file://remote.example.invalid/tmp/a")!]) == nil
        else { finish(false) }

        let defaults = GeneralPreferences()
        let terminal = try TerminalConfig(directory: folder, migrating: defaults)
        let saved = try SettingsFile(directory: folder, legacy: folder, preferences: defaults, isolated: true)
        let app = NomooApplication(engine: engine, stateFile: folder.appendingPathComponent("state.json"),
            socketOverride: folder.appendingPathComponent("test.sock").path, testMode: true,
            terminalFile: terminal, settingsFile: saved)
        app.applicationDidFinishLaunching(notification)
        defer { app.applicationWillTerminate(notification) }
        guard let host = NSApp.windows.compactMap({ $0.delegate as? WorkspaceWindow }).first,
              let shell = host.activeTerminal, host.window.attachedSheet == nil else { finish(false) }
        await requireKeyWindow(host)
        await waitUntil { shell.foregroundPID != nil }
        let startupPID = shell.foregroundPID
        let output = folder.appendingPathComponent("arguments.txt")
        shell.send("unset HISTFILE; PS1='nomoo % '; print NOMOO_'READY'")
        shell.submit()
        // The first foreground process can be a launcher. Compare the running shell
        // across appearance changes only after it has executed our first command.
        await waitUntil { shell.snapshot()?.contains("NOMOO_READY") == true && shell.foregroundPID != nil }
        let original = shell.foregroundPID
        results.append("foreground_changed_before_ready=\(startupPID != original)")
        shell.send("printf '%s\\n' > \(Self.quoteVisibilityShell(output.path)) ")
        shell.sendLocalText(arguments)
        await waitUntil { shell.snapshot()?.contains("你好.swift") == true }
        guard !manager.fileExists(atPath: output.path) else { finish(false) }
        // A third argument on the same command proves no trailing Return raced this check.
        shell.send(" 'manual-submit'")
        shell.submit()
        let expected = (files.map(\.path) + ["manual-submit", ""]).joined(separator: "\n")
        await waitUntil { (try? String(contentsOf: output, encoding: .utf8)) == expected }
        results.append("finder_drop_quoted_exact_argv_manual_return=true")

        func command(_ id: String) {
            guard let item = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items)
                      .first(where: { $0.identifier?.rawValue == id }),
                  app.validateMenuItem(item), let action = item.action,
                  NSApp.sendAction(action, to: item.target, from: item) else { finish(false) }
        }
        let renderDir = ProcessInfo.processInfo.environment["NOMOO_TEST_RENDER_DIR"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        }
        func capture(_ window: NSWindow, _ name: String) throws {
            guard let renderDir, let view = window.contentView else { return }
            try manager.createDirectory(at: renderDir, withIntermediateDirectories: true)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { finish(false) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { finish(false) }
            try data.write(to: renderDir.appendingPathComponent(name + ".png"), options: .atomic)
        }

        await requireKeyWindow(host)
        command("showSettings")
        await waitUntil { NSApp.keyWindow is AuxiliaryWindow }
        guard let settings = NSApp.keyWindow, let content = settings.contentView,
              let sections = content.subviews.compactMap({ $0 as? NSSegmentedControl }).first,
              let main = host.window.contentView,
              let primary = descendant(WindowGlass.self, main),
              let auxiliary = descendant(WindowGlass.self, content) else { finish(false) }
        try capture(settings, "settings-general")
        sections.selectedSegment = 1
        guard sections.sendAction(sections.action, to: sections.target) else { finish(false) }
        settings.layoutIfNeeded()
        func colorControl(_ view: NSView) -> NSPopUpButton? {
            if view.identifier?.rawValue == "colorMode" { return view as? NSPopUpButton }
            for child in view.subviews {
                if let found = colorControl(child) { return found }
            }
            return nil
        }
        guard let color = colorControl(content), !color.isHiddenOrHasHiddenAncestor else { finish(false) }
        for mode in [GlassPreferences.ColorMode.light, .dark] {
            guard let index = GlassPreferences.ColorMode.allCases.firstIndex(of: mode) else { finish(false) }
            color.selectItem(at: index)
            guard color.sendAction(color.action, to: color.target) else { finish(false) }
            let display = WindowGlass.display
            guard display.light == (mode == .light), engine.configError == nil,
                  host.window.appearance?.name == display.appearance?.name,
                  settings.appearance?.name == display.appearance?.name,
                  shell.foregroundPID == original, host.activeTerminal === shell else {
                results.append("mode=\(mode) light=\(display.light) main=\(host.window.appearance?.name.rawValue ?? "-") settings=\(settings.appearance?.name.rawValue ?? "-") same_pid=\(shell.foregroundPID == original) same_terminal=\(host.activeTerminal === shell)")
                results.append("ghostty_error=\(engine.configError ?? "none")"); finish(false)
            }
            try capture(host.window, "workspace-" + mode.rawValue)
            try capture(settings, "settings-" + mode.rawValue)
        }
        results.append("settings_light_dark_live_session=true")

        // Exercise both fallbacks without changing system accessibility preferences.
        guard let image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)?
                  .cgImage(forProposedRect: nil, context: nil, hints: nil) else { finish(false) }
        host.setBackgroundImage(image)
        for (light, contrast, reduced) in [(true, false, false), (true, true, false), (false, false, true)] {
            WindowGlass.display = .init(light: light, contrast: contrast, reduced: reduced)
            WindowGlass.sync(image: image, opacity: 42, transparency: 55, windowBlur: 12, blur: 3, tint: .systemBlue)
            host.previewGlass(opacity: 42, transparency: 55, windowBlur: 12, blur: 3, tint: .systemBlue)
            let opaque = contrast || reduced
            let radius: Int32 = opaque ? 0 : 12
            guard WindowGlass.display.radius(12) == radius,
                  host.appliedWindowBlur == radius || host.appliedWindowBlur == nil else { finish(false) }
            for glass in [primary, auxiliary] {
                guard let base = glass.subviews.first(where: {
                    $0 !== glass.wallpaper && $0 !== glass.tint && $0 !== glass.fallbackBlur
                }), glass.window?.appearance?.name == WindowGlass.display.appearance?.name,
                   abs(base.alphaValue - (opaque ? 1 : 0.45)) < 0.001,
                   abs(glass.wallpaper.alphaValue - (opaque ? 0 : 0.42)) < 0.001,
                   glass.tint.alphaValue == (opaque ? 0 : 1),
                   glass.wallpaper.contentFilters.isEmpty == opaque,
                   !opaque || glass.fallbackBlur.isHidden else { finish(false) }
            }
        }
        results.append("main_and_auxiliary_accessibility_glass=true")
        host.setBackgroundImage(nil)
        guard color.sendAction(color.action, to: color.target) else { finish(false) }
        command("closeFocusedItem")
        await requireKeyWindow(host)
        for page in ["about", "userGuide"] {
            command(page)
            await waitUntil { NSApp.keyWindow is ApplicationHelp }
            guard let panel = NSApp.keyWindow, panel.appearance?.name == WindowGlass.display.appearance?.name else { finish(false) }
            try capture(panel, page)
            if page == "userGuide" {
                guard let help = panel as? ApplicationHelp, let content = panel.contentView,
                      let text = descendant(NSTextView.self, content) else { finish(false) }
                func externalOption(_ view: NSView) -> NSButton? {
                    if let button = view as? NSButton,
                       button.title == localized("Open files externally on ⌘ Click (⇧⌘ Click opens inline)") { return button }
                    for child in view.subviews {
                        if let match = externalOption(child) { return match }
                    }
                    return nil
                }
                guard let settingsView = settings.contentView, let option = externalOption(settingsView) else { finish(false) }
                let initial = text.string
                option.performClick(nil)
                guard host.general.useExternal, text.string != initial else { finish(false) }
                option.performClick(nil)
                guard !host.general.useExternal, text.string == initial else { finish(false) }
                let previous = AppLanguage.current
                defer { AppLanguage.current = previous }
                for language in [AppLanguage.english, .chinese] {
                    AppLanguage.current = language
                    help.refresh(useExternal: host.general.useExternal)
                    help.layoutIfNeeded()
                    guard text.string.contains(language == .english ? "Local privacy" : "本机隐私"),
                          text.string.contains("nomoo help notify"),
                          let key = NomooShortcuts.current["showSettings"],
                          text.string.contains(NomooShortcuts.display(key)),
                          text.string.contains(localized("Close and restore"))
                    else { finish(false) }
                    text.scrollRangeToVisible(NSRange(location: text.string.utf16.count, length: 0))
                    guard text.visibleRect.maxY >= text.bounds.maxY - 2,
                          text.visibleRect.width > 0, text.visibleRect.height > 0 else { finish(false) }
                    try capture(panel, "guide-end-" + language.rawValue)
                }
            }
            command("closeFocusedItem")
            await waitUntil { NSApp.keyWindow === host.window }
        }
        results.append("about_and_user_guide_focus=true")
        let start = host.state.workspaces.count
        app.application(NSApp, open: [folder, folder])
        guard host.state.workspaces.count == start + 1,
              host.state.workspaces.last?.rootDirectory == folder.standardizedFileURL else { finish(false) }
        for ext in ["md", "html", "swift"] {
            let file = folder.appendingPathComponent("readable." + ext)
            let text = ext == "html" ? "<body style='color:#111;background:white'><p>Text</p></body>" : "Text"
            try text.write(to: file, atomically: true, encoding: .utf8)
            app.application(NSApp, open: [file])
            let target = host.focusedPaneID
            app.application(NSApp, open: [file])
            guard target == host.focusedPaneID else { finish(false) }
            await waitUntil {
                guard let document = host.focusedDocument, document.fileURL == file else { return false }
                return ext == "swift" ? document.codeView != nil : document.ready
            }
            guard let doc = host.focusedDocument, let web = doc.web ?? doc.codeView else { finish(false) }
            for light in [true, false] {
                WindowGlass.display = .init(light: light)
                host.previewGlass(opacity: 0, transparency: 30, windowBlur: 12, blur: 0)
                let script = ext == "swift"
                    ? "!!document.querySelector('.monaco-editor." + (light ? "vs" : "vs-dark") + "')"
                    : "parseInt(getComputedStyle(document.querySelector('p')).color.split('(')[1]) " + (light ? "< 120" : "> 150")
                var matched = false
                for _ in 0..<60 {
                    if (try? await web.evaluateJavaScript(script)) as? Bool == true { matched = true; break }
                    try await Task.sleep(nanoseconds: 30_000_000)
                }
                guard matched else {
                    let current = try? await web.evaluateJavaScript("String(matchMedia('(prefers-color-scheme:light)').matches)+' '+getComputedStyle(document.body).color+' '+document.querySelector('.monaco-editor')?.className")
                    results.append("scheme_failure=\(ext) light=\(light) state=\(String(describing: current))")
                    finish(false)
                }
            }
            results.append("finder_reuse_and_light_dark_\(ext)=true")
        }
        await requireKeyWindow(host)
        command("newWindow")
        guard let other = NSApp.windows.compactMap({ $0.delegate as? WorkspaceWindow }).first(where: { $0 !== host }),
              let menu = NSApp.windowsMenu else { finish(false) }
        await requireKeyWindow(other)
        menu.update()
        guard host.window.frame.origin != other.window.frame.origin,
              let minimize = menu.items.first(where: { $0.identifier?.rawValue == "minimize" }),
              let action = minimize.action, NSApp.sendAction(action, to: minimize.target, from: minimize) else { finish(false) }
        await waitUntil { other.window.isMiniaturized }
        other.window.deminiaturize(nil)
        await waitUntil { !other.window.isMiniaturized && other.window.isVisible }
        await requireKeyWindow(other)
        results.append("window_cascade_minimize_restore=true")
    }
}

private extension WorkspaceSmoke {
    struct VisibilityPane {
        let id: UUID
        let terminal: TerminalView
        let pid: pid_t
        let surface: ghostty_surface_t
    }

    enum VisibilityStage: Int, CaseIterable {
        case visible = 1, minimized, restored, appHidden, appRestored

        var shown: Bool { self != .minimized && self != .appHidden }
        var reply: String { "\u{1b}[?999;\(shown ? 1 : 2)n" }
        var marker: String { "NOMOO_VISIBILITY \(rawValue) \(shown ? "visible" : "hidden")" }
        var background: String { "NOMOO_VISIBILITY_BACKGROUND \(rawValue)" }
    }

    func startVisibility(in controller: WorkspaceWindow, terminal left: TerminalView) {
        let leftID = controller.focusedPaneID
        guard let rightID = controller.split(.sideBySide), let right = controller.activeTerminal, right !== left else {
            finish(false)
        }
        terminalUnderTest = right
        let window = controller.window
        wait(for: {
            window.isKeyWindow && window.occlusionState.contains(.visible) &&
                self.visibilityLine(VisibilityStage.visible.marker, in: left) &&
                self.visibilityLine(VisibilityStage.visible.marker, in: right)
        }) {
            guard let leftPID = left.foregroundPID, let rightPID = right.foregroundPID, leftPID != rightPID,
                  let leftSurface = left.surface, let rightSurface = right.surface,
                  let screen = window.screen,
                  let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { self.finish(false) }
            let panes = [VisibilityPane(id: leftID, terminal: left, pid: leftPID, surface: leftSurface),
                         VisibilityPane(id: rightID, terminal: right, pid: rightPID, surface: rightSurface)]
            self.results.append("display_id=\(display.uint32Value)")
            self.results.append("window_backing_scale=\(window.backingScaleFactor)")
            self.results.append("workspace_id=\(controller.state.selectedWorkspace)")
            for pane in panes {
                self.results.append("pane_\(pane.id)_pty_pid=\(pane.pid)")
            }
            self.checkVisibility(.visible, in: controller, panes: panes, display: display.uint32Value)
        }
    }

    func checkVisibility(_ stage: VisibilityStage, in controller: WorkspaceWindow,
                         panes: [VisibilityPane], display: UInt32) {
        let window = controller.window
        results.append("attempted_visibility_stage=\(stage)")
        wait(for: {
            CGDisplayIsAsleep(display) == 0 &&
                window.occlusionState.contains(.visible) == stage.shown &&
                window.isMiniaturized == (stage == .minimized) &&
                NSApp.isHidden == (stage == .appHidden) &&
                (!stage.shown || window.isKeyWindow) &&
                panes.allSatisfy { pane in
                    self.visibilityLine(stage.marker, in: pane.terminal) &&
                        (stage.shown || self.visibilityLine(stage.background, in: pane.terminal))
                }
        }) {
            guard let right = panes.last, controller.focusedPaneID == right.id,
                  controller.activeTerminal === right.terminal,
                  (!stage.shown || window.firstResponder === right.terminal),
                  panes.allSatisfy({ controller.containsPane($0.id) && $0.terminal.surface == $0.surface
                      && $0.terminal.foregroundPID == $0.pid })
            else { self.finish(false) }
            self.results.append("visibility_stage=\(stage) window_visible=\(stage.shown) miniaturized=\(window.isMiniaturized) app_hidden=\(NSApp.isHidden) pty_reports=2")
            if !stage.shown { self.results.append("background_output_\(stage)=2") }
            switch stage {
            case .visible:
                window.miniaturize(nil)
            case .minimized:
                window.deminiaturize(nil)
                window.makeKeyAndOrderFront(nil)
            case .restored:
                NSApp.hide(nil)
            case .appHidden:
                NSApp.unhide(nil)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            case .appRestored:
                self.checkVisibilityInput(in: controller, panes: panes, target: right)
                return
            }
            guard let next = VisibilityStage(rawValue: stage.rawValue + 1) else { self.finish(false) }
            self.checkVisibility(next, in: controller, panes: panes, display: display)
        }
    }

    func checkVisibilityInput(in controller: WorkspaceWindow, panes: [VisibilityPane], target: VisibilityPane) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: controller.window.windowNumber, context: nil,
                                               characters: "x", charactersIgnoringModifiers: "x",
                                               isARepeat: false, keyCode: 7) else { finish(false) }
            controller.window.sendEvent(event)
        }
        wait(for: { self.visibilityLine("NOMOO_VISIBILITY_INPUT x", in: target.terminal) }) {
            guard panes.dropLast().allSatisfy({ !self.visibilityLine("NOMOO_VISIBILITY_INPUT x", in: $0.terminal) })
            else { self.finish(false) }
            self.results.append("restored_input_returned_to_original_right_split=true")
            controller.dispose()
            self.wait(for: { panes.allSatisfy { kill($0.pid, 0) == -1 && errno == ESRCH } }) {
                self.results.append("exited_pty_children=\(panes.count)")
                self.finish(true)
            }
        }
    }

    func visibilityLine(_ marker: String, in terminal: TerminalView) -> Bool {
        terminal.snapshot()?.split(separator: "\n").contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == marker
        } == true
    }

    static func quoteVisibilityShell(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func runVisibilityPTY() -> Never {
        var config = termios()
        guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1,
              tcgetattr(STDIN_FILENO, &config) == 0 else { exit(2) }
        cfmakeraw(&config)
        guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &config) == 0 else { exit(2) }
        func send(_ text: String) throws { try FileHandle.standardOutput.write(contentsOf: Data(text.utf8)) }
        func receive(_ size: Int) -> String {
            var buffer: [UInt8] = []
            while buffer.count < size {
                var byte: UInt8 = 0
                let result = read(STDIN_FILENO, &byte, 1)
                if result == -1, errno == EINTR { continue }
                guard result == 1 else { break }
                buffer.append(byte)
            }
            return String(decoding: buffer, as: UTF8.self)
        }
        do {
            // Pinned Ghostty implements these unsolicited visibility reports
            // when DEC mode 2033 is enabled by the actual terminal child.
            try send("\u{1b}[?2033h")
            for stage in VisibilityStage.allCases {
                var reply = receive(stage.reply.utf8.count)
                // Window-server activation may lag the first PTY's startup.
                if stage == .visible, reply == VisibilityStage.minimized.reply {
                    reply = receive(stage.reply.utf8.count)
                }
                guard reply == stage.reply else {
                    try send("\r\nNOMOO_VISIBILITY_UNEXPECTED \(stage.rawValue) \(reply.debugDescription)\r\n")
                    exit(1)
                }
                try send("\r\n\(stage.marker)\r\n")
                if !stage.shown {
                    usleep(100_000)
                    try send("\r\n\(stage.background)\r\n")
                }
            }
            if receive(1) == "x" {
                try send("\r\nNOMOO_VISIBILITY_INPUT x\r\n")
                _ = receive(1)
            }
        } catch {
            exit(2)
        }
        exit(0)
    }
}

private enum Agent: String {
    case codex, opencode

    var prompt: String {
        switch self {
        case .codex: "Ask Codex"
        case .opencode: "Ask anything"
        }
    }

    var panel: String {
        switch self {
        case .codex: "Session status"
        case .opencode: "Search commands"
        }
    }

    var versionPrefix: String {
        switch self {
        case .codex: "codex-cli "
        case .opencode: "opencode v"
        }
    }
}

private struct AgentFixture {
    let root: URL
    private let codex: String
    private let opencode: String

    init(codex: String, opencode: String) throws {
        guard [codex, opencode].allSatisfy({ $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) })
        else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Provide absolute Agent executable paths."])
        }
        self.codex = codex
        self.opencode = opencode
        root = URL(fileURLWithPath: "/private/tmp/nomoo-agents-\(UUID().uuidString.prefix(12))", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            for name in ["codex", "config", "data", "state", "cache", "tmp", "project"] {
                try files.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false)
            }
            try """
            cli_auth_credentials_store = "file"
            check_for_update_on_startup = false
            model = "gpt-5.2"
            model_provider = "nomoo_offline"
            [model_providers.nomoo_offline]
            name = "Nomoo offline fixture"
            base_url = "http://127.0.0.1:1/v1"
            requires_openai_auth = false
            wire_api = "responses"
            """.write(to: root.appendingPathComponent("codex/config.toml"), atomically: true, encoding: .utf8)
            // OpenCode's private server binds an ephemeral loopback port.
            try """
            (version 1)
            (allow default)
            (deny file-read* (subpath (param "operator-home")))
            (deny file-write*)
            (allow file-write* (subpath (param "fixture")) (literal "/dev/null") (regex #"^/dev/tty"))
            (deny network*)
            (allow network-bind (local ip "localhost:*"))
            (allow network-inbound (local ip "localhost:*"))
            (allow network-outbound (remote ip "localhost:*"))
            (allow network-bind (local unix-socket (subpath (param "fixture"))))
            (allow network-outbound (remote unix-socket (subpath (param "fixture"))))
            """.write(to: root.appendingPathComponent("offline.sb"), atomically: true, encoding: .utf8)
            for agent in [Agent.codex, .opencode] {
                let wrapper = root.appendingPathComponent("\(agent.rawValue)-tui.sh")
                try launcher(for: agent).write(to: wrapper, atomically: true, encoding: .utf8)
            }
        } catch {
            try? files.removeItem(at: root)
            throw error
        }
    }

    func command(for agent: Agent) -> String {
        "/bin/sh \(Self.quote(root.appendingPathComponent("\(agent.rawValue)-tui.sh").path))"
    }

    private func launcher(for agent: Agent) -> String {
        let scope = [
            "/usr/bin/env", "-i", "LANG=en_US.UTF-8", "COLORTERM=truecolor", "TERM=xterm-256color",
            "PATH=/opt/homebrew/bin:/usr/bin:/bin", "TERM_PROGRAM=Nomoo",
            "TMPDIR=\(root.path)/tmp", "CODEX_HOME=\(root.path)/codex",
            "XDG_CONFIG_HOME=\(root.path)/config", "XDG_DATA_HOME=\(root.path)/data",
            "XDG_STATE_HOME=\(root.path)/state", "XDG_CACHE_HOME=\(root.path)/cache",
            "OPENCODE_DISABLE_AUTOUPDATE=1", "OPENCODE_DISABLE_DEFAULT_PLUGINS=1",
            "OPENCODE_DISABLE_CLAUDE_CODE=1", "OPENCODE_DISABLE_MODELS_FETCH=1",
            "/usr/bin/sandbox-exec", "-D", "operator-home=\(FileManager.default.homeDirectoryForCurrentUser.path)",
            "-D", "fixture=\(root.path)", "-f", "\(root.path)/offline.sb"
        ]
        let executable = agent == .codex ? codex : opencode
        let options = agent == .codex ? ["--no-daemon", "-a", "never", "-s", "read-only"] : ["--standalone"]
        let prefix = (scope + [executable]).map(Self.quote).joined(separator: " ")
        let arguments = options.map(Self.quote).joined(separator: " ")
        // Wait for both a real TUI action and the process's successful exit to pass.
        return """
        \(prefix) --version && \(prefix) \(arguments)
        printf '\\nNOMOO_AGENT_\(agent.rawValue)_EXIT=%s\\n' "$?"
        """
    }

    private static func quote(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
