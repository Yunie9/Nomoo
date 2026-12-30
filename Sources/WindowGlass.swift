import AppKit
import CoreImage

enum WindowBlur {
    typealias Connection = @convention(c) () -> Int32
    typealias SetRadius = @convention(c) (Int32, Int32, Int32) -> Int32
    private static let connection = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSDefaultConnectionForThread")
        .map { unsafeBitCast($0, to: Connection.self) }
    private static let setRadius = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSSetWindowBackgroundBlurRadius")
        .map { unsafeBitCast($0, to: SetRadius.self) }

    @MainActor static func apply(to window: NSWindow, radius: Int32) -> Bool {
        guard let connection, let setRadius, window.windowNumber > 0 else { return false }
        return setRadius(connection(), Int32(window.windowNumber), radius) == 0
    }
}

@MainActor func frostedView(_ material: NSVisualEffectView.Material) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = material
    view.blendingMode = .behindWindow
    return view
}

/// One shared image and preference snapshot. Auxiliary windows keep their own lightweight layers.
@MainActor
final class WindowGlass: NSView {
    struct Display {
        var light = false
        var contrast = false
        var reduced = false
        var opaque: Bool { reduced || contrast }
        var appearance: NSAppearance? {
            NSAppearance(named: contrast ? (light ? .accessibilityHighContrastAqua : .accessibilityHighContrastDarkAqua)
                                        : (light ? .aqua : .darkAqua))
        }
        func radius(_ value: Double) -> Int32 { opaque ? 0 : Int32(min(64, max(0, value))) }
    }
    static var display = Display()
    private static var current = Style()
    private static let panels = NSHashTable<WindowGlass>.weakObjects()
    private struct Style {
        var image: CGImage?
        var opacity = 20.0
        var transparency = 30.0
        var radius: Int32 = 24
        var blur = 0.0
        var tint: NSColor = .clear
    }
    private var appliedRadius: Int32?
    let fallbackBlur = frostedView(.hudWindow)
    private let base = NSView()
    let wallpaper = NSView()
    let tint = NSView()
    private var appliedBlur: Double?

    func previewGlass(opacity: Double, transparency: Double, blur: Double) {
        let display = Self.display
        let white = display.contrast ? (display.light ? 1.0 : 0) : (display.light ? 0.98 : 0.09)
        base.layer?.backgroundColor = NSColor(white: white, alpha: 1).cgColor
        base.alphaValue = display.opaque ? 1 : 1 - min(1, max(0, transparency / 100))
        wallpaper.alphaValue = display.opaque ? 0 : min(1, max(0, opacity / 100))
        tint.alphaValue = display.opaque ? 0 : 1
        let radius = wallpaper.isHidden || display.opaque ? 0 : min(48, max(0, blur))
        guard appliedBlur != radius else { return }
        appliedBlur = radius
        if radius > 0, let filter = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]) {
            wallpaper.contentFilters = [filter]
        } else {
            wallpaper.contentFilters = []
        }
    }

    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        layer?.masksToBounds = true
        fallbackBlur.isHidden = true
        addSubview(fallbackBlur)
        base.wantsLayer = true
        base.layer?.backgroundColor = NSColor(white: 0.09, alpha: 1).cgColor
        base.alphaValue = 0.7
        addSubview(base)
        wallpaper.wantsLayer = true
        wallpaper.layer?.contentsGravity = .resizeAspectFill
        wallpaper.layer?.masksToBounds = true
        wallpaper.alphaValue = 0.20
        wallpaper.isHidden = true
        addSubview(wallpaper)
        tint.wantsLayer = true
        addSubview(tint)
    }

    required init?(coder:NSCoder) { fatalError() }

    override func hitTest(_ point:NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        for layerView in subviews { layerView.frame = bounds }
    }

    static func sync(image:CGImage?, opacity:Double, transparency:Double, windowBlur:Double, blur:Double, tint:NSColor) {
        current = Style(image:image, opacity:opacity, transparency:transparency,
                        radius:display.radius(windowBlur), blur:blur, tint:tint)
        for panel in panels.allObjects { panel.applyStyle() }
    }

    static func install(in window:NSWindow) {
        guard let content = window.contentView, !content.subviews.contains(where: { $0 is WindowGlass }) else { return }
        window.appearance = display.appearance
        window.backgroundColor = .clear
        window.isOpaque = false
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        if window.styleMask.contains(.fullSizeContentView) {
            content.wantsLayer = true
            content.layer?.cornerCurve = .continuous
            content.layer?.cornerRadius = 16
            content.layer?.masksToBounds = true
        }
        let glass = WindowGlass(frame:content.bounds)
        glass.autoresizingMask = [.width,.height]
        content.addSubview(glass, positioned:.below, relativeTo:nil)
        panels.add(glass)
        glass.applyStyle()
        if window.styleMask.contains([.closable, .fullSizeContentView]) {
            glass.refreshCloseHint()
            NotificationCenter.default.addObserver(glass, selector:#selector(refreshCloseHint),
                                                   name:NomooShortcuts.changed, object:nil)
        }
        NotificationCenter.default.addObserver(glass, selector:#selector(ready),
                                               name:NSWindow.didBecomeKeyNotification, object:window)
    }

    @objc private func refreshCloseHint() {
        guard let window, window.styleMask.contains([.closable, .fullSizeContentView]),
              let button = window.standardWindowButton(.closeButton) else { return }
        let title = localized("Close")
        button.toolTip = window is AuxiliaryPanel
            ? NomooShortcuts.tooltip(title, "closeFocusedItem", "closeTools", fixed:["Esc"])
            : NomooShortcuts.tooltip(title, "closeFocusedItem", fixed:["Esc"])
    }

    @objc private func ready() {
        refreshCloseHint()
        appliedRadius = nil
        applyStyle()
    }

    private func applyStyle() {
        let style = Self.current
        window?.appearance = Self.display.appearance
        wallpaper.layer?.contents = style.image
        wallpaper.isHidden = style.image == nil
        tint.layer?.backgroundColor = style.tint.cgColor
        previewGlass(opacity:style.opacity, transparency:style.transparency, blur:style.blur)
        guard let window, appliedRadius != style.radius else { return }
        let success = WindowBlur.apply(to:window, radius:style.radius)
        appliedRadius = success ? style.radius : nil
        fallbackBlur.isHidden = success || style.radius == 0
    }
}

