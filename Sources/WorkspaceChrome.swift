import AppKit

final class NavigationWindow: NSWindow {
    var shortcut: ((NSEvent) -> Bool)?
    private var gesture = ShiftGesture()
    override func resignKey() {
        gesture = ShiftGesture()
        super.resignKey()
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        gesture = ShiftGesture()
        if event.type == .keyDown, shortcut?(event) == true { return true }
        return super.performKeyEquivalent(with:event)
    }
    var modifiers: ((NSEvent.ModifierFlags) -> Void)?
    var navigate: ((NSEvent) -> Bool)?
    var toolClicked: ((NSView, NSEvent) -> Bool)?

    private weak var hovered: ReferenceHover?

    func endHover() {
        hovered?.clearReferenceHover()
        hovered = nil
    }

    override func sendEvent(_ event: NSEvent) {
        // Quick Look handles clicks in private child views. Focus the owning
        // split before AppKit dispatches the click to a child control.
        if event.type == .leftMouseDown, attachedSheet == nil, NSApp.modalWindow == nil, let root = contentView {
            var hit = root.hitTest(root.convert(event.locationInWindow, from: nil))
            while let view = hit {
                if view is ActivityView || view is FilesTabView {
                    if toolClicked?(view, event) == true { return }
                    break
                }
                if let preview = view as? FilePreview {
                    if (firstResponder as? NSView)?.isDescendant(of: preview) != true {
                        makeFirstResponder(preview)
                    }
                    break
                }
                hit = view.superview
            }
        }
        if [.flagsChanged,.keyDown,.leftMouseDown,.rightMouseDown,.scrollWheel].contains(event.type),
           gesture.handle(event) { _ = shortcut?(event) }
        if event.type == .flagsChanged { modifiers?(event.modifierFlags) }
        if event.type == .keyDown, attachedSheet == nil, NSApp.modalWindow == nil,
           navigate?(event) == true { return }
        super.sendEvent(event)
        switch event.type {
        case .flagsChanged, .mouseMoved, .cursorUpdate:
            guard event.modifierFlags.contains(.command), isKeyWindow, attachedSheet == nil,
                  let root = contentView else { endHover(); return }
            let point = event.type == .flagsChanged ? mouseLocationOutsideOfEventStream : event.locationInWindow
            guard let view = root.hitTest(root.convert(point, from: nil)) as? NSView & ReferenceHover else {
                endHover()
                return
            }
            if hovered !== view { endHover(); hovered = view }
            view.hoverReference(at: view.convert(point, from: nil))
        case .leftMouseDown, .leftMouseDragged, .scrollWheel, .keyDown:
            endHover()
        default: break
        }
    }
}

// AppKit can synthesize enter events while restoring and laying out a window.
// Only motion within the final visible bounds should reveal actions.
private extension NSView {
    var pointerInside: Bool {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    func containsPointer(_ event: NSEvent) -> Bool {
        guard let window, event.window === window, !isHiddenOrHasHiddenAncestor else { return false }
        return visibleRect.contains(convert(event.locationInWindow, from: nil))
    }
}

@MainActor
private final class HoverFade {
    private var target: Bool?
    private var generation = 0

    func set(_ visible: Bool, views: [NSView], animated: Bool = true) {
        guard !views.isEmpty else { return }
        guard !animated || target != visible || views.contains(where: { visible && $0.isHidden }) else { return }
        let animate = animated && target != nil && views.first?.window != nil &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        target = visible
        generation &+= 1
        let current = generation
        if !animate {
            for view in views {
                view.alphaValue = visible ? 1 : 0
                view.isHidden = !visible
            }
            return
        }
        if visible {
            for view in views { view.isHidden = false }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = visible ? 0.09 : 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for view in views { view.animator().alphaValue = visible ? 1 : 0 }
        } completionHandler: { [weak self] in
            // A quick re-entry may already have reversed this fade.
            guard !visible else { return }
            Task { @MainActor [weak self] in
                guard self?.generation == current else { return }
                for view in views {
                    view.isHidden = true
                    view.superview?.needsLayout = true
                }
            }
        }
    }
}

// Paint each group once in table coordinates so row spacing and scrolling
// never break up the background or round the corners of individual rows.
final class SidebarTable: NSTableView {
    var willClick: ((Int, Int) -> Void)?
    var doubleClickBlank: (() -> Void)?
    var actionsForRow: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        actionsForRow?(row(at:convert(event.locationInWindow,from:nil)))
    }

