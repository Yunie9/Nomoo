import AppKit

final class PaneSplitView: NSSplitView, NSSplitViewDelegate {
    private var ratio: Double
    private var adjusting = false
    var ratioChanged: ((Double) -> Void)?

    init(frame: NSRect, axis: SplitAxis, ratio: Double) {
        self.ratio = ratio.isFinite ? min(0.9, max(0.1, ratio)) : 0.5
        super.init(frame: frame)
        isVertical = axis == .sideBySide
        dividerStyle = .thin
        delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func applyRatio() {
        guard subviews.count == 2 else { return }
        let axis = isVertical ? bounds.width : bounds.height
        let divider = min(axis, dividerThickness)
        let available = max(0, axis - divider)
        let leading = (available * ratio).rounded(.down)
        let trailing = available - leading
        let origin = bounds.origin

        // Keep both arranged frames valid before returning to NSSplitView.
        adjusting = true
        defer { adjusting = false }
        if isVertical {
            subviews[0].frame = NSRect(x: origin.x, y: origin.y, width: leading, height: bounds.height)
            subviews[1].frame = NSRect(x: origin.x + leading + divider, y: origin.y,
                                      width: trailing, height: bounds.height)
        } else {
            subviews[0].frame = NSRect(x: origin.x, y: origin.y + (isFlipped ? 0 : trailing + divider),
                                      width: bounds.width, height: leading)
            subviews[1].frame = NSRect(x: origin.x, y: origin.y + (isFlipped ? leading + divider : 0),
                                      width: bounds.width, height: trailing)
        }
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !adjusting, let first = subviews.first else { return }
        let available = (isVertical ? bounds.width : bounds.height) - dividerThickness
        guard available > 0 else { return }
        let value = Double((isVertical ? first.frame.width : first.frame.height) / available)
        if (0.05...0.95).contains(value), abs(value - ratio) > 0.001 {
            ratio = value
            ratioChanged?(value)
        }
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        applyRatio()
    }
}

final class TabHeader: SidebarCell, NSDraggingSource {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard state == .active else { return }
        NSColor(white: 0.65, alpha: 0.24).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9).fill()
    }

    private let icon = NSImageView()
    let caption = NSTextField(labelWithString: "")
    private var rendered: Content?

    private struct Content: Equatable {
        let id: UUID
        let title: String
        let originalTitle: String?
        let kind: String
    }

    func update(_ tab: ContentTab, in window: WorkspaceWindow, selected: Bool) {
        let title = window.visibleCaption(tab)
        let next = Content(id: tab.id, title: title.title, originalTitle: title.original, kind: tab.kind)
        let style = window.tabState(tab.id, visible: selected)
        let changed = next != rendered
        if changed {
            owner = window
            tabID = next.id
            if caption.stringValue != next.title { caption.stringValue = next.title }
            if rendered?.kind != next.kind {
                icon.image = NSImage(systemSymbolName: SidebarCell.symbol(for: next.kind), accessibilityDescription: next.kind)
            }
            toolTip = next.originalTitle ?? next.title
            caption.toolTip = toolTip
            caption.setAccessibilityHelp(toolTip)
            setAccessibilityLabel(tab.file == nil ? next.title : (next.originalTitle ?? next.title))
            setAccessibilityHelp(toolTip)
            rendered = next
        }
        if changed || isAccessibilitySelected() != selected {
            setAccessibilitySelected(selected)
            setAccessibilityValue(NSNumber(value: selected))
        }
        // Active tooltips can change after a shortcut reload with the same title.
        if changed || style != state || style == .active {
            styleTab(style)
            needsLayout = true
        }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilitySubrole(.tabButtonSubrole)
        addSubview(icon)
        imageView = icon
        textField = caption
        caption.alignment = .left
        caption.lineBreakMode = .byTruncatingTail
        addSubview(caption)
        func button(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!,
                                  target: self, action: action)
            button.setAccessibilityLabel(title)
            button.toolTip = title
            button.isBordered = false
            button.controlSize = .small
            addSubview(button)
            return button
        }
        let close = button("xmark", localized("Close"), #selector(closeTab))
        tabCloseButton = close
        let edit = button("pencil", localized("Rename"), #selector(rename))
        tabRenameButton = edit
        actions = [edit, close]
    }

    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityPerformPress() -> Bool {
        guard let owner, let tabID, !isHiddenOrHasHiddenAncestor,
              !owner.shutdownPending, owner.window.attachedSheet == nil else { return false }
        return owner.focusPane(tabID)
    }

    @objc private func rename() {
        if let tabID { owner?.renameTab(tabID) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let tabID else { return nil }
        return owner?.itemMenu(tabID)
    }

    @objc private func closeTab() {
        if let tabID { owner?.closePane(tabID, confirm: true) }
    }

    override func setHovered(_ hovered: Bool) {
        let wasHidden = actions.first?.isHidden
        super.setHovered(hovered)
        if actions.first?.isHidden != wasHidden { needsLayout = true }
    }

    override func layout() {
        super.layout()
        let width = min(19, bounds.width / 3)
        for (i, button) in actions.enumerated() {
            button.frame = NSRect(x: bounds.width - CGFloat(2 - i) * width, y: 0, width: width, height: bounds.height)
        }
        // Keep short titles centered while the trailing controls appear.
        let space = actions.first?.isHidden == false ? 2 * width : 0
        let available = max(0, bounds.width - space - 8)
        let gap: CGFloat = available >= 44 ? 20 : 0
        let textWidth = min(available - gap, ceil(caption.cell?.cellSize.width ?? caption.intrinsicContentSize.width))
        let total = gap + textWidth
        let x = max(4, min((bounds.width - total) / 2, bounds.width - space - total - 4))
        icon.isHidden = gap == 0
        icon.frame = NSRect(x:x, y:3, width:16, height:15)
        caption.frame = NSRect(x:x + gap, y:2, width:textWidth, height:17)
    }

    weak var owner: WorkspaceWindow?
    var tabID: UUID?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
        guard let owner, let tabID else { return }
        if event.clickCount == 2 {
            owner.renameTab(tabID)
            return
        }
        let start = event.locationInWindow
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                _ = owner.focusPane(tabID)
                return
            }
            let point = next.locationInWindow
            guard hypot(point.x - start.x, point.y - start.y) >= 4 else { continue }
            let data = NSPasteboardItem()
            data.setString(tabID.uuidString, forType: owner.dragType)
            let item = NSDraggingItem(pasteboardWriter: data)
            let image = NSImage(size: bounds.size)
            image.lockFocus()
            caption.attributedStringValue.draw(in: bounds)
            image.unlockFocus()
            item.setDraggingFrame(bounds, contents: image)
            owner.tabDrag(true)
            beginDraggingSession(with: [item], event: next, source: self)
            return
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        owner?.tabDrag(false)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}