/// Keep list selection translucent even when the search field owns keyboard focus.
final class GlassListRow: NSTableRowView {
    var itemHeight: CGFloat?
    override func drawSelection(in dirtyRect: NSRect) {
        let height = min(itemHeight ?? bounds.height, bounds.height)
        let y = isFlipped ? bounds.maxY - height : bounds.minY
        let rect = NSRect(x:visibleRect.minX,y:y,width:visibleRect.width,height:height).insetBy(dx:3,dy:1)
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect:rect,xRadius:8,yRadius:8).fill()
    }
}

// Short-lived surfaces share a compact row of keycaps. The owner supplies
// available actions in priority order. Narrow windows omit whole pairs.
final class ShortcutHint: NSView {
    struct Item: Equatable {
        let key: String
        let title: String

        init(_ key: String, _ title: String) {
            self.key = key
            self.title = title.isEmpty ? "" : localized(title)
        }

        @MainActor static func binding(_ id: String, _ title: String) -> Item? {
            guard let key = NomooShortcuts.current[id], !key.isEmpty else { return nil }
            return Item(NomooShortcuts.display(key), title)
        }
    }

    private static let keyStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor
    ]
    private static let textStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor
    ]
    private struct Segment {
        let item: Item
        let cap: CGFloat
        let width: CGFloat
    }
    private var segments: [Segment] = []
    private var message = ""
    var preferredWidth: CGFloat { max(0, segments.reduce(0) { $0 + $1.width + 14 } - 14) }

    func show(_ items: [Item?], message: String = "") {
        let visible = items.compactMap { $0 }
        guard self.message != message || segments.map(\.item) != visible else { return }
        self.message = message
        segments = visible.map { item in
            let cap = ceil((item.key as NSString).size(withAttributes: Self.keyStyle).width) + 10
            let label = ceil((item.title as NSString).size(withAttributes: Self.textStyle).width)
            return Segment(item: item, cap: cap, width: cap + (label == 0 ? 0 : 5 + label))
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(([message] + visible.map { $0.title + " " + $0.key }).joined(separator: "  "))
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let y = floor(bounds.midY - 7)
        if !message.isEmpty {
            (message as NSString).draw(in: bounds, withAttributes: Self.textStyle)
            return
        }
        var x: CGFloat = 0
        for segment in segments where x + segment.width <= bounds.width {
            let rect = NSRect(x: x, y: y - 2, width: segment.cap, height: 18)
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            (segment.item.key as NSString).draw(at: NSPoint(x: x + 5, y: y), withAttributes: Self.keyStyle)
            (segment.item.title as NSString).draw(at: NSPoint(x: rect.maxX + 5, y: y), withAttributes: Self.textStyle)
            x += segment.width + 14
        }
    }

    // Keep native button titles intact for accessibility and keyboard routing.
    static func decorate(_ button: NSButton, keys: [String]) {
        let text = keys.filter { !$0.isEmpty }.joined(separator: "  ") as NSString
        guard text.length > 0 else { button.image = nil; button.imagePosition = .noImage; return }
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]
        let size = NSSize(width: ceil(text.size(withAttributes: style).width) + 4, height: 15)
        let image = NSImage(size: size, flipped: false) { _ in
            text.draw(at: NSPoint(x: 3, y: 0), withAttributes: style)
            return true
        }
        image.isTemplate = true
        button.image = image
        button.imagePosition = .imageTrailing
    }
}

