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
    private(set) var preferredWidth: CGFloat = TabStrip.minimumWidth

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
            if caption.stringValue != next.title {
                caption.stringValue = next.title
                // Measure once at the selected weight so focus never shifts neighboring tabs.
                let width = (next.title as NSString).size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 12)]).width
                let preferred = min(240, max(TabStrip.minimumWidth, ceil(width) + 44))
                if preferredWidth != preferred {
                    preferredWidth = preferred
                    superview?.needsLayout = true
                }
            }
            if rendered?.kind != next.kind {
                icon.image = NSImage(systemSymbolName: SidebarCell.symbol(for: next.kind), accessibilityDescription: next.kind)
            }
            toolTip = next.originalTitle ?? next.title
            caption.toolTip = toolTip
            caption.setAccessibilityHelp(toolTip)
            setAccessibilityLabel(tab.isTerminal ? next.title : (next.originalTitle ?? next.title))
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
        let start = event.locationInWindow
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                guard bounds.contains(convert(next.locationInWindow, from: nil)) else { return }
                if event.clickCount == 2 { owner.renameTab(tabID) }
                else { _ = owner.focusPane(tabID) }
                return
            }
            let point = next.locationInWindow
            guard hypot(point.x - start.x, point.y - start.y) >= 4 else { continue }
            guard owner.acceptsTabDrag, let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return }
            let data = NSPasteboardItem()
            data.setString(tabID.uuidString, forType: owner.dragType)
            let item = NSDraggingItem(pasteboardWriter: data)
            let image = NSImage(size: bounds.size)
            cacheDisplay(in: bounds, to: bitmap)
            image.addRepresentation(bitmap)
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
    static let minimumWidth: CGFloat = 108
    private static let gap: CGFloat = 3
    let tabList = NSButton(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)!,
                           target: nil, action: nil)
    private var selection: UUID?
    private var selectedIndex = 0
    private var revealPending = false
    private var viewportWidth: CGFloat = 0
    private var extent: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        tabList.isBordered = false
        tabList.controlSize = .small
        tabList.isHidden = true
        tabList.target = self
        tabList.action = #selector(showTabList)
        refreshLanguage()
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

    private weak var owner: WorkspaceWindow?
    private let marker = CALayer()
    private var lastScroll: TimeInterval = 0
    private var originalOffset: CGFloat?

    // Resolve the gap in the displayed order, then discount the source if
    // it is already in this strip. The two gaps around it are both no-ops.
    func insertion(for source: UUID, at x: CGFloat) -> (anchor: UUID, index: Int, edge: CGFloat)? {
        let headers = subviews.compactMap { $0 as? TabHeader }
        let gap = headers.firstIndex { x < $0.frame.midX } ?? headers.count
        var index = gap
        if let old = headers.firstIndex(where: { $0.tabID == source }) {
            if old < gap { index -= 1 }
            if index == old { return nil }
        }
        guard let anchor = headers.first(where: { $0.tabID != source })?.tabID else { return nil }
        let edge = gap == 0 ? 0 : headers[gap - 1].frame.maxX + 1
        return (anchor, index, edge)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let owner, owner.acceptsTabDrag, let source = owner.dragSource(sender) else {
            marker.removeFromSuperlayer()
            return []
        }
        scrollDuringDrag(at: convert(sender.draggingLocation, from: nil).x)
        guard let drop = insertion(for: source, at: convert(sender.draggingLocation, from: nil).x) else {
            marker.removeFromSuperlayer()
            return []
        }
        showInsertion(at: drop.edge)
        return .move
    }

    func scrollDuringDrag(at x: CGFloat) {
        let now = ProcessInfo.processInfo.systemUptime
        if extent > bounds.width, now - lastScroll >= 0.04 {
            let margin = min(24, bounds.width / 4)
            if x < bounds.minX + margin || x > bounds.maxX - margin {
                if originalOffset == nil { originalOffset = bounds.minX }
                scroll(to: bounds.minX + (x < bounds.midX ? -14 : 14))
                lastScroll = now
            }
        }
    }

    private func showInsertion(at edge: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if marker.superlayer == nil {
            wantsLayer = true
            marker.backgroundColor = NSColor.controlAccentColor.cgColor
            marker.zPosition = 1
            layer?.addSublayer(marker)
        }
        marker.frame = NSRect(x: max(bounds.minX, min(bounds.maxX - 3, edge - 1)),
                              y: 1, width: 3, height: bounds.height - 2)
        CATransaction.commit()
    }

    private func clearInsertion() {
        marker.removeFromSuperlayer()
        if let originalOffset { scroll(to: originalOffset) }
        originalOffset = nil
        lastScroll = 0
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { clearInsertion() }
    override func draggingEnded(_ sender: NSDraggingInfo) { clearInsertion() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearInsertion() }
        guard let owner, let source = owner.dragSource(sender),
              let drop = insertion(for: source, at: convert(sender.draggingLocation, from: nil).x),
              owner.move(source, beside: drop.anchor, axis: .sideBySide, merge: true,
                         dragging: true, insertion: drop.index) else { return false }
        originalOffset = nil
        return true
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
        tabList.toolTip = localized("Show All Tabs")
        tabList.setAccessibilityLabel(tabList.toolTip)
        for header in subviews.compactMap({ $0 as? TabHeader }) {
            for (button, title) in zip(header.actions, [localized("Rename"), localized("Close")]) {
                button.toolTip = title
                button.setAccessibilityLabel(title)
            }
        }
    }

    func refresh(_ tabs: [ContentTab], selected: UUID, owner: WorkspaceWindow) {
        if self.owner !== owner {
            self.owner = owner
            registerForDraggedTypes([owner.dragType])
        }
        clipsToBounds = true
        let index = tabs.firstIndex { $0.id == selected } ?? 0
        if subviews.count != tabs.count { superview?.needsLayout = true }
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

    // Keep the menu outside the scrolling viewport so it never covers a tab.
    func place(in area: NSRect) {
        let overflow = !isHidden && subviews.count > 1 &&
            CGFloat(subviews.count) * (Self.minimumWidth + Self.gap) > area.width
        let reserve: CGFloat = overflow ? min(24, area.width / 2) : 0
        tabList.isHidden = !overflow
        tabList.frame = NSRect(x: area.maxX - reserve, y: area.minY, width: reserve, height: area.height)
        frame = NSRect(x: area.minX, y: area.minY, width: area.width - reserve, height: area.height)
    }

    func tabMenu() -> NSMenu {
        let menu = NSMenu()
        for case let header as TabHeader in subviews {
            guard let id = header.tabID else { continue }
            let title = header.toolTip ?? header.caption.stringValue
            let item = menu.addItem(withTitle: title, action: #selector(selectTab(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.state = id == selection ? .on : .off
            item.image = header.imageView?.image
        }
        return menu
    }

    @objc private func showTabList() {
        tabMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: tabList.bounds.minY), in: tabList)
    }

    @objc private func selectTab(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID,
              subviews.contains(where: { ($0 as? TabHeader)?.tabID == id }) else { return }
        _ = owner?.focusPane(id)
    }

    override func layout() {
        super.layout()
        needsDisplay = true
        guard bounds.width > 0 else { return }
        let headers = subviews.compactMap { $0 as? TabHeader }
        let selectedWasVisible = headers.indices.contains(selectedIndex) && bounds.contains(headers[selectedIndex].frame)
        let minimum = CGFloat(headers.count) * (Self.minimumWidth + Self.gap)
        let extra = headers.reduce(CGFloat.zero) { $0 + $1.preferredWidth - Self.minimumWidth }
        // Only compress the part above the minimum. Once scrolling is
        // inevitable keep titles readable instead of clipping every tab.
        let scale = minimum <= bounds.width && extra > 0 ? min(1, (bounds.width - minimum) / extra) : 1
        var x: CGFloat = 0
        for header in headers {
            let width = Self.minimumWidth + (header.preferredWidth - Self.minimumWidth) * scale
            let end = x + min(bounds.width, width + Self.gap)
            header.frame = NSRect(x: x.rounded(), y: 1, width: max(0, end.rounded() - x.rounded() - Self.gap), height: 21)
            x = end
        }
        extent = x.rounded()
        var offset = bounds.minX
        if (revealPending || viewportWidth != bounds.width || selectedWasVisible), headers.indices.contains(selectedIndex) {
            let tab = headers[selectedIndex].frame
            offset = min(tab.minX, max(offset, tab.maxX - bounds.width))
            viewportWidth = bounds.width
            revealPending = false
        }
        scroll(to: offset)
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
        setCompact(!actions.isEmpty && available < TabStrip.minimumWidth + 24 + 14 + 28 * CGFloat(actions.count))
        let step = min(28, max(0, available / 3))
        let start = bounds.width - 4 - step * CGFloat(hover.controls.count)
        strip.place(in: NSRect(x: left + 6, y: y, width: max(0, start - left - 10), height: 24))
        for (index, button) in hover.controls.enumerated() {
            button.frame = NSRect(x: start + CGFloat(index) * step, y: y, width: step, height: 24)
        }
        layoutContent(header: height)
    }

    // Content may be replaced asynchronously (e.g. DeferredFile → Quick Look).
    // All content shares one frame, regardless of which viewer owns the tab.
    private func layoutContent(header: CGFloat) {
        let area = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - header))
        for view in subviews where view !== strip && view !== strip?.tabList && view !== hover && view !== preview && view !== overflow && !actions.contains(where: { $0 === view }) {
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
        if !visible { strip.tabList.isHidden = true }
        hover.isHidden = !visible
        if !visible { hover.controls.forEach { $0.isHidden = true } }
        needsLayout = true
        layoutContent(header: visible ? headerGeometry.height : 0)
    }

    func placement(at point: NSPoint) -> (axis: SplitAxis, before: Bool, rect: NSRect) {
        let height = bounds.height - (strip?.isHidden == false ? headerGeometry.height : 0)
        let x = point.x / max(1, bounds.width)
        let y = point.y / max(1, height)
        if y >= 1 || (abs(x - 0.5) < 0.25 && abs(y - 0.5) < 0.25) {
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
        let drop = placement(at: convert(sender.draggingLocation, from: nil))
        guard let owner, let target, let source = owner.dragSource(sender),
              owner.paneDropAnchor(for: source, onto: target, split: drop.rect == bounds ? nil : drop.axis) != nil else {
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
        preview.frame = drop.rect.insetBy(dx: 3, dy: 3)
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { preview.removeFromSuperview() }
    override func draggingEnded(_ sender: NSDraggingInfo) { preview.removeFromSuperview() }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        preview.removeFromSuperview()
        let drop = placement(at: convert(sender.draggingLocation, from: nil))
        guard let owner, let target, let source = owner.dragSource(sender),
              let anchor = owner.paneDropAnchor(for: source, onto: target, split: drop.rect == bounds ? nil : drop.axis) else { return false }
        return owner.move(source, beside: anchor, axis: drop.axis, before: drop.before, merge: drop.rect == bounds, dragging: true)
    }
}