    // AppKit can deliver the press straight to the control without selecting
    // its row first. This also keeps native tracking and drag-out cancellation.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let button = responder as? NSButton, let event, event.type == .leftMouseDown {
            let index = row(at: convert(event.locationInWindow, from: nil))
            if index >= 0, let cell = view(atColumn: 0, row: index, makeIfNecessary: false) as? SidebarCell,
               button === cell.disclosure || button === cell.regularTabsButton { return true }
        }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isBelowRows(point) {
            if event.clickCount == 2 { doubleClickBlank?() }
            return
        }
        let index = row(at: point)
        willClick?(index, event.clickCount)
        super.mouseDown(with: event)
    }

    private(set) var workspaceRows: Range<Int>?
    private(set) var deskRows: Range<Int>?

    static let deskInset: CGFloat = 26
    static let deskGap: CGFloat = 5
    static let tabInset = deskInset + 13
    static let tabHeight: CGFloat = 22

    func highlight(workspace: Range<Int>?, desk: Range<Int>?) {
        guard workspaceRows != workspace || deskRows != desk else { return }
        workspaceRows = workspace
        deskRows = desk
        needsDisplay = true
    }

    var showNewDeskDrop = false {
        didSet { if oldValue != showNewDeskDrop { needsDisplay = true } }
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        showNewDeskDrop = false
        super.draggingExited(sender)
    }

    func isBelowRows(_ point: NSPoint) -> Bool {
        numberOfRows > 0 && visibleRect.contains(point) && point.y >= rect(ofRow: numberOfRows - 1).maxY
    }

    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
        if showNewDeskDrop, numberOfRows > 0 {
            let top = rect(ofRow: numberOfRows - 1).maxY + Self.deskGap
            let box = NSRect(x: 10, y: top, width: bounds.width - 20, height: 30)
            NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
            let label = "+  " + localized("New Desk")
            label.draw(at: NSPoint(x: Self.deskInset, y: top + 7),
                       withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                        .foregroundColor: NSColor.labelColor])
        }
        guard let group = deskRows, let last = group.last, last < numberOfRows else { return }
        let header = rect(ofRow: group.lowerBound)
        let cell = frameOfCell(atColumn: 0, row: group.lowerBound)
        let firstDesk = workspaceRows?.lowerBound == group.lowerBound - 1
        let top = header.minY + (firstDesk ? 0 : Self.deskGap)
        let highlight = NSRect(x: cell.minX, y: top + 1, width: cell.width,
                               height: rect(ofRow: last).maxY - top - 2)
        guard clipRect.intersects(highlight) else { return }
        NSColor.labelColor.withAlphaComponent(0.065).setFill()
        NSBezierPath(roundedRect: highlight, xRadius: 6, yRadius: 6).fill()
    }
}

struct StatusAppearance {
    let key: String
    let symbol: String
    let color: NSColor
    var label: String { localized(key.capitalized) }

    static let presets: [Self] = [
        .init(key:"running", symbol:"waveform", color:.systemTeal),
        .init(key:"waiting", symbol:"hourglass", color:.systemOrange),
        .init(key:"done", symbol:"checkmark", color:.systemGreen),
        .init(key:"failed", symbol:"bolt.slash", color:.systemRed),
        .init(key:"warning", symbol:"exclamationmark.triangle", color:.systemYellow),
        .init(key:"idle", symbol:"moon", color:.secondaryLabelColor)
    ]
}