// Keep AppKit's alert layout, responder chain, default buttons and modal behavior.
final class NomooAlert: NSAlert {
    static func reporting(_ error: Error) -> NSAlert {
        let alert = NSAlert(error:error)
        WindowGlass.install(in:alert.window)
        return alert
    }

    // Terminal close confirmation owns its repeated close shortcut.
    var handlesRepeatedClose = false
    var confirmationActions: [String] = []

    private weak var cancelButton: NSButton?

    func addCancelButton(_ label: String) {
        let button = addButton(withTitle:localized(label))
        button.keyEquivalent = buttons.first === button ? "\r" : "\u{1b}"
        cancelButton = button
    }

    private func prepare() -> Any? {
        WindowGlass.install(in:window)
        if let primary = buttons.first, primary.toolTip == nil {
            primary.toolTip = NomooShortcuts.tooltip(primary.title, fixed:["↩"])
        }
        if let primary = buttons.first, primary !== cancelButton, !(accessoryView is NSScrollView) {
            let extra = confirmationActions.compactMap { ShortcutHint.Item.binding($0, "")?.key }
            ShortcutHint.decorate(primary, keys: ["↩"] + extra)
        }
        guard let cancel = cancelButton else { return nil }
        ShortcutHint.decorate(cancel, keys: buttons.first === cancel ? ["↩", "Esc"] : ["Esc"])
        let keys = buttons.first === cancel ? ["↩", "Esc"] : ["Esc"]
        cancel.toolTip = handlesRepeatedClose
            ? NomooShortcuts.tooltip(cancel.title, fixed:keys)
            : NomooShortcuts.tooltip(cancel.title, "closeFocusedItem", fixed:keys)
        guard !handlesRepeatedClose else { return nil }
        return NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self, weak cancel] event in
            guard let self, let cancel, event.window === self.window, self.window.isKeyWindow else { return event }
            let escape = event.keyCode == 53 && event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty
            if escape && (self.window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return event }
            guard escape || NomooShortcuts.action(event) == "closeFocusedItem" else { return event }
            if !event.isARepeat { cancel.performClick(nil) }
            return nil
        }
    }

    @discardableResult override func runModal() -> NSApplication.ModalResponse {
        let monitor = prepare()
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        return super.runModal()
    }

    override func beginSheetModal(for owner:NSWindow, completionHandler handler:((NSApplication.ModalResponse) -> Void)? = nil) {
        let monitor = prepare()
        let focus = WindowFocus(owner)
        super.beginSheetModal(for:owner) { [self] response in
            if let monitor { NSEvent.removeMonitor(monitor) }
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if buttons.indices.contains(index), buttons[index] === cancelButton,
               owner.isKeyWindow || NSApp.keyWindow == nil { focus.restore() }
            handler?(response)
        }
    }
}

/// Never retain a terminal, WebView or field editor just to return focus.
@MainActor
final class WindowFocus {
    private weak var owner: NSWindow?
    private weak var responder: NSView?

    init(_ window: NSWindow?) {
        owner = window
        responder = window?.firstResponder as? NSView
    }

