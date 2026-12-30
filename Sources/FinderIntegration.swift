import AppKit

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
        insertDroppedPaths(text)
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