final class TabStrip: NSView {
    static let minimumStride: CGFloat = 159
    private var selection: UUID?
    private var selectedIndex = 0
    private var revealPending = false
    private var viewportWidth: CGFloat = 0
    private var extent: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(localized("Tabs"))
    }

    required init?(coder: NSCoder) { nil }

    func revealSelection() {
        revealPending = true
        needsLayout = true
    }

    private func scroll(to x: CGFloat) {
        let offset = max(0, min(x, extent - bounds.width))
        guard offset != bounds.minX else { return }
        setBoundsOrigin(NSPoint(x:offset, y:0))
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard extent > bounds.width else { return super.scrollWheel(with:event) }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let delta = abs(dx) >= abs(dy) ? dx : dy
        scroll(to:bounds.minX - delta * (event.hasPreciseScrollingDeltas ? 1 : 36))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.labelColor.withAlphaComponent(0.22).setFill()
        for tab in subviews.dropFirst() {
            NSRect(x: floor(tab.frame.minX) - 2, y: bounds.midY - 6, width: 1, height: 12).fill()
        }
    }

    func refreshLanguage() {
        setAccessibilityLabel(localized("Tabs"))
        for header in subviews.compactMap({ $0 as? TabHeader }) {
            for (button, title) in zip(header.actions, [localized("Rename"), localized("Close")]) {
                button.toolTip = title
                button.setAccessibilityLabel(title)
            }
        }
    }

    func refresh(_ tabs: [ContentTab], selected: UUID, owner: WorkspaceWindow) {
        clipsToBounds = true
        let index = tabs.firstIndex { $0.id == selected } ?? 0
        if selection != selected || selectedIndex != index || subviews.count != tabs.count {
            selection = selected
            selectedIndex = index
            revealSelection()
        }
        while subviews.count > tabs.count { subviews.last?.removeFromSuperview() }
        for (index, tab) in tabs.enumerated() {
            if index == subviews.count {
                let label = TabHeader(frame: .zero)
                label.wantsLayer = true
                addSubview(label)
            }
            guard let label = subviews[index] as? TabHeader else { continue }
            label.update(tab, in: owner, selected: tab.id == selected)
        }
    }

    override func layout() {
        super.layout()
        needsDisplay = true
        guard bounds.width > 0 else { return }
        let count = CGFloat(max(1, subviews.count))
        // Leave three points for the separator. A tiny pane still fits one whole tab.
        let stride = min(bounds.width, min(180, max(Self.minimumStride, bounds.width / count)))
        extent = stride * CGFloat(subviews.count)
        for (index, label) in subviews.enumerated() {
            label.frame = NSRect(x: CGFloat(index) * stride, y: 1, width: max(0, stride - 3), height: 21)
        }
        var offset = bounds.minX
        if revealPending || viewportWidth != bounds.width {
            let start = CGFloat(selectedIndex) * stride
            offset = min(start, max(offset, start + stride - bounds.width))
            viewportWidth = bounds.width
            revealPending = false
        }
        scroll(to:offset)
    }
}