class SidebarCell: NSTableCellView {
    enum State { case unselected, selected, active }
    weak var tabCloseButton: NSButton?
    weak var tabRenameButton: NSButton?
    private var statusHelp = ""
    private(set) var indicatorHelp: String?
    weak var focusMarker: NSBox?
    weak var disclosure: NSButton?
    weak var regularTabsButton: NSButton?
    private(set) var inlineTabID: UUID?
    weak var singleTabTitle: NSTextField?
    weak var singleTabStatusButton: NSButton?
    weak var moreButton: NSButton?
    weak var shortcutStack: NSStackView?
    private(set) var shortcutHint: NSTextField?
    var fullActionsWidth: CGFloat = 0
    weak var statusIcon: NSButton?
    private(set) var statusBadge: NSButton?
    private(set) var unreadDot: NSImageView?

    private static func configureStatus(_ badge: NSButton, preset: StatusAppearance?, name: String) {
        badge.title = ""
        badge.imagePosition = .imageOnly
        badge.isBordered = false
        badge.controlSize = .small
        badge.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        badge.image = NSImage(systemSymbolName: preset?.symbol ?? "tag", accessibilityDescription: name)
        badge.contentTintColor = preset?.color ?? .systemPurple
    }

    // Sidebar tabs share one leading button for content type and status.
    // Workspace and Desk rows keep a distinct trailing status button.
    var sidebarTabKind: String?

    func configureIndicators(status:String?, unread:Bool, title:String, actionButton:NSButton) {
        var help = [title]
        if let status, !status.isEmpty {
            let key = status.lowercased()
            let preset = StatusAppearance.presets.first { $0.key == key }
            let name = preset?.label ?? status
            let text = localized("Status") + " · " + name
            help.append(text)
            let badge = sidebarTabKind == nil ? (statusBadge ?? NSButton()) : actionButton
            let hint = text + " · " + localized("Edit Status")
            if statusBadge == nil || statusHelp != hint {
                Self.configureStatus(badge, preset: preset, name: name)
            }
            if badge !== actionButton {
                badge.identifier = actionButton.identifier
                badge.target = actionButton.target
                badge.action = actionButton.action
                badge.toolTip = text
            }
            badge.setAccessibilityLabel([sidebarTabKind, text].compactMap { $0 }.joined(separator:" · "))
            badge.setAccessibilityHelp(localized("Edit Status"))
            actionButton.toolTip = hint
            statusBadge = badge
        } else {
            actionButton.toolTip = localized("Edit Status")
            if let kind = sidebarTabKind, statusBadge === actionButton {
                actionButton.image = NSImage(systemSymbolName: Self.symbol(for: kind), accessibilityDescription: kind)
                actionButton.setAccessibilityLabel(kind + " · " + localized("Edit Status"))
            } else {
                statusBadge?.removeFromSuperview()
            }
            statusBadge = nil
        }
        if unread {
            let name = localized("Unread")
            help.append(name)
            if unreadDot == nil {
                let dot = NSImageView()
                dot.image = NSImage(systemSymbolName:"circle.fill",accessibilityDescription:name)
                dot.symbolConfiguration = .init(pointSize:5,weight:.regular)
                dot.contentTintColor = .controlAccentColor
                dot.imageScaling = .scaleProportionallyUpOrDown
                unreadDot = dot
            }
            unreadDot?.toolTip = name
            unreadDot?.setAccessibilityLabel(name)
        } else {
            unreadDot?.removeFromSuperview()
            unreadDot = nil
        }
        statusHelp = actionButton.toolTip ?? localized("Edit Status")
        indicatorHelp = help.joined(separator:"  ·  ")
        toolTip = indicatorHelp
        textField?.toolTip = toolTip
        textField?.setAccessibilityHelp(indicatorHelp)
    }

