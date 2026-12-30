import AppKit

struct WorkspaceHistoryEntry {
    let workspace: WorkspaceState
    let inMemory: Bool
    let running: Bool

    var publicID: String { CoreKind.workspace.id(workspace.id) }
}

/// History owns presentation only. The application resolves the ID again at
/// action time, since a CLI client may have changed the list in the meantime.
final class WorkspaceHistoryWindow: AuxiliaryWindow {
    private let outsideClick = OutsideClickDismissal()

    override func present(from owner: NSWindow?) {
        outsideClick.start(self) { [weak self] in self?.closeWithoutRestoringFocus() }
        super.present(from: owner)
    }

    override func close() {
        outsideClick.stop()
        super.close()
    }

    var reopen: ((UUID) -> Void)?
    var deleteArchive: ((UUID) -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        WindowGlass.install(in: self)
        title = localized("Workspace History")
        minSize = NSSize(width: 460, height: 220)
        isReleasedWhenClosed = false
        center()
    }

    @objc private func reopenWorkspace(_ sender: NSButton) {
        if let id = sender.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) { reopen?(id) }
    }

    @objc private func deleteWorkspace(_ sender: NSButton) {
        if let id = sender.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) { deleteArchive?(id) }
    }

    private final class HistoryStack: NSStackView {
        override var isFlipped: Bool { true }
    }

    private var rows: [(id: UUID, view: NSStackView)] = []
    private var selection: UUID?
    private var allowsReopen = false
    private let hints = ShortcutHint()

    private func refreshHints() {
        hints.show([rows.isEmpty ? nil : .init("↑↓", "Select"),
                    allowsReopen && selection != nil ? .init("↩", "Reopen") : nil,
                    .init("Esc", "Close")])
    }

    private func select(_ index: Int, reveal: Bool = true) {
        guard rows.indices.contains(index) else { return }
        if let prior = rows.first(where: { $0.id == selection }) { prior.view.layer?.backgroundColor = nil }
        let row = rows[index]
        selection = row.id
        refreshHints()
        row.view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
        if reveal { row.view.scrollToVisible(row.view.bounds) }
    }

    override func sendEvent(_ event: NSEvent) {
        if attachedSheet == nil, NSApp.modalWindow == nil, !rows.isEmpty {
            if event.type == .leftMouseDown, let index = rows.firstIndex(where: {
                $0.view.visibleRect.contains($0.view.convert(event.locationInWindow, from: nil))
            }) {
                // Don't move a partially clipped button out from under the mouse before AppKit handles it.
                select(index, reveal: false)
            }
            if event.type == .keyDown, event.modifierFlags.intersection([.command,.shift,.control,.option]).isEmpty,
               (firstResponder as? NSTextInputClient)?.hasMarkedText() != true {
                switch event.keyCode {
                case 125,126:
                    let current = rows.firstIndex { $0.id == selection } ?? 0
                    select(min(rows.count - 1, max(0, current + (event.keyCode == 125 ? 1 : -1))))
                    return
                case 36,76:
                    if !event.isARepeat, allowsReopen, let selection { reopen?(selection) }
                    return
                default: break
                }
            }
        }
        super.sendEvent(event)
    }

    func display(_ result: Result<[WorkspaceHistoryEntry], Error>, canSave: Bool) {
        title = canSave ? localized("Workspace History") : localized("Workspace History (Read-Only)")
        guard let content = contentView else { return }
        content.subviews.filter { !($0 is WindowGlass) }.forEach { $0.removeFromSuperview() }
        let previous = selection
        selection = nil
        allowsReopen = canSave
        rows.removeAll()
        refreshHints()
        hints.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hints)
        NSLayoutConstraint.activate([
            hints.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            hints.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            hints.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            hints.heightAnchor.constraint(equalToConstant: 22)
        ])
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let stack = HistoryStack()
        stack.orientation = .vertical
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        func message(_ text: String) {
            let label = NSTextField(wrappingLabelWithString: text)
            label.textColor = .secondaryLabelColor
            label.alignment = .center
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName:"clock.arrow.circlepath",accessibilityDescription:nil)
            icon.symbolConfiguration = .init(pointSize:26,weight:.light)
            icon.contentTintColor = .tertiaryLabelColor
            let empty = NSStackView(views:[icon,label])
            empty.orientation = .vertical
            empty.alignment = .centerX
            empty.spacing = 12
            empty.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(empty)
            NSLayoutConstraint.activate([
                empty.centerXAnchor.constraint(equalTo:content.centerXAnchor),
                empty.centerYAnchor.constraint(equalTo:content.safeAreaLayoutGuide.centerYAnchor),
                empty.widthAnchor.constraint(lessThanOrEqualTo:content.widthAnchor,constant:-48),
                label.widthAnchor.constraint(lessThanOrEqualTo:empty.widthAnchor)
            ])
        }
        do {
            let saved = try result.get()
            if saved.isEmpty { message(localized("No closed workspaces. Close a workspace to keep it here.")); return }
            for entry in saved {
                let item = entry.workspace
                let count = item.desks.reduce(0) { $0 + $1.layout.contents.count }
                let name = NSTextField(labelWithString: item.name)
                name.font = .boldSystemFont(ofSize: 13)
                name.lineBreakMode = .byTruncatingTail
                name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                name.toolTip = item.name
                let state = entry.running ? localized("Running") : entry.inMemory ? localized("In memory") : localized("Saved")
                let desks = localized(item.desks.count == 1 ? "%d desk" : "%d desks", item.desks.count)
                let tabs = localized(count == 1 ? "%d tab" : "%d tabs", count)
                let details = NSTextField(labelWithString: "\(state) · \(desks) · \(tabs) · \(entry.publicID.prefix(9))…")
                details.toolTip = entry.publicID
                details.lineBreakMode = .byTruncatingTail
                details.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                details.font = .systemFont(ofSize: 11)
                details.textColor = .secondaryLabelColor
                let labels = NSStackView(views: [name, details])
                labels.orientation = .vertical
                labels.alignment = .leading
                labels.spacing = 3
                let reopen = NSButton(title: localized("Reopen"), target: self, action: #selector(reopenWorkspace(_:)))
                let delete = NSButton(title: localized("Delete…"), target: self, action: #selector(deleteWorkspace(_:)))
                delete.contentTintColor = .systemRed
                for button in [reopen, delete] {
                    button.identifier = NSUserInterfaceItemIdentifier(item.id.uuidString)
                    button.isEnabled = canSave
                    if !canSave { button.toolTip = localized("Workspace storage is read-only") }
                }
                let row = NSStackView(views: [labels, NSView(), reopen, delete])
                row.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
                row.wantsLayer = true
                row.layer?.cornerRadius = 7
                rows.append((item.id, row))
                stack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36).isActive = true
            }
        } catch {
            message(localized("Could not load workspace history") + "\n" + error.localizedDescription)
            return
        }
        content.addSubview(scroll)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo:content.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo:hints.topAnchor, constant:-5),
            scroll.leadingAnchor.constraint(equalTo:content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo:content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        content.layoutSubtreeIfNeeded()
        if let index = rows.firstIndex(where: { $0.id == previous }) { select(index) }
        else if previous == nil { select(0) }
        refreshHints()
    }
}

