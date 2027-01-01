import AppKit
import ImageIO
import UniformTypeIdentifiers

enum FinderIntegration {
    static func files(on pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }

    // No control sequences or line terminators, even inside quoted filenames.
    static func shellArguments(_ files: [URL]) -> String? {
        guard !files.isEmpty, files.allSatisfy({
            $0.isLocalFileLocation && $0.path.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        }) else { return nil }
        return files.map { "'" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }
}

// Only explicit terminal pastes create files. Keep each running instance's
// images available across tab closes without sharing storage or cleanup.
@MainActor
final class TerminalPaste {
    enum PasteError: LocalizedError {
        case paths, image, tooLarge

        var errorDescription: String? {
            switch self {
            case .paths: localized("Paste local files or folders with no line breaks or control characters in their paths.")
            case .image: localized("Could not read the clipboard image. Copy the image again or paste its file from Finder.")
            case .tooLarge: localized("The clipboard image exceeds 128 MiB or 32 megapixels. Save it and paste the file from Finder.")
            }
        }
    }

    static let shared = TerminalPaste()
    private(set) var directory: URL?

    func clear() {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
        self.directory = nil
    }

    func text(from pasteboard: NSPasteboard) throws -> String? {
        // Finder also supplies display names and sometimes image previews.
        // Never fall back to those if any file in the selection is unsafe.
        if pasteboard.availableType(from: [.fileURL]) != nil {
            let files = FinderIntegration.files(on: pasteboard)
            guard files.count == pasteboard.pasteboardItems?.count,
                  let arguments = FinderIntegration.shellArguments(files) else { throw PasteError.paths }
            return arguments
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty { return text }
        let jpeg = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
        guard let type = pasteboard.availableType(from: [.png, jpeg, .tiff]) else { return nil }
        guard let data = pasteboard.data(forType: type) else { throw PasteError.image }
        let file = try saveImage(data)
        guard let path = FinderIntegration.shellArguments([file]) else { throw PasteError.paths }
        return path
    }

    private func saveImage(_ data: Data) throws -> URL {
        // Bound decoding cost before expanding a compressed image. Preserve
        // PNG and JPEG bytes; convert a TIFF clipboard representation once.
        guard data.count <= 128 * 1024 * 1024 else { throw PasteError.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw PasteError.image }
        guard width <= 32_000_000 / height else { throw PasteError.tooLarge }
        let bytes: Data
        switch type {
        case UTType.png.identifier, UTType.jpeg.identifier:
            bytes = data
        case UTType.tiff.identifier:
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
                else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImageFromSource(destination, source, 0, nil)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            bytes = output as Data
        default:
            throw PasteError.image
        }
        let manager = FileManager.default
        let folder = directory ?? manager.temporaryDirectory.appendingPathComponent(
            "\(NomooProfile.current.directoryName)-paste-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        directory = folder
        let suffix = type == UTType.jpeg.identifier ? "jpg" : "png"
        let file = folder.appendingPathComponent("\(UUID()).\(suffix)")
        try bytes.write(to: file, options: .atomic)
        return file
    }
}

extension TerminalView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isClosing, surface != nil, sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.availableType(from: [.fileURL]) != nil else { return [] }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard draggingEntered(sender) == .copy,
              let text = FinderIntegration.shellArguments(FinderIntegration.files(on: sender.draggingPasteboard)),
              window?.makeFirstResponder(self) == true else { return false }
        sendLocalText(text)
        return true
    }
}

extension NomooApplication {
    @objc func openInNomoo(_ pasteboard: NSPasteboard, userData: String?,
                           error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let files = FinderIntegration.files(on: pasteboard)
        guard !files.isEmpty, files.allSatisfy(\.isLocalFileLocation) else {
            error.pointee = localized("Choose local files or folders.") as NSString
            return
        }
        application(NSApp, open: files)
    }
}