    func appendSingleTab(id: UUID, title: String, fullTitle: String, status: String?, to stack: NSStackView) {
        guard let primary = textField, let icon = statusIcon else { return }
        inlineTabID = id
        var help = localized("Tab") + " · " + fullTitle
        stack.setCustomSpacing(8, after: statusBadge ?? primary)
        if let status, !status.isEmpty {
            let key = status.lowercased()
            let preset = StatusAppearance.presets.first { $0.key == key }
            let name = preset?.label ?? status
            let badge = NSButton()
            Self.configureStatus(badge, preset: preset, name: name)
            badge.identifier = .init(id.uuidString)
            badge.target = icon.target
            badge.action = icon.action
            badge.setAccessibilityLabel(localized("Tab") + " · " + name + " · " + localized("Edit Status"))
            stack.addArrangedSubview(badge)
            badge.widthAnchor.constraint(equalToConstant: 15).isActive = true
            singleTabStatusButton = badge
            help += " · " + name
        }
        // Automatic Desk titles can be the Tab caption itself. Keep both status
        // targets, but let the shared caption use the whole available width.
        guard title != primary.stringValue else {
            indicatorHelp = [indicatorHelp, help].compactMap { $0 }.joined(separator: "  ·  ")
            primary.setAccessibilityHelp(indicatorHelp)
            return
        }
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.init(180), for: .horizontal)
        label.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        // Keep a legible part of both names even when a long Desk name competes for space.
        let reserve = label.widthAnchor.constraint(greaterThanOrEqualTo: primary.widthAnchor, multiplier: 0.75)
        reserve.priority = .defaultHigh
        label.toolTip = help
        label.setAccessibilityLabel(help)
        stack.addArrangedSubview(label)
        reserve.isActive = true
        singleTabTitle = label
    }

    static func symbol(for kind: String) -> String {
        if kind == "files" { return "folder" }
        if kind == "activity" { return "bell" }
        return kind == "terminal" ? "terminal" : kind == "markdown" ? "doc.richtext" : "doc.text"
    }

    func styleTab(_ value: State, size: CGFloat = 12) {
        state = value
        if let tabCloseButton {
            let title = localized("Close")
            let tip = value == .active ? NomooShortcuts.tooltip(title, "closeFocusedItem") : title
            if tabCloseButton.toolTip != tip { tabCloseButton.toolTip = tip }
            let rename = localized("Rename")
            tabRenameButton?.toolTip = value == .active ? NomooShortcuts.tooltip(rename, "renameTab") : rename
            statusIcon?.toolTip = value == .active ? NomooShortcuts.tooltip(statusHelp, "tabStatus") : statusHelp
        }
        focusMarker?.isHidden = value != .active
        singleTabTitle?.alphaValue = value == .unselected ? 0.76 : 0.88
        let compact = sidebarTabKind != nil
        let emphasized = !compact && value != .unselected
        let color: NSColor = emphasized || value == .active ? .labelColor : .secondaryLabelColor
        let weight: NSFont.Weight = emphasized ? .bold : .regular
        let size: CGFloat = compact ? 11 : size
        textField?.font = .systemFont(ofSize: size, weight: weight)
        textField?.textColor = color
        let configuration = NSImage.SymbolConfiguration(pointSize: size - 1, weight: weight)
        disclosure?.symbolConfiguration = .init(pointSize: 10, weight: weight)
        disclosure?.contentTintColor = color
        if statusIcon !== statusBadge {
            statusIcon?.symbolConfiguration = configuration
            statusIcon?.contentTintColor = color
        }
        imageView?.symbolConfiguration = configuration
        imageView?.contentTintColor = color
    }

    var state = State.unselected {
        didSet { if state != oldValue { needsDisplay = true } }
    }

    private let fade = HoverFade()
    var actions: [NSButton] = [] {
        didSet { setHovered(false) }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeInActiveApp],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !pointerInside { setHovered(false) }
    }

    override func mouseMoved(with event: NSEvent) {
        if containsPointer(event) { setHovered(true) }
    }

    override func viewDidHide() {
        super.viewDidHide()
        setHovered(false)
    }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    override func prepareForReuse() {
        super.prepareForReuse()
        // A fading close button must never carry over to a different tab.
        fade.set(false, views: actions, animated: false)
    }

    // In a narrow Desk row the disclosure and count must stay reachable.
    override func setFrameSize(_ newSize: NSSize) {
        let wasNarrow = bounds.width < fullActionsWidth
        super.setFrameSize(newSize)
        guard let moreButton, wasNarrow != (bounds.width < fullActionsWidth) else { return }
        fade.set(false, views: actions + [moreButton], animated: false)
        if pointerInside { setHovered(true) }
    }

    // Use the empty disclosure gutter for ⌘1…9 so pressing Command does not
    // move titles or unread dots. Wider custom bindings use the trailing edge.
    func setShortcutHint(_ value: String?, workspace: Bool) {
        guard let value, let stack = shortcutStack else {
            guard let shortcutHint, !shortcutHint.isHidden else { return }
            shortcutHint.isHidden = true
            if pointerInside { setHovered(true) }
            return
        }
        var buttons = actions
        if let moreButton { buttons.append(moreButton) }
        fade.set(false, views: buttons, animated: false)
        if let shortcutHint, shortcutHint.stringValue == value {
            shortcutHint.isHidden = false
            return
        }
        shortcutHint?.removeFromSuperview()
        let label = NSTextField(labelWithString: value)
        label.identifier = .init("sidebarShortcutHint")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        label.textColor = .systemBlue
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        if !workspace && label.intrinsicContentSize.width <= SidebarTable.deskInset - 4 {
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: leadingAnchor, constant: SidebarTable.deskInset / 2),
                label.centerYAnchor.constraint(equalTo: stack.centerYAnchor)
            ])
        } else {
            stack.addArrangedSubview(label)
        }
        shortcutHint = label
    }

    func setHovered(_ hovered: Bool) {
        guard shortcutHint?.isHidden != false else { return }
        if let moreButton, bounds.width < fullActionsWidth {
            fade.set(hovered, views: [disclosure, moreButton].compactMap { $0 })
        } else {
            fade.set(hovered, views: actions)
        }
    }
}

