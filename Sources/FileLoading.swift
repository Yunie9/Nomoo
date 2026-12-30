import AppKit
import Quartz

// A tab can participate in layout and accept focus before its document exists.
// Background reads are shared by the file panel and all workspace windows.
@MainActor
final class DeferredFile: NSView {
    private static let reads: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "dev.nomoo.file-reads"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    let file: URL
    var position: ReadingPosition?
    var editing: Bool?
    var jump: (offset: Int, source: Bool)?
    var onFocus: (() -> Void)?
    private var request: BlockOperation?
    private var showLoading = false

    init(file: URL, frame: NSRect) {
        self.file = file
        super.init(frame: frame)
        setAccessibilityLabel(file.lastPathComponent)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onFocus?()
    }

    // A request owns neither its view nor its window. A cancelled syscall may
    // still finish, so check identity again on the main queue before delivery.
    func load(_ completion: @escaping @MainActor (Result<FileDocument, Error>) -> Void) {
        guard request == nil else { return }
        let operation = BlockOperation()
        request = operation
        operation.addExecutionBlock { [weak self, weak operation, file] in
            guard let operation, !operation.isCancelled else { return }
            let result = Result { try FileDocument(url: file) }
            guard !operation.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.request === operation else { return }
                self.request = nil
                completion(result)
            }
        }
        Self.reads.addOperation(operation)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak operation] in
            guard let self, let operation, self.request === operation else { return }
            self.showLoading = true
            self.needsDisplay = true
        }
    }

    func cancel() {
        request?.cancel()
        request = nil
        if showLoading { showLoading = false; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard showLoading else { return }
        let text = localized("Loading…") as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                  withAttributes: attributes)
    }
}

// Keep menu validation, shortcuts and the visible Open With control on the same path.
@MainActor
protocol FileCommandTarget: AnyObject {
    func canHandleShortcut(_ id: String) -> Bool
    func handleShortcut(_ id: String) -> Bool
    func refreshLanguage()
}

extension DocumentPane: FileCommandTarget {}
extension FileOpenControl: FileCommandTarget {}

@MainActor
class FilePreview: NSView {
    let file: URL
    private(set) var opener: FileOpenControl?
    var onFocus: (() -> Void)?

    init(file: URL, frame: NSRect, withOpener: Bool) {
        self.file = file
        super.init(frame: frame)
        setAccessibilityLabel(file.lastPathComponent)
        if withOpener {
            let control = FileOpenControl()
            control.file = file
            control.prepare = { [weak self] send in
                guard let self else { return }
                self.onFocus?()
                send(file, nil)
            }
            control.frame.origin = NSPoint(x: 10, y: bounds.height - 30)
            control.autoresizingMask = [.minYMargin, .maxXMargin]
            addSubview(control)
            opener = control
        }
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        onFocus?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }
}

final class FileLoadFailure: FilePreview {
    private let error: Error
    private let message = NSTextField(wrappingLabelWithString: "")

    init(file: URL, frame: NSRect, error: Error) {
        self.error = error
        super.init(file: file, frame: frame, withOpener: true)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.translatesAutoresizingMaskIntoConstraints = false
        addSubview(message)
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: centerXAnchor),
            message.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -16),
            message.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24)
        ])
        refreshLanguage()
    }

    required init?(coder: NSCoder) { nil }

    func refreshLanguage() {
        message.stringValue = error.localizedDescription
        opener?.refreshLanguage()
    }
}

// Only hand regular files to Quick Look. Preserve the editor's errors for
// inaccessible paths, symlinks, and files that changed during the read.
@MainActor
final class SystemFilePreview: FilePreview {
    private var viewer: QLPreviewView?

    init?(file: URL, result: Result<FileDocument, Error>, frame: NSRect, withOpener: Bool = false) {
        switch result {
        case .success:
            guard ["pdf", "rtf", "svg", "eps"].contains(file.pathExtension.lowercased()) else { return nil }
        case .failure(let error):
            switch error as? FileDocument.OpenError {
            case .notUTF8, .tooLarge: break
            default: return nil
            }
        }
        super.init(file: file, frame: frame, withOpener: withOpener)
    }

    required init?(coder: NSCoder) { nil }

    func setPresented(_ visible: Bool) {
        if !visible {
            viewer?.previewItem = nil
            viewer?.close()
            viewer?.removeFromSuperview()
            viewer = nil
            return
        }
        guard viewer == nil else { return }
        var rect = bounds
        if !subviews.isEmpty { rect.size.height = max(0, rect.height - 36) }
        guard let view = QLPreviewView(frame: rect, style: .normal) else { return }
        view.shouldCloseWithWindow = false
        view.autoresizingMask = [.width, .height]
        addSubview(view)
        viewer = view
        view.previewItem = file as NSURL
    }
}