/// Background failures are shown once per incident, after a window exists.
enum StorageIssue {
    case readOnly, restore, save, cleanup

    var title: String {
        switch self {
        case .readOnly: localized("Workspace storage is read-only")
        case .restore: localized("Unable to restore workspaces")
        case .save: localized("Could not save workspace")
        case .cleanup: localized("Workspace cleanup is incomplete")
        }
    }

    @MainActor
    func alert(for error: Error, file: URL) -> NomooAlert {
        let explanation = switch self {
        case .readOnly, .restore:
            localized("This copy cannot save layouts or terminal history. The original files will be kept.")
        case .save:
            localized("The last saved layout is unchanged. Check available space and folder permissions.")
        case .cleanup:
            localized("The layout is saved. Nomoo will retry cleanup the next time it saves.")
        }
        let reason: String
        switch error {
        case let e as NSError where e.domain == NSPOSIXErrorDomain && e.code == Int(EWOULDBLOCK):
            reason = localized("Another copy of Nomoo is using these workspaces.")
        case CocoaError.fileWriteNoPermission, CocoaError.fileReadNoPermission:
            reason = localized("Nomoo cannot access the workspace files.")
        case CocoaError.fileWriteOutOfSpace:
            reason = localized("There is not enough free space on this disk.")
        case CocoaError.fileReadCorruptFile, is DecodingError:
            reason = localized("The workspace file is incomplete or damaged.")
        default: reason = error.localizedDescription
        }
        let alert = NomooAlert()
        alert.messageText = title
        alert.informativeText = "\(reason)\n\(explanation)\n\n\(file.path)"
        alert.addCancelButton("OK")
        return alert
    }
}