// Track the full row, including the gap between the last tab and the buttons.
// Hit testing stays with the underlying tabs, controls and draggable title bar.
final class HeaderHoverArea: NSView {
    private let fade = HoverFade()
    var controls: [NSView] = [] {
        didSet {
            // A pane can switch controls while their hover animation is in flight.
            fade.set(false, views: oldValue + controls, animated: false)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeInActiveApp],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func mouseMoved(with event: NSEvent) {
        if containsPointer(event) { show(true) }
    }
    override func viewDidHide() {
        super.viewDidHide()
        show(false)
    }
    override func mouseExited(with event: NSEvent) { show(false) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !pointerInside { show(false) }
    }

    private func show(_ visible: Bool) {
        let hidden = !visible || isHiddenOrHasHiddenAncestor
        fade.set(!hidden, views: controls)
    }
}

final class WindowDragArea: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        if event.clickCount == 2 {
            window.performZoom(nil)
        } else {
            window.isMovable = true
            defer { window.isMovable = false }
            window.performDrag(with: event)
        }
    }
}

extension NSWindow {
    // Both the single Tab strip and top split panes share this title-bar space.
    var tabHeaderLeadingInset: CGFloat {
        if styleMask.contains(.fullScreen) { return 0 }
        guard let zoom = standardWindowButton(.zoomButton), zoom.window === self else { return 76 }
        return max(76, ceil(zoom.convert(zoom.bounds, to: nil).maxX) + 4)
    }
}

final class WorkspaceContentView: NSView {
    var draggingTab = false
    let settings = NSButton()
    let history = NSButton()
    let activity = NSButton(title:"", target:nil, action:nil)
    private let activityKey = ShortcutHint()
    private var footerKeys: [String?] = [nil, nil, nil]

    func showFooterKeys(settings: String?, history: String?, activity: String?) {
        let next = [settings, history, activity]
        guard footerKeys != next else { return }
        footerKeys = next
        activityKey.show([activity.map { .init($0, "") }])
        layoutFooter(sidebar?.isHidden == false ? (sidebar?.frame.width ?? 0) : 0)
    }

