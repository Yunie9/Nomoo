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
