import AppKit

extension SplitLayout {
    // Leave room for a header and at least one line of content.
    func fits(in size: NSSize) -> Bool {
        switch self {
        case .terminal: return size.width >= 64 && size.height >= 56
        case .pair(_,let axis,let ratio,let first,let second):
            var a = size, b = size
            if axis == .sideBySide {
                a.width = floor((size.width - 1) * ratio)
                b.width -= a.width + 1
            } else {
                a.height = floor((size.height - 1) * ratio)
                b.height -= a.height + 1
            }
            return first.fits(in: a) && second.fits(in: b)
        }
    }
}

// Build only the split tree. The window retains the sessions and file views.
@MainActor
struct WorkspaceLayout {
    let owner: WorkspaceWindow

    func install(_ layout: SplitLayout, in canvas: NSView, deskID: UUID) {
        let frame = canvas.bounds
        // Keep the current terminal objects and their sessions while replacing split controls.
        canvas.subviews.forEach { $0.removeFromSuperview() }
        let view = layoutView(layout, deskID: deskID, frame: frame)
        view.frame = frame
        view.autoresizingMask = [.width, .height]
        canvas.addSubview(view)
        view.layoutSubtreeIfNeeded()
    }

    private func layoutView(_ layout: SplitLayout, deskID: UUID, frame: NSRect, atTop: Bool = true) -> NSView {
        switch layout {
        case .terminal(let group):
            let container = SplitTarget(frame: frame)
            container.atTop = atTop
            container.owner = owner
            container.target = group.selected
            container.registerForDraggedTypes([owner.dragType])
            let strip = TabStrip(frame: .zero)
            container.strip = strip
            container.addSubview(strip)
            container.addSubview(strip.tabList)
            for (index, control) in WorkspaceWindow.controls.suffix(3).enumerated() {
                let title = owner.paneHints[index].title
                let button = NSButton(image: NSImage(systemSymbolName: control.2, accessibilityDescription: title)!,
                                      target: owner, action: #selector(WorkspaceWindow.paneAction(_:)))
                button.tag = index
                button.setAccessibilityLabel(title)
                button.toolTip = title
                button.isBordered = false
                container.actions.append(button)
                container.addSubview(button)
            }
            container.hover.controls = container.actions
            container.addSubview(container.hover)
            for pane in group.tabs {
                guard let view = owner.contentView(for: pane.id) else { continue }
                view.removeFromSuperview()
                view.frame = NSRect(x: 0, y: 0, width: frame.width, height: max(0, frame.height - 30))
                view.autoresizingMask = [.width, .height]
                view.isHidden = pane.id != group.selected
                container.addSubview(view)
            }
            return container
        case .pair(let id, let axis, let ratio, let first, let second):
            let split = PaneSplitView(frame: frame, axis: axis, ratio: ratio)
            split.addArrangedSubview(layoutView(first, deskID: deskID, frame: frame, atTop: atTop))
            split.addArrangedSubview(layoutView(second, deskID: deskID, frame: frame, atTop: atTop && axis == .sideBySide))
            split.applyRatio()
            split.ratioChanged = { [weak owner] ratio in owner?.recordRatio(id, deskID: deskID, ratio: ratio) }
            return split
        }
    }
}