    private func layoutFooter(_ width: CGFloat) {
        var end = width - 8
        for (index, button) in [settings,history].enumerated() {
            button.isHidden = width == 0
            let key = footerKeys[index] ?? ""
            if button.title != key { button.title = key }
            if button.font?.pointSize != 11 { button.font = .systemFont(ofSize: 11, weight: .medium) }
            button.imagePosition = key.isEmpty ? .imageOnly : .imageLeading
            var w: CGFloat = 26
            if !key.isEmpty {
                let expanded = ceil(button.fittingSize.width) + 6
                if end - expanded > 78 + CGFloat(1-index)*28 { w = expanded }
                else { button.imagePosition = .imageOnly }
            }
            button.frame = NSRect(x:end-w,y:6,width:w,height:26)
            end -= w + 2
        }
        activity.isHidden = width == 0
        activity.frame = NSRect(x:12,y:6,width:max(0,end-14),height:26)
        let keyWidth = activityKey.preferredWidth
        activityKey.isHidden = keyWidth == 0 || activity.fittingSize.width + keyWidth + 4 > activity.frame.width
        activityKey.frame = NSRect(x:end-keyWidth,y:8,width:keyWidth,height:22)
    }
    // Keep the existing drag and double-click target across the entire label.
    private let developmentLabel: NSTextField? = {
        guard NomooProfile.current == .development else { return nil }
        let label = NSTextField(labelWithString: "DEV")
        label.font = .monospacedSystemFont(ofSize: 10, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.identifier = NSUserInterfaceItemIdentifier("developmentLabel")
        label.setAccessibilityLabel(NomooProfile.current.name)
        return label
    }()
    private let dragArea = WindowDragArea(frame: .zero)
    private let sidebarHover = HeaderHoverArea(frame: .zero)
    private let hover = HeaderHoverArea(frame: .zero)
    var buttons: [NSButton] = []
    // All visible terminals share one backdrop, independent of the number of tabs and splits.
    let backdrop = WindowGlass()

    private var controlGroups: [NSView] = []

    private func controlBackground(for host: NSView) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 14
            glass.contentView = host
            return glass
        }
        #endif
        let blur = frostedView(.popover)
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 14
        blur.layer?.masksToBounds = true
        blur.addSubview(host)
        return blur
    }

    private func installControls(_ controls: ArraySlice<NSButton>) {
        let host = NSView()
        let background = controlBackground(for: host)
        host.autoresizingMask = [.width, .height]
        for (index, button) in controls.enumerated() {
            host.addSubview(button)
            button.frame = NSRect(x: 4 + index * 30, y: 2, width: 26, height: 24)
        }
        controlGroups.append(background)
        addSubview(background)
    }

    private final class SidebarDivider: NSView {
        var resize: ((CGFloat?) -> Void)?
        private var offset: CGFloat = 0
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func mouseDown(with event: NSEvent) {
            offset = event.locationInWindow.x - frame.midX
            if event.clickCount == 2 { resize?(nil) }
        }
        override func mouseDragged(with event: NSEvent) {
            resize?(event.locationInWindow.x - offset)
        }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.separatorColor.setFill()
            NSRect(x: bounds.midX - 1, y: 0, width: 1, height: bounds.height).fill()
        }
    }
    var preferredWidth: CGFloat?
    var widthChanged: ((CGFloat?) -> Void)?
    func refreshLanguage() {
        divider.toolTip = localized("Drag to resize sidebar. Double-click to reset.")
    }

    private let divider = SidebarDivider()
    private weak var sidebar: NSView?
    private weak var tabs: TabStrip?
    private weak var terminalArea: NSView?

    func install(sidebar: NSView, tabs: TabStrip, terminalArea: NSView) {
        self.sidebar = sidebar
        self.tabs = tabs
        self.terminalArea = terminalArea
        divider.toolTip = localized("Drag to resize sidebar. Double-click to reset.")
        divider.resize = { [weak self] width in
            guard let self else { return }
            self.preferredWidth = width.map { min(max(180, $0.rounded()), max(180, self.bounds.width - 320)) }
            self.needsLayout = true
            self.widthChanged?(self.preferredWidth)
        }
        addSubview(backdrop)
        activity.image = NSImage(systemSymbolName:"bell", accessibilityDescription:nil)
        activity.imagePosition = .imageLeading
        activity.isBordered = false
        activity.alignment = .left
        activity.font = .systemFont(ofSize:12,weight:.medium)
        addSubview(activity)
        addSubview(activityKey)
        addSubview(history)
        addSubview(settings)
        addSubview(sidebar)
        if let developmentLabel { addSubview(developmentLabel) }
        addSubview(dragArea)
        addSubview(tabs)
        addSubview(tabs.tabList)
        addSubview(terminalArea)
        installControls(buttons.prefix(2))
        installControls(buttons.dropFirst(2))
        sidebarHover.controls = [controlGroups[0]]
        addSubview(sidebarHover)
        hover.controls = [controlGroups[1]]
        addSubview(hover)
        addSubview(divider)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        // Split panes extend into the title bar. Only their empty header space
        // and gaps in a tab strip should pass through to the window drag area.
        if !draggingTab, (hit is TabStrip || hit is SplitTarget), dragArea.frame.contains(convert(point, from: superview)) {
            return dragArea
        }
        return hit
    }

    override func layout() {
        super.layout()
        guard let sidebar, let tabs, let terminalArea else { return }
        let automatic = min(260, max(208, bounds.width * 0.22))
        let sidebarWidth: CGFloat = sidebar.isHidden ? 0 : max(180, min(preferredWidth ?? automatic, bounds.width - 320))
        let tabsHeight = max(36, bounds.height - (window?.contentLayoutRect.height ?? bounds.height))
        let bodyWidth = max(0, bounds.width - sidebarWidth)
        layoutFooter(sidebarWidth)
        sidebar.frame = NSRect(x: 0, y: 38, width: sidebarWidth, height: max(0, bounds.height - tabsHeight - 38))
        divider.isHidden = sidebar.isHidden
        divider.frame = NSRect(x: sidebarWidth - 4, y: 0, width: 8, height: bounds.height)
        let left = sidebar.isHidden ? (window?.tabHeaderLeadingInset ?? 76) : sidebarWidth
        let y = bounds.height - tabsHeight / 2
        layer?.cornerRadius = window?.styleMask.contains(.fullScreen) == true ? 0 : 16
        sidebarHover.isHidden = sidebar.isHidden
        if sidebar.isHidden { controlGroups[0].isHidden = true }
        sidebarHover.frame = NSRect(x: 0, y: bounds.height - tabsHeight, width: sidebarWidth, height: tabsHeight)
        dragArea.frame = NSRect(x: 0, y: bounds.height - tabsHeight, width: bounds.width, height: tabsHeight)
        hover.isHidden = tabs.isHidden
        if tabs.isHidden { controlGroups[1].isHidden = true }
        hover.frame = NSRect(x: left, y: bounds.height - tabsHeight, width: max(0, bounds.width - left), height: tabsHeight)
        let rightWidth: CGFloat = 94
        controlGroups[0].frame = NSRect(x: sidebarWidth - 72, y: y - 14, width: 64, height: 28)
        if let developmentLabel {
            developmentLabel.isHidden = sidebar.isHidden
            let start: CGFloat = 80
            developmentLabel.frame = NSRect(x: start, y: floor(y - 7),
                width: max(0, controlGroups[0].frame.minX - start), height: 14)
        }
        controlGroups[1].frame = NSRect(x: bounds.width - rightWidth - 8, y: y - 14, width: rightWidth, height: 28)
        tabs.place(in: NSRect(x: left + 6, y: y - 12,
                            width: max(0, bounds.width - left - rightWidth - 20), height: 24))
        terminalArea.frame = NSRect(x: sidebarWidth, y: 0, width: bodyWidth,
                                    height: max(0, bounds.height - (tabs.isHidden ? 0 : tabsHeight)))
        backdrop.frame = bounds
    }
}