final class SplitTarget: NSView {
    weak var owner: WorkspaceWindow?
    var target: UUID?
    weak var strip: TabStrip?
    var actions: [NSButton] = []
    let hover = HeaderHoverArea(frame: .zero)
    var atTop = false
    private let preview = NSView()

    private var overflow: NSButton?
    private var compact = false

    private func setCompact(_ value: Bool) {
        guard value != compact else { return }
        compact = value
        if value, overflow == nil {
            let button = NSButton(image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)!,
                                  target: self, action: #selector(showActions(_:)))
            button.isBordered = false
            button.toolTip = localized("Pane Actions")
            button.setAccessibilityLabel(button.toolTip)
            addSubview(button)
            overflow = button
        }
        if value, let overflow { hover.controls = [overflow] }
        else { hover.controls = actions }
    }

    @objc private func showActions(_ sender: NSButton) {
        actionMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    func actionMenu() -> NSMenu {
        let menu = NSMenu()
        for button in actions {
            let item = menu.addItem(withTitle: button.toolTip ?? "", action: #selector(runAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = button.tag
            item.image = button.image
        }
        return menu
    }

    @objc private func runAction(_ item: NSMenuItem) {
        guard window != nil, !isHiddenOrHasHiddenAncestor,
              let button = actions.first(where: { $0.tag == item.tag }) else { return }
        owner?.paneAction(button)
    }

    override func layout() {
        super.layout()
        guard let strip, !strip.isHidden else { return }
        let (left, row, height) = headerGeometry
        let y = bounds.height - height + row / 2 - 12
        hover.frame = NSRect(x: left, y: bounds.height - height, width: max(0, bounds.width - left), height: row)
        // Preserve one readable tab before allocating space for three actions.
        let available = bounds.width - left
        setCompact(!actions.isEmpty && available < TabStrip.minimumStride + 14 + 28 * CGFloat(actions.count))
        let step = min(28, max(0, available / 3))
        let start = bounds.width - 4 - step * CGFloat(hover.controls.count)
        strip.frame = NSRect(x: left + 6, y: y, width: max(0, start - left - 10), height: 24)
        for (index, button) in hover.controls.enumerated() {
            button.frame = NSRect(x: start + CGFloat(index) * step, y: y, width: step, height: 24)
        }
        layoutContent(header: height)
    }

    // Content may be replaced asynchronously (e.g. DeferredFile → Quick Look).
    // All content shares one frame, regardless of which viewer owns the tab.
    private func layoutContent(header: CGFloat) {
        let area = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - header))
        for view in subviews where view !== strip && view !== hover && view !== preview && view !== overflow && !actions.contains(where: { $0 === view }) {
            if view.frame != area { view.frame = area }
        }
    }