    @discardableResult
    func restore() -> Bool {
        guard let owner, owner.isVisible, !owner.isMiniaturized, owner.attachedSheet == nil,
              NSApp.isActive else { return false }
        owner.makeKeyAndOrderFront(nil)
        guard let responder, responder.window === owner, !responder.isHiddenOrHasHiddenAncestor else { return false }
        if owner.firstResponder === responder { return true }
        guard (responder as? NSTextView)?.isFieldEditor != true else { return false }
        return owner.makeFirstResponder(responder)
    }
}

extension NSWindow {
    func handleAuxiliaryClose(_ event: NSEvent, closeAction: () -> Void) -> Bool {
        guard event.type == .keyDown, attachedSheet == nil else { return false }
        let flags = event.modifierFlags.intersection([.command,.option,.control,.shift])
        let escape = flags.isEmpty && event.keyCode == 53
        if escape && (firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
        guard escape || NomooShortcuts.action(event) == "closeFocusedItem" else { return false }
        if !event.isARepeat { closeAction() }
        return true
    }
}

/// Observe only mouse presses while a transient window is on screen.
/// Returning the event lets the original target handle the very first click.
@MainActor
final class OutsideClickDismissal {
    private var local: Any?
    private var global: Any?
    private(set) var isDismissing = false

    func start(_ window: NSWindow, includeOtherApps: Bool = true, close: @escaping () -> Void) {
        guard local == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let dismiss = { [weak self, weak window] in
            guard let self, let window, window.isVisible, !isDismissing,
                  window.attachedSheet == nil, NSApp.modalWindow == nil else { return }
            isDismissing = true
            defer { isDismissing = false }
            close()
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak window] event in
            guard let window, var target = event.window else { return event }
            while let parent = target.parent, target !== window { target = parent }
            if target !== window, event.window?.level == .normal { dismiss() }
            return event
        }
        if includeOtherApps {
            global = NSEvent.addGlobalMonitorForEvents(matching: mask) { _ in dismiss() }
        }
    }

    func stop() {
        if let local { NSEvent.removeMonitor(local) }
        if let global { NSEvent.removeMonitor(global) }
        local = nil
        global = nil
    }
}

class AuxiliaryWindow: NSWindow {
    private var returnFocus: WindowFocus?
    func closeWithoutRestoringFocus() {
        returnFocus = nil
        close()
    }

    func present(from owner: NSWindow?) {
        if !isKeyWindow, let owner, owner !== self { returnFocus = WindowFocus(owner) }
        makeKeyAndOrderFront(nil)
    }

    func replace(_ previous: AuxiliaryWindow) {
        returnFocus = previous.returnFocus
        setFrameOrigin(previous.frame.origin)
        guard previous.isVisible else { return }
        if previous.isKeyWindow { makeKeyAndOrderFront(nil) }
        else { order(.below, relativeTo: previous.windowNumber) }
        previous.orderOut(nil)
    }

    override func close() {
        let focus = isKeyWindow ? returnFocus : nil
        returnFocus = nil
        super.close()
        focus?.restore()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleAuxiliaryClose(event) { performClose(nil) } || super.performKeyEquivalent(with:event)
    }

    override func cancelOperation(_ sender: Any?) {
        if attachedSheet == nil { performClose(sender) }
    }
}

final class AuxiliaryPanel: NSPanel {
    var shortcut: ((String) -> Bool)?
    var focusChanged: (() -> Void)?

    @discardableResult override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let ok = super.makeFirstResponder(responder)
        if ok { focusChanged?() }
        return ok
    }

    private func requestClose() {
        if let sheetParent { sheetParent.endSheet(self,returnCode:.cancel) }
        else { performClose(nil) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleAuxiliaryClose(event, closeAction:requestClose) { return true }
        if event.type == .keyDown, attachedSheet == nil, NSApp.modalWindow == nil,
           let shortcut, (firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
           let id = NomooShortcuts.action(event), NomooShortcuts.documentIDs.contains(id) || NomooShortcuts.filePanelIDs.contains(id) || id == "quickFileKey" {
            if event.isARepeat || shortcut(id) { return true }
        }
        return super.performKeyEquivalent(with:event)
    }

    override func cancelOperation(_ sender: Any?) {
        if attachedSheet == nil { requestClose() }
    }
}
