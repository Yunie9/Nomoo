import Foundation

extension URL {
    /// The filesystem calls below the UI see only a path. Reject locations that
    /// would lose their host or change meaning when converted to a POSIX path.
    var isLocalFileLocation: Bool {
        guard isFileURL else { return false }
        if let host, !host.isEmpty, host.lowercased() != "localhost" { return false }
        let encoded = path(percentEncoded: true)
        guard encoded.hasPrefix("/") else { return false }
        // Foundation preserves encoded separators and NUL as literal %xx text.
        // A real file named "%00" round-trips through "%2500" and is valid.
        return !encoded.contains("%00") && !encoded.contains("%2F") && !encoded.contains("%2f")
    }
}

struct FileListChange: Sendable {
    let removed: Set<String>
    let renamed: URL?

    init(_ urls: [URL], renamed: URL? = nil) {
        removed = Set(urls.map(\.path))
        self.renamed = renamed
    }

    func updated(_ url: URL) -> URL? {
        var ancestor = url
        while ancestor.path != "/" && !ancestor.path.isEmpty {
            if removed.contains(ancestor.path) {
                guard let renamed else { return nil }
                if ancestor.path == url.path { return renamed }
                return renamed.appendingPathComponent(String(url.path.dropFirst(ancestor.path.count + 1)))
            }
            ancestor.deleteLastPathComponent()
        }
        return url
    }

    static func topLevel(_ urls: [URL]) -> [URL] {
        let change = FileListChange(urls)
        return urls.filter { $0.path != "/" && change.updated($0.deletingLastPathComponent()) != nil }
    }

    static func rename(_ url: URL, to name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: url.hasDirectoryPath)
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }
}