    private var headerGeometry: (left: CGFloat, row: CGFloat, height: CGFloat) {
        guard atTop, let window else { return (0, 30, 30) }
        let height = max(36, window.frame.height - window.contentLayoutRect.height)
        // With the sidebar hidden, the window controls can cover a whole pane.
        let inset = max(0, window.tabHeaderLeadingInset - convert(bounds, to: nil).minX)
        if inset > 0 && bounds.width - inset < 100 { return (0, 30, height + 30) }
        return (inset, height, height)
    }

    func updateActionHints(_ hints: [(title:String, tip:String)], focused: Bool) {
        if let overflow {
            overflow.toolTip = localized("Pane Actions")
            overflow.setAccessibilityLabel(overflow.toolTip)
        }
        for (button, hint) in zip(actions, hints) {
            let tip = focused ? hint.tip : hint.title
            guard button.toolTip != tip else { continue }
            button.setAccessibilityLabel(hint.title)
            button.toolTip = tip
        }
    }

    func showHeader(_ visible: Bool) {
        guard let strip, strip.isHidden == visible else { return }
        strip.isHidden = !visible
        hover.isHidden = !visible
        if !visible { hover.controls.forEach { $0.isHidden = true } }
        needsLayout = true
        layoutContent(header: visible ? headerGeometry.height : 0)
    }

    private func placement(_ info: NSDraggingInfo) -> (axis: SplitAxis, before: Bool, rect: NSRect) {
        let point = convert(info.draggingLocation, from: nil)
        let x = point.x / max(1, bounds.width)
        let y = point.y / max(1, bounds.height)
        if (strip?.isHidden == false && point.y > bounds.height - headerGeometry.height) || (abs(x - 0.5) < 0.2 && abs(y - 0.5) < 0.2) {
            return (.sideBySide, false, bounds)
        }
        if abs(x - 0.5) >= abs(y - 0.5) {
            let edge: CGRectEdge = x < 0.5 ? .minXEdge : .maxXEdge
            return (.sideBySide, x < 0.5, bounds.divided(atDistance: bounds.width / 2, from: edge).slice)
        }
        let edge: CGRectEdge = y < 0.5 ? .minYEdge : .maxYEdge
        return (.stacked, y >= 0.5, bounds.divided(atDistance: bounds.height / 2, from: edge).slice)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let target, owner?.dragSource(sender, onto: target) != nil else {
            preview.removeFromSuperview()
            return []
        }
        if preview.superview == nil {
            preview.wantsLayer = true
            preview.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
            preview.layer?.borderColor = NSColor.controlAccentColor.cgColor
            preview.layer?.borderWidth = 2
            preview.layer?.cornerRadius = 6
            addSubview(preview)
        }
        preview.frame = placement(sender).rect.insetBy(dx: 3, dy: 3)
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { preview.removeFromSuperview() }
    override func draggingEnded(_ sender: NSDraggingInfo) { preview.removeFromSuperview() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        preview.removeFromSuperview()
        guard let owner, let target, let source = owner.dragSource(sender, onto: target) else { return false }
        let drop = placement(sender)
        return owner.move(source, beside: target, axis: drop.axis, before: drop.before, merge: drop.rect == bounds)
    }
}
